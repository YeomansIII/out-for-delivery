//
//  SleepService.swift
//  Out for Delivery
//
//  Single source of truth for sleep mutations, scoped to a baby. Mirrors
//  DiaperService: every mutation routes through the one shared `viewContext` (the
//  same context SwiftUI injects for `@FetchRequest`).
//
//  Sleep is a ranged event, so alongside the usual add / update / delete it exposes a
//  quick start / end pair for the dashboard's one-tap Sleep/Awake toggle. Only one
//  session may be open at a time: `startSleep` returns any already-open session rather
//  than creating a second, and `endSleep` closes the open one (a no-op when awake), so
//  a double-tap or a peer's concurrent toggle can never leave two overlapping sessions.
//

import Foundation
import CoreData
import Observation

@MainActor
@Observable
final class SleepService {
    static let shared = SleepService()

    private let context: NSManagedObjectContext

    private init() {
        // Share the container's view context — a separate context would split the
        // object graph (see ContractionService / FeedService for the rationale).
        self.context = PersistenceController.shared.viewContext
    }

    /// For tests: an instance backed by an isolated in-memory store. The app always
    /// goes through `shared`, which stays on the one shared view context.
    init(context: NSManagedObjectContext) {
        self.context = context
    }

    // MARK: - Fetch helpers

    /// All sleep sessions for a baby, oldest first.
    func sleeps(for babyID: UUID) -> [Sleep] {
        let request = Sleep.fetchRequest()
        request.predicate = NSPredicate(format: "babyID == %@", babyID as CVarArg)
        request.sortDescriptors = [NSSortDescriptor(key: "startDate", ascending: true)]
        return (try? context.fetch(request)) ?? []
    }

    /// The most recent sleep session for a baby, if any.
    func lastSleep(for babyID: UUID) -> Sleep? {
        sleeps(for: babyID).last
    }

    /// The in-progress sleep (baby asleep now), if any. The most recent open session
    /// wins should more than one ever exist.
    func currentSleep(for babyID: UUID) -> Sleep? {
        let request = Sleep.fetchRequest()
        request.predicate = NSPredicate(format: "babyID == %@ AND endDate == nil", babyID as CVarArg)
        request.sortDescriptors = [NSSortDescriptor(key: "startDate", ascending: false)]
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    /// Whether the baby is currently asleep.
    func isAsleep(for babyID: UUID) -> Bool {
        currentSleep(for: babyID) != nil
    }

    /// Total time asleep on `now`'s calendar day. An in-progress session counts up to
    /// `now`; a session spanning midnight contributes only the portion on that day.
    func todaySleepDuration(for babyID: UUID, now: Date = Date()) -> TimeInterval {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: now)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? now
        return sleeps(for: babyID).reduce(0) { total, sleep in
            let segStart = max(sleep.startDate, startOfDay)
            let segEnd = min(sleep.endDate ?? now, endOfDay)
            return total + max(0, segEnd.timeIntervalSince(segStart))
        }
    }

    // MARK: - Quick toggle

    /// Marks the baby asleep now (or at `startDate`). If a session is already open it
    /// is returned unchanged, so a double-tap never opens two overlapping sessions.
    @discardableResult
    func startSleep(for babyID: UUID, at startDate: Date = Date()) -> Sleep {
        if let open = currentSleep(for: babyID) { return open }
        let sleep = Sleep(context: context)
        sleep.id = UUID()
        sleep.babyID = babyID
        sleep.startDate = startDate
        sleep.endDate = nil
        // The Baby is this sleep's share root; relate them so it travels when shared.
        sleep.baby = baby(with: babyID)
        CurrentUserIdentity.shared.stamp(sleep)
        try? context.save()
        return sleep
    }

    /// Ends the current in-progress sleep at `endDate`. A no-op (returns nil) when the
    /// baby is already awake. The wake time is clamped to not precede the start.
    @discardableResult
    func endSleep(for babyID: UUID, at endDate: Date = Date()) -> Sleep? {
        guard let open = currentSleep(for: babyID) else { return nil }
        open.endDate = max(endDate, open.startDate)
        try? context.save()
        return open
    }

    /// Ends an open sleep because something happened that means the baby is awake —
    /// currently, a feed being logged. A no-op if the baby is already awake.
    ///
    /// `date` is the waking event's own time, not necessarily now: a feed logged as
    /// having happened at 3 AM means the baby woke at 3 AM, so the session closes there
    /// and the recorded sleep length stays true.
    ///
    /// Deliberately silent when `date` precedes the open session. Backfilling a feed
    /// from before the baby went down says nothing about whether they're awake now, and
    /// importing a history of old feeds must not end tonight's sleep.
    @discardableResult
    func wake(_ babyID: UUID, at date: Date = Date()) -> Sleep? {
        guard let open = currentSleep(for: babyID), date >= open.startDate else { return nil }
        return endSleep(for: babyID, at: date)
    }

    /// Applies a logged feed to an open sleep. A daytime feed means the baby woke, so it
    /// ends the sleep (see `wake`). A feed during the night's sleep leaves the baby
    /// asleep until a caregiver taps Awake, because a dream feed or an early-morning
    /// feed is followed by more sleep (see `NightFeed`).
    @discardableResult
    func wakeForFeed(_ babyID: UUID, at date: Date, calendar: Calendar = .current) -> Sleep? {
        guard let open = currentSleep(for: babyID) else { return nil }
        let config = baby(with: babyID)?.scheduleSettings.config ?? .sixMonthsThreeNaps
        guard !NightFeed.keepsSleeping(sleepStart: open.startDate, feedTime: date, config: config, calendar: calendar)
        else { return nil }
        return wake(babyID, at: date)
    }

    // MARK: - Mutations

    /// Creates and saves a sleep session (used for backfilling a past sleep). A nil
    /// `endDate` records an in-progress session.
    @discardableResult
    func addSleep(
        for babyID: UUID,
        startDate: Date,
        endDate: Date?,
        note: String? = nil
    ) -> Sleep {
        let sleep = Sleep(context: context)
        sleep.id = UUID()
        sleep.babyID = babyID
        sleep.startDate = startDate
        sleep.endDate = endDate
        sleep.note = note?.nonEmpty
        sleep.baby = baby(with: babyID)
        CurrentUserIdentity.shared.stamp(sleep)
        try? context.save()
        return sleep
    }

    /// Edits a logged sleep's times and note. A nil `endDate` re-opens the session.
    func update(
        _ sleep: Sleep,
        startDate: Date,
        endDate: Date?,
        note: String?
    ) {
        sleep.startDate = startDate
        sleep.endDate = endDate
        sleep.note = note?.nonEmpty
        try? context.save()
    }

    func delete(_ sleep: Sleep) {
        context.delete(sleep)
        try? context.save()
    }

    func baby(with id: UUID) -> Baby? {
        let request = Baby.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }
}
