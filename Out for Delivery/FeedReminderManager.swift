//
//  FeedReminderManager.swift
//  Out for Delivery
//
//  Owns the feed-on-demand reminder via AlarmKit. Each logged feed re-arms a
//  countdown to (last feed + interval); if it lapses with no new feed, AlarmKit
//  fires an alarm-style alert that overrides silent mode and Focus — like the
//  Clock app — so a sleeping caregiver doesn't miss a feed.
//
//  This is a deliberate, opt-in, per-baby exception to the app's otherwise calm,
//  no-alarm ethos (which still holds for labor mode / the contraction readout).
//
//  Resilience: reschedules can be triggered from many places at once (logging a
//  feed, changing the interval, a peer's change syncing in via CloudKit). Because
//  scheduling is async, two overlapping reschedules used to interleave at their
//  await points and leak an untracked alarm, which then fired unexpectedly. To
//  prevent that, every reschedule runs on a single serial chain, and after each
//  operation a reconciliation sweep cancels any daemon alarm no baby still tracks.
//  A remote-change observer re-arms locally when another caregiver logs a feed.
//

import Foundation
import AlarmKit
import ActivityKit
import CoreData
import SwiftUI

@MainActor
final class FeedReminderManager {
    static let shared = FeedReminderManager()
    private init() {}

    private var manager: AlarmManager { AlarmManager.shared }

    /// How long "Snooze" pushes the reminder out when tapped on the firing alarm.
    private let snoozeSeconds: TimeInterval = 15 * 60

    /// Tail of the serial reschedule chain. Every reschedule awaits the previous
    /// one before running, so the cancel→schedule sequence is never interleaved
    /// with another (which would leak an untracked, un-cancellable alarm).
    private var tail: Task<Void, Never>?

    /// The fire date each baby's alarm is currently armed for, in memory only. Lets
    /// us skip re-arming when a reschedule wouldn't change the fire time (e.g. an
    /// unrelated record syncing in), so the countdown doesn't churn.
    private var armedFireDates: [UUID: Date] = [:]

    /// Long-lived task draining `NSPersistentStoreRemoteChange` notifications.
    private var remoteChangeTask: Task<Void, Never>?
    /// Debounce for the burst of remote-change notifications a CloudKit import posts.
    private var pendingRemoteReschedule: Task<Void, Never>?
    private let remoteChangeDebounce: Duration = .seconds(2)

    // MARK: - Launch

    /// Registers the in-process handler for the Stop intent surfaced on the alarm.
    /// Call once at app launch (mirrors `IntentDispatcher.toggle`).
    func registerIntentHandlers() {
        FeedReminderDispatcher.stop = { babyIDString in
            guard let babyID = UUID(uuidString: babyIDString),
                  let baby = FeedService.shared.baby(with: babyID) else { return }
            baby.feedAlarmID = nil
            FeedReminderManager.shared.armedFireDates[babyID] = nil
            FeedService.shared.save()
        }
    }

    /// Starts remote-change observation and does a first pass: re-arm every enabled
    /// baby and sweep any orphaned alarms left by a previous run. Call once at launch.
    func startAtLaunch() {
        startObservingRemoteChanges()
        Task { [self] in
            await rescheduleAllEnabled()
            // Covers the "no baby enabled but an orphan alarm exists" case, which
            // rescheduleAllEnabled would skip.
            await run { self.reconcileOrphans() }
        }
    }

    /// Requests alarm authorization if it hasn't been determined yet.
    /// Returns true when the app may schedule alarms.
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        switch manager.authorizationState {
        case .authorized:
            return true
        case .denied:
            return false
        case .notDetermined:
            return (try? await manager.requestAuthorization()) == .authorized
        @unknown default:
            return false
        }
    }

    // MARK: - Public reschedule API

    /// Re-arms (or clears) this baby's reminder. Safe to call after any feed
    /// mutation and whenever the baby's reminder settings change. Serialized against
    /// every other reschedule so overlapping calls can never stack alarms.
    func reschedule(for baby: Baby) async {
        let babyID = baby.id
        await run { [self] in await performReschedule(babyID: babyID) }
    }

    /// Cancels the baby's reminder outright (e.g. the toggle is turned off). Kept
    /// for symmetry; the toggle path routes through `reschedule`, which clears when
    /// the reminder is disabled.
    func cancel(for baby: Baby) async {
        let babyID = baby.id
        await run { [self] in
            guard let baby = FeedService.shared.baby(with: babyID) else {
                reconcileOrphans()
                return
            }
            clearAlarm(for: baby)
            armedFireDates[babyID] = nil
            reconcileOrphans()
            FeedService.shared.save()
        }
    }

    /// Re-arms every enabled, non-archived baby. Used at launch and when a peer's
    /// change syncs in — we don't know which baby changed, so we refresh them all.
    func rescheduleAllEnabled() async {
        for baby in FeedService.shared.allBabies() where baby.feedReminderEnabled && !baby.isArchived {
            await reschedule(for: baby)
        }
    }

    // MARK: - Serial chain

    /// Runs `work` after every previously-enqueued operation completes. Because the
    /// whole chain is `@MainActor` and each op awaits the prior one, no two
    /// reschedules ever run concurrently — the source of the stacked-alarm bug.
    private func run(_ work: @escaping @MainActor () async -> Void) async {
        let previous = tail
        let task = Task { @MainActor in
            _ = await previous?.value
            await work()
        }
        tail = task
        await task.value
    }

    // MARK: - Reschedule implementation (always on the serial chain)

    private func performReschedule(babyID: UUID) async {
        guard let baby = FeedService.shared.baby(with: babyID) else {
            // Baby deleted — drop its bookkeeping and sweep any leftover alarm.
            armedFireDates[babyID] = nil
            reconcileOrphans()
            return
        }

        // Disabled, archived, or unauthorized all resolve to "no alarm".
        guard baby.feedReminderEnabled, !baby.isArchived else {
            clearAndSave(baby)
            return
        }
        guard await requestAuthorizationIfNeeded() else {
            // Permission unavailable — leave the alarm unset. We deliberately don't
            // flip the user's toggle; the UI surfaces the denied state separately.
            clearAndSave(baby)
            return
        }

        let last = FeedService.shared.lastFeed(for: babyID)?.timestamp
        let fireDate = FeedMath.reminderFireDate(lastFeed: last, interval: baby.feedReminderInterval)

        // Only ever arm a reminder that lies in the future. An overdue fire time
        // means the window already elapsed — the alarm fired (and was perhaps just
        // dismissed with Stop), or the app was closed through it. Re-arming here
        // would clamp the remaining time to ~1s and ring again immediately, turning
        // a dismissed alarm into an un-silenceable loop. Stay quiet until the next
        // feed resets the clock; Snooze handles "remind me again".
        guard fireDate > Date() else {
            clearAndSave(baby)
            return
        }

        // Skip if an alarm is already armed for essentially this fire time. Avoids
        // churning the countdown when an unrelated record syncs in.
        if baby.feedAlarmID != nil,
           let armed = armedFireDates[babyID],
           abs(armed.timeIntervalSince(fireDate)) < 1 {
            reconcileOrphans()
            return
        }

        // Replace: cancel the old alarm, then schedule the new one.
        clearAlarm(for: baby)

        let remaining = FeedMath.remainingUntilFire(lastFeed: last, interval: baby.feedReminderInterval)
        let id = UUID()
        do {
            _ = try await manager.schedule(id: id, configuration: configuration(for: baby, preAlert: remaining))
            baby.feedAlarmID = id
            armedFireDates[babyID] = fireDate
        } catch {
            baby.feedAlarmID = nil
            armedFireDates[babyID] = nil
        }
        reconcileOrphans()
        FeedService.shared.save()
    }

    private func clearAndSave(_ baby: Baby) {
        clearAlarm(for: baby)
        armedFireDates[baby.id] = nil
        reconcileOrphans()
        FeedService.shared.save()
    }

    /// Cancels and forgets the baby's tracked alarm id (in-memory + on the model).
    private func clearAlarm(for baby: Baby) {
        if let existing = baby.feedAlarmID {
            try? manager.cancel(id: existing)
            baby.feedAlarmID = nil
        }
    }

    /// Cancels any alarm the daemon still holds that no baby tracks. This app only
    /// ever schedules feed reminders, so an alarm not matching some baby's
    /// `feedAlarmID` is an orphan (e.g. leaked by a pre-fix overlapping reschedule)
    /// and is cancelled, guaranteeing at most one alarm per baby. Runs on the serial
    /// chain, so the just-scheduled id is already stored and counts as valid.
    private func reconcileOrphans() {
        guard let alarms = try? manager.alarms else { return }
        let valid = Set(FeedService.shared.allBabies().compactMap { $0.feedAlarmID })
        for alarm in alarms where !valid.contains(alarm.id) {
            try? manager.cancel(id: alarm.id)
        }
    }

    // MARK: - Remote change observation

    /// Re-arms local alarms when another caregiver's feed syncs in. Without this the
    /// local countdown keeps ticking from a stale last-feed time and fires wrong.
    private func startObservingRemoteChanges() {
        guard remoteChangeTask == nil else { return }
        remoteChangeTask = Task { [self] in
            let notifications = NotificationCenter.default.notifications(
                named: .NSPersistentStoreRemoteChange)
            for await _ in notifications {
                scheduleRemoteReschedule()
            }
        }
    }

    /// Coalesces the flurry of remote-change notifications a single CloudKit import
    /// posts into one reschedule pass.
    private func scheduleRemoteReschedule() {
        pendingRemoteReschedule?.cancel()
        pendingRemoteReschedule = Task { [self] in
            try? await Task.sleep(for: remoteChangeDebounce)
            guard !Task.isCancelled else { return }
            await rescheduleAllEnabled()
        }
    }

    // MARK: - Configuration

    private func configuration(for baby: Baby, preAlert: TimeInterval) -> AlarmManager.AlarmConfiguration<FeedReminderMetadata> {
        let name = baby.name.isEmpty ? "your baby" : baby.name

        // The system always provides the Stop button; we add a Snooze (repeat) that
        // pushes the countdown out by `snoozeSeconds`.
        let alert = AlarmPresentation.Alert(
            title: "Time to feed \(name)",
            secondaryButton: AlarmButton(text: "Snooze", textColor: .white, systemImageName: "zzz"),
            secondaryButtonBehavior: .countdown
        )
        let countdown = AlarmPresentation.Countdown(
            title: "Next feed for \(name)",
            pauseButton: AlarmButton(text: "Pause", textColor: .white, systemImageName: "pause.fill")
        )
        let paused = AlarmPresentation.Paused(
            title: "Paused",
            resumeButton: AlarmButton(text: "Resume", textColor: .white, systemImageName: "play.fill")
        )
        let presentation = AlarmPresentation(alert: alert, countdown: countdown, paused: paused)

        let attributes = AlarmAttributes(
            presentation: presentation,
            metadata: FeedReminderMetadata(),
            tintColor: Color.accentColor
        )

        return AlarmManager.AlarmConfiguration(
            countdownDuration: Alarm.CountdownDuration(preAlert: preAlert, postAlert: snoozeSeconds),
            schedule: nil,
            attributes: attributes,
            stopIntent: StopFeedReminderIntent(babyID: baby.id.uuidString),
            secondaryIntent: nil,
            sound: .default
        )
    }
}
