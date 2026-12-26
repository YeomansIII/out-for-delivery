//
//  FeedService.swift
//  Out for Delivery
//
//  Single source of truth for feed mutations (log / edit / delete), scoped to a
//  baby. Mirrors ContractionService: it routes every mutation through the one
//  shared `viewContext` (the same context SwiftUI injects for `@FetchRequest`) and,
//  after each change, re-arms the feed-on-demand reminder via FeedReminderManager.
//

import Foundation
import CoreData
import Observation

@MainActor
@Observable
final class FeedService {
    static let shared = FeedService()

    private let context: NSManagedObjectContext

    private init() {
        // Share the container's view context — the same one SwiftUI injects for
        // `@FetchRequest`. A separate context would split the object graph and let
        // deleted rows reappear on save (see ContractionService for the rationale).
        self.context = PersistenceController.shared.viewContext
    }

    // MARK: - Fetch helpers

    /// All feeds for a baby, oldest first.
    func feeds(for babyID: UUID) -> [Feed] {
        let request = Feed.fetchRequest()
        request.predicate = NSPredicate(format: "babyID == %@", babyID as CVarArg)
        request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]
        return (try? context.fetch(request)) ?? []
    }

    /// The most recent feed for a baby, if any.
    func lastFeed(for babyID: UUID) -> Feed? {
        feeds(for: babyID).last
    }

    /// Seconds since the most recent feed — the headline newborn metric.
    func timeSinceLastFeed(for babyID: UUID, now: Date = Date()) -> TimeInterval? {
        guard let last = lastFeed(for: babyID) else { return nil }
        return now.timeIntervalSince(last.timestamp)
    }

    /// This baby's feeds flattened into the pure value type the pattern model consumes.
    /// The single crossing point from the managed-object graph into `FeedInsights`.
    func feedPoints(for babyID: UUID) -> [FeedPoint] {
        feeds(for: babyID).map {
            FeedPoint(date: $0.timestamp, kind: $0.feedKind, volume: $0.volume, minutes: $0.nursingMinutes)
        }
    }

    /// The baby's time-of-day feeding model over the recent window.
    func insights(for babyID: UUID, now: Date = Date()) -> FeedInsights {
        FeedInsights(feeds: feedPoints(for: babyID), now: now)
    }

    /// The interval the reminder should actually use: the caregiver's fixed value, or —
    /// when they've opted in — one derived from this baby's own pattern, bounded by
    /// their ceiling. Shared by the scheduler and the settings UI so both agree.
    func effectiveReminderInterval(for baby: Baby, now: Date = Date()) -> TimeInterval {
        guard baby.feedReminderAdaptive, let last = lastFeed(for: baby.id)?.timestamp else {
            return baby.feedReminderInterval
        }
        return insights(for: baby.id, now: now).adaptiveInterval(
            lastFeed: last,
            configured: baby.feedReminderInterval,
            maxInterval: baby.feedReminderMaxInterval
        )
    }

    // MARK: - Mutations

    /// Creates and saves a feed with the given details, then re-arms the reminder.
    /// Returns the new feed. Created only when the caregiver confirms, so logging
    /// never races a sheet presentation.
    @discardableResult
    func addFeed(
        for babyID: UUID,
        timestamp: Date = Date(),
        kind: FeedKind = .unspecified,
        volume: Double? = nil,
        bottle: BottleContent? = nil,
        leftMinutes: Int? = nil,
        rightMinutes: Int? = nil,
        note: String? = nil,
        caregiver: FeedCaregiver? = nil
    ) -> Feed {
        let feed = Feed(context: context)
        feed.id = UUID()
        feed.babyID = babyID
        feed.timestamp = timestamp
        feed.feedKind = kind
        feed.volume = volume
        feed.bottle = bottle
        feed.leftMinutes = leftMinutes
        feed.rightMinutes = rightMinutes
        feed.note = note?.nonEmpty
        // The Baby is this feed's share root; relate them so the feed travels with
        // the baby when shared. babyID stays set for the per-baby fetch predicate.
        feed.baby = baby(with: babyID)
        CurrentUserIdentity.shared.stamp(feed)
        if let caregiver { assign(caregiver, to: feed) }
        try? context.save()
        // A baby that's feeding isn't asleep. If a sleep session is open and this feed
        // falls inside it, the feed *is* the wake-up — close the sleep at the feed's own
        // time rather than leaving a session running underneath it. Note this covers the
        // nursing timer too: it saves with the session's start time, so the sleep ends
        // when nursing began, not when the timer was stopped. Night feeds are the
        // exception: the baby stays asleep until a caregiver taps Awake.
        SleepService.shared.wakeForFeed(babyID, at: timestamp)
        rescheduleReminder(for: babyID)
        return feed
    }

    /// Edits a logged feed's time, kind, and per-kind detail: bottle `volume`
    /// (ml, canonical) and breast nursing minutes per side. Pass `nil` for fields
    /// that don't apply to the chosen kind. A non-nil `caregiver` changes who did the
    /// feed (for a feed logged on another person's phone); nil keeps it.
    func update(
        _ feed: Feed,
        timestamp: Date,
        kind: FeedKind,
        volume: Double?,
        bottle: BottleContent?,
        leftMinutes: Int?,
        rightMinutes: Int?,
        note: String?,
        caregiver: FeedCaregiver? = nil
    ) {
        feed.timestamp = timestamp
        feed.feedKind = kind
        feed.volume = volume
        feed.bottle = bottle
        feed.leftMinutes = leftMinutes
        feed.rightMinutes = rightMinutes
        feed.note = note?.nonEmpty
        if let caregiver { assign(caregiver, to: feed) }
        try? context.save()
        // The reschedule also refreshes the Live Activities, which show whose turn is next.
        rescheduleReminder(for: feed.babyID)
    }

    /// Records who did a feed. The feeding rotation counts the feed for this person.
    private func assign(_ caregiver: FeedCaregiver, to feed: Feed) {
        feed.loggedByID = caregiver.id
        feed.loggedByName = caregiver.name
    }

    func delete(_ feed: Feed) {
        let babyID = feed.babyID
        context.delete(feed)
        try? context.save()
        rescheduleReminder(for: babyID)
    }

    /// Persist external mutations made to a managed object in the shared context —
    /// e.g. a reminder settings change, or the Stop intent writing
    /// `Baby.feedReminderAcknowledgedAt`.
    func save() {
        try? context.save()
    }

    // MARK: - Import

    /// Bulk-imports feeds for one baby (CSV import). Records whose (timestamp, kind)
    /// already exists are skipped, so re-importing the same file is idempotent.
    /// Saves once and re-arms the reminder a single time afterwards.
    @discardableResult
    func importFeeds(for babyID: UUID, records: [FeedImport]) -> (imported: Int, duplicates: Int) {
        var existing = Set(feeds(for: babyID).map { Self.feedKey(timestamp: $0.timestamp, kind: $0.kind) })
        let baby = baby(with: babyID)
        var imported = 0
        var duplicates = 0
        for record in records {
            let key = Self.feedKey(timestamp: record.timestamp, kind: record.kind.rawValue)
            if existing.contains(key) {
                duplicates += 1
                continue
            }
            existing.insert(key)
            let feed = Feed(context: context)
            feed.id = UUID()
            feed.babyID = babyID
            feed.timestamp = record.timestamp
            feed.feedKind = record.kind
            feed.volume = record.volume
            feed.leftMinutes = record.leftMinutes
            feed.rightMinutes = record.rightMinutes
            feed.note = record.note
            feed.baby = baby
            CurrentUserIdentity.shared.stamp(feed)
            imported += 1
        }
        if imported > 0 {
            try? context.save()
            rescheduleReminder(for: babyID)
        }
        return (imported, duplicates)
    }

    /// De-dup key for a feed, rounding the timestamp to the whole second to absorb
    /// any sub-second float drift across an export/import round trip.
    private static func feedKey(timestamp: Date, kind: String) -> String {
        "\(Int(timestamp.timeIntervalSinceReferenceDate.rounded()))-\(kind)"
    }

    // MARK: - Reminder coordination

    /// Re-arms (or clears) the baby's feed-on-demand reminder after a feed change.
    func rescheduleReminder(for babyID: UUID) {
        guard let baby = baby(with: babyID) else { return }
        Task { await FeedReminderManager.shared.reschedule(for: baby) }
    }

    func baby(with id: UUID) -> Baby? {
        let request = Baby.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    /// All babies (including archived). Used by FeedReminderManager to reconcile
    /// armed alarms against every baby that could own one.
    func allBabies() -> [Baby] {
        let request = Baby.fetchRequest()
        return (try? context.fetch(request)) ?? []
    }
}

/// Pure feed-on-demand reminder timing, shared by FeedReminderManager (to schedule
/// the AlarmKit countdown) and the UI (to show "next reminder"). Kept free of
/// Core Data / AlarmKit so it is unit-testable in isolation.
enum FeedMath {
    /// When the reminder should fire: (last feed, or now if none) + interval.
    static func reminderFireDate(lastFeed: Date?, interval: TimeInterval, now: Date = Date()) -> Date {
        (lastFeed ?? now).addingTimeInterval(interval)
    }

    /// Seconds from `now` until the reminder fires, clamped to at least `minimum`
    /// (AlarmKit countdowns need a positive duration, and an overdue feed should
    /// alert almost immediately rather than be skipped).
    static func remainingUntilFire(
        lastFeed: Date?,
        interval: TimeInterval,
        now: Date = Date(),
        minimum: TimeInterval = 1
    ) -> TimeInterval {
        max(minimum, reminderFireDate(lastFeed: lastFeed, interval: interval, now: now).timeIntervalSince(now))
    }

    /// The outcome of deciding whether to arm a baby's reminder. Pure so both the
    /// scheduler (FeedReminderManager) and the UI (reminder card / "next reminder")
    /// agree without touching Core Data or AlarmKit.
    enum ReminderDecision: Equatable {
        /// Arm a countdown firing at `fireDate`, `remaining` seconds from now.
        case arm(fireDate: Date, remaining: TimeInterval)
        /// Do not arm; clear any existing alarm.
        case suppress
    }

    /// Decide whether/what to arm for a baby.
    /// - Parameters:
    ///   - enabled/archived: the reminder toggle and archive state.
    ///   - lastFeed: most recent feed timestamp (nil = none yet, counts from now).
    ///   - interval: reminder interval in seconds.
    ///   - acknowledgedAt: when Stop was last tapped on any device; suppresses arming
    ///     for a window that's already been dismissed.
    static func reminderDecision(
        enabled: Bool,
        archived: Bool,
        lastFeed: Date?,
        interval: TimeInterval,
        acknowledgedAt: Date?,
        now: Date = Date(),
        minimum: TimeInterval = 1
    ) -> ReminderDecision {
        guard enabled, !archived else { return .suppress }
        let fireDate = reminderFireDate(lastFeed: lastFeed, interval: interval, now: now)

        // Overdue: the window already elapsed (the alarm fired, was perhaps dismissed,
        // or the app was closed through it). Re-arming would clamp to ~1s and ring
        // again immediately — a loop. Stay quiet until a new feed resets the clock.
        guard fireDate > now else { return .suppress }

        // Acknowledged: Stop was tapped for this window (ack at/after its fire time). A
        // newer feed pushes fireDate past the ack, so ack < fireDate and we re-arm.
        if let acknowledgedAt, acknowledgedAt >= fireDate { return .suppress }

        return .arm(fireDate: fireDate, remaining: max(minimum, fireDate.timeIntervalSince(now)))
    }
}
