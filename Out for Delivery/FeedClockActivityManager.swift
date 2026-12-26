//
//  FeedClockActivityManager.swift
//  Out for Delivery
//
//  Owns the passive "time since last feed" Live Activity: one clock per baby on the
//  Lock Screen and in the Dynamic Island. It never alerts. It is opt-in per baby and
//  device-local, because a Live Activity shows only on the iPhone that started it.
//
//  While this device has a live feed-reminder alarm for the baby, the clock hides:
//  the alarm's own countdown activity already shows the time since the last feed.
//  When the reminder is off, stopped, or overdue, the clock shows instead.
//
//  FeedReminderManager calls `refresh()` after every reschedule, so the clock
//  follows the same triggers: a logged/edited feed, a settings change, a peer's
//  feed syncing in, launch, and the app becoming active.
//

import Foundation
import ActivityKit
import AlarmKit
import os

@MainActor
final class FeedClockActivityManager {
    static let shared = FeedClockActivityManager()

    private let store: UserDefaults = .standard
    private let enabledKey = "feedClock.enabledBabyIDs.v1"
    private var enabledIDs: Set<UUID>

    /// The system ends a Live Activity after 8 hours. Start a fresh one on the next
    /// refresh after this age, so the clock does not drop off during a long gap.
    private let replaceAfter: TimeInterval = 4 * 3600

    /// Tail of the serial refresh chain, so two refreshes never both start an
    /// activity for the same baby.
    private var tail: Task<Void, Never>?

    private init() {
        let raw = store.stringArray(forKey: enabledKey) ?? []
        enabledIDs = Set(raw.compactMap(UUID.init(uuidString:)))
    }

    // MARK: - Setting

    func isEnabled(for babyID: UUID) -> Bool {
        enabledIDs.contains(babyID)
    }

    func setEnabled(_ enabled: Bool, for babyID: UUID) {
        if enabled {
            enabledIDs.insert(babyID)
        } else {
            enabledIDs.remove(babyID)
        }
        store.set(enabledIDs.map(\.uuidString), forKey: enabledKey)
        Task { await refresh() }
    }

    var areActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    // MARK: - Refresh

    /// Starts, updates, or ends each baby's clock to match the current data.
    /// Safe to call often; serialized against every other refresh.
    func refresh() async {
        let previous = tail
        let task = Task { @MainActor [self] in
            _ = await previous?.value
            await performRefresh()
        }
        tail = task
        await task.value
    }

    private func performRefresh() async {
        // The clock state each baby should show now. A baby without a feed has
        // nothing to count from, so it gets no clock.
        var wanted: [UUID: FeedClockActivityAttributes.ContentState] = [:]
        for baby in FeedService.shared.allBabies()
        where !baby.isArchived && isEnabled(for: baby.id) && !hasLiveAlarm(for: baby.id) {
            guard let last = FeedService.shared.lastFeed(for: baby.id) else { continue }
            wanted[baby.id] = .init(
                babyName: baby.name.isEmpty ? "Baby" : baby.name,
                lastFeedDate: last.timestamp,
                lastFeedLabel: last.feedKind.label,
                nextTurn: FeedRotation.nextCaregiver(for: baby).map(FeedRotation.turnLabel(for:)))
        }

        // Keep the newest visible activity per wanted baby. End everything else
        // (unwanted babies, duplicates, and activities the system already ended).
        var keep: [UUID: Activity<FeedClockActivityAttributes>] = [:]
        var drop: [Activity<FeedClockActivityAttributes>] = []
        let activities = Activity<FeedClockActivityAttributes>.activities
            .sorted { $0.attributes.startedAt > $1.attributes.startedAt }
        for activity in activities {
            let isVisible = activity.activityState == .active || activity.activityState == .stale
            if let id = UUID(uuidString: activity.attributes.babyID),
               wanted[id] != nil, isVisible, keep[id] == nil {
                keep[id] = activity
            } else {
                drop.append(activity)
            }
        }

        for (babyID, state) in wanted {
            let content = ActivityContent(state: state, staleDate: nil)
            if let existing = keep[babyID],
               Date().timeIntervalSince(existing.attributes.startedAt) < replaceAfter {
                await existing.update(content)
                continue
            }
            // Missing, or near the system's 8-hour limit: start a fresh activity.
            // A request only succeeds while the app is in the foreground, so keep
            // the old activity (and update it) if the request fails.
            if start(babyID: babyID, content: content) {
                if let old = keep[babyID] { drop.append(old) }
            } else if let existing = keep[babyID] {
                await existing.update(content)
            }
        }

        for activity in drop {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func start(babyID: UUID, content: ActivityContent<FeedClockActivityAttributes.ContentState>) -> Bool {
        guard areActivitiesEnabled else { return false }
        do {
            _ = try Activity<FeedClockActivityAttributes>.request(
                attributes: FeedClockActivityAttributes(babyID: babyID.uuidString),
                content: content,
                pushType: nil)
            return true
        } catch {
            Logger.reminder.info("Feed clock \(babyID, privacy: .public): request failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// True when this device has a scheduled feed-reminder alarm for the baby. Checks
    /// the alarm daemon too, because the local store can name an alarm that is gone.
    private func hasLiveAlarm(for babyID: UUID) -> Bool {
        guard let id = FeedAlarmStore.shared.alarmID(for: babyID) else { return false }
        return ((try? AlarmManager.shared.alarms) ?? []).contains { $0.id == id }
    }
}
