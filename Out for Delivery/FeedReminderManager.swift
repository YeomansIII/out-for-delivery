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
import os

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

    /// Device-local record of the armed alarm id + fire date per baby.
    private var alarmStore: FeedAlarmStore { FeedAlarmStore.shared }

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
            // Forget this device's armed alarm and record the acknowledgment on the
            // synced Baby, so every device suppresses the reminder for this window.
            FeedAlarmStore.shared.clear(babyID: babyID)
            baby.feedReminderAcknowledgedAt = Date()
            FeedService.shared.save()
            Logger.reminder.info("Stop intent: acknowledged \(babyID, privacy: .public), saved for sync")
            // With the alarm gone, the passive clock (if on) takes its place.
            Task { await FeedClockActivityManager.shared.refresh() }
        }
    }

    /// Starts remote-change observation and does a first pass: re-arm every enabled
    /// baby and sweep any orphaned alarms left by a previous run. Call once at launch.
    func startAtLaunch() {
        migrateLegacyAlarmIDsIfNeeded()
        startObservingRemoteChanges()
        Task { [self] in
            await rescheduleAllEnabled()
            // Covers the "no baby enabled but an orphan alarm exists" case, which
            // rescheduleAllEnabled would skip.
            await run { self.reconcileOrphans() }
        }
    }

    /// One-time backfill: earlier versions tracked the armed alarm id on the synced
    /// `Baby.feedAlarmID`. Seed the device-local store from it on first launch after
    /// the upgrade so `reconcileOrphans` doesn't cancel the still-live alarm (and then
    /// re-arm it) as if it were an orphan.
    private func migrateLegacyAlarmIDsIfNeeded() {
        guard alarmStore.isEmpty else { return }
        for baby in FeedService.shared.allBabies() {
            guard let legacy = baby.feedAlarmID else { continue }
            let fire = FeedMath.reminderFireDate(
                lastFeed: FeedService.shared.lastFeed(for: baby.id)?.timestamp,
                interval: baby.feedReminderInterval)
            alarmStore.setArmed(babyID: baby.id, alarmID: legacy, fireDate: fire)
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
        // The passive feed clock hides while an alarm is armed, so it follows every
        // reschedule (this is also the path every feed change takes).
        await FeedClockActivityManager.shared.refresh()
    }

    /// Cancels the baby's reminder outright (e.g. the toggle is turned off). Kept
    /// for symmetry; the toggle path routes through `reschedule`, which clears when
    /// the reminder is disabled.
    func cancel(for baby: Baby) async {
        let babyID = baby.id
        await run { [self] in
            clearAlarm(for: babyID)
            reconcileOrphans()
        }
    }

    /// Re-arms every enabled, non-archived baby. Used at launch and when a peer's
    /// change syncs in — we don't know which baby changed, so we refresh them all.
    func rescheduleAllEnabled() async {
        for baby in FeedService.shared.allBabies() where baby.feedReminderEnabled && !baby.isArchived {
            let babyID = baby.id
            await run { [self] in await performReschedule(babyID: babyID) }
        }
        // Refresh the clock once, for every baby — including babies with the
        // reminder off, whose feeds can also sync in from a peer.
        await FeedClockActivityManager.shared.refresh()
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
            clearAlarm(for: babyID)
            reconcileOrphans()
            return
        }

        // Persist any pending Baby edit that triggered this reschedule (the reminder
        // toggle / interval are written straight onto the managed object by the
        // settings UI). The alarm id itself is device-local (FeedAlarmStore), not saved.
        FeedService.shared.save()

        let last = FeedService.shared.lastFeed(for: babyID)?.timestamp
        // Adaptive mode changes only *which* interval is used; every downstream rule
        // (arming, suppression, acknowledgement, overdue handling) is unchanged. The
        // interval is resolved fresh on each arm, so it tracks the latest history
        // without any extra invalidation path.
        let interval = FeedService.shared.effectiveReminderInterval(for: baby)
        let decision = FeedMath.reminderDecision(
            enabled: baby.feedReminderEnabled,
            archived: baby.isArchived,
            lastFeed: last,
            interval: interval,
            acknowledgedAt: baby.feedReminderAcknowledgedAt)

        // Disabled / archived / overdue / already-acknowledged → ensure no alarm.
        guard case let .arm(fireDate, remaining) = decision else {
            let hadAlarm = alarmStore.alarmID(for: babyID) != nil
            Logger.reminder.info("Reschedule \(babyID, privacy: .public): SUPPRESS (enabled=\(baby.feedReminderEnabled, privacy: .public) archived=\(baby.isArchived, privacy: .public) ack=\(baby.feedReminderAcknowledgedAt?.description ?? "nil", privacy: .public)) — clearing existing=\(hadAlarm, privacy: .public)")
            clearAlarm(for: babyID)
            reconcileOrphans()
            return
        }

        guard await requestAuthorizationIfNeeded() else {
            // Permission unavailable — leave the alarm unset. We deliberately don't
            // flip the user's toggle; the UI surfaces the denied state separately.
            clearAlarm(for: babyID)
            reconcileOrphans()
            return
        }

        // Skip only if an alarm is ALREADY LIVE in the daemon for essentially this
        // fire time. We verify against `manager.alarms` (not just our store) because
        // the store can claim an alarm that no longer exists — e.g. the launch
        // backfill seeds a legacy id whose alarm is gone after a reinstall, or an
        // alarm fired and was removed. Trusting the store alone would suppress real
        // scheduling and leave no alarm armed while the in-app countdown still shows.
        // The alarm's Live Activity also shows whose turn is next. That label is baked
        // into the alarm's metadata, so a turn change alone (an edited "Fed by", or a
        // caregiver joining the share) replaces the alarm too.
        let turn = FeedRotation.nextCaregiver(for: baby).map(FeedRotation.turnLabel(for:))
        let liveIDs = (try? manager.alarms)?.map(\.id) ?? []
        if let existing = alarmStore.alarmID(for: babyID),
           liveIDs.contains(existing),
           let armed = alarmStore.fireDate(for: babyID),
           abs(armed.timeIntervalSince(fireDate)) < 1,
           alarmStore.turn(for: babyID) == turn {
            Logger.reminder.info("Reschedule \(babyID, privacy: .public): KEEP live alarm firing at \(fireDate, privacy: .public)")
            reconcileOrphans()
            return
        }

        // Replace: cancel the old alarm, then schedule the new one.
        clearAlarm(for: babyID)

        let id = UUID()
        do {
            _ = try await manager.schedule(id: id, configuration: configuration(for: baby, preAlert: remaining, lastFeed: last, turn: turn))
            alarmStore.setArmed(babyID: babyID, alarmID: id, fireDate: fireDate, turn: turn)
            Logger.reminder.info("Reschedule \(babyID, privacy: .public): ARMED firing at \(fireDate, privacy: .public) (in \(Int(remaining), privacy: .public)s)")
        } catch {
            alarmStore.clear(babyID: babyID)
            Logger.reminder.error("Reschedule \(babyID, privacy: .public): schedule FAILED: \(error.localizedDescription, privacy: .public)")
        }
        reconcileOrphans()
    }

    /// Cancels and forgets this device's tracked alarm for the baby.
    private func clearAlarm(for babyID: UUID) {
        if let existing = alarmStore.alarmID(for: babyID) {
            try? manager.cancel(id: existing)
        }
        alarmStore.clear(babyID: babyID)
    }

    /// Cancels any alarm the daemon still holds that this device no longer tracks.
    /// This app only ever schedules feed reminders, so an alarm not in the local
    /// store is an orphan (e.g. leaked by an overlapping reschedule) and is cancelled,
    /// guaranteeing at most one alarm per baby. `AlarmManager.alarms` lists only this
    /// client's alarms, so a peer's alarm ids never appear here. Runs on the serial
    /// chain, so a just-scheduled id is already stored and counts as valid.
    private func reconcileOrphans() {
        guard let daemonAlarms = try? manager.alarms else { return }
        let valid = alarmStore.allAlarmIDs
        for alarm in daemonAlarms where !valid.contains(alarm.id) {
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
                Logger.reminder.info("Remote store change observed (foreground) — scheduling reschedule")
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

    /// Handles a silent CloudKit push that woke the app in the background. Waits
    /// (bounded) for the container to import the pushed changes — signalled by a
    /// `.NSPersistentStoreRemoteChange` — so we reschedule against merged data, then
    /// re-arms directly (NOT via the debounced foreground path, which would spend the
    /// short background budget sleeping). Returns whether a change landed in time.
    /// Idempotent with the foreground observer via the serial chain + churn guard.
    func handleBackgroundPush(importTimeout: Duration = .seconds(20)) async -> Bool {
        Logger.reminder.info("Background push: waiting for import to merge")
        // Subscribe before awaiting so we can't miss an import that races us.
        let stream = NotificationCenter.default.notifications(named: .NSPersistentStoreRemoteChange)

        let landed = await withTaskGroup(of: Bool.self) { group -> Bool in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                _ = await iterator.next()
                return true
            }
            group.addTask {
                try? await Task.sleep(for: importTimeout)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }

        // Reschedule regardless: on timeout the store may already be current, and a
        // reschedule against unchanged data is a cheap no-op via the churn guard.
        await rescheduleAllEnabled()
        await run { [self] in reconcileOrphans() }
        return landed
    }

    // MARK: - Configuration

    private func configuration(for baby: Baby, preAlert: TimeInterval, lastFeed: Date?, turn: String?) -> AlarmManager.AlarmConfiguration<FeedReminderMetadata> {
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
            metadata: FeedReminderMetadata(lastFeedDate: lastFeed, interval: baby.feedReminderInterval, nextTurn: turn),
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
