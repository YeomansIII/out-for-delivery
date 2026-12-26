//
//  DailyFeedTotals.swift
//  Out for Delivery
//
//  Per-day feeding totals behind the Insights "Day by day" chart: how much the baby
//  took from bottles, how many feeds, and how long they nursed, one entry per
//  calendar day. Days run midnight to midnight, the same as the Home fill bar and
//  daily totals, so every number in the app agrees.
//
//  Pure value-type logic like FeedInsights: callers map `Feed` managed objects to
//  `FeedPoint` on the main actor. Descriptive only; nothing here instructs.
//

import Foundation

/// One calendar day's feeding totals.
struct DayFeedTotal: Sendable, Equatable, Identifiable {
    /// Midnight at the start of the day.
    let day: Date
    /// Every logged amount that day (canonical ml). Nursing feeds carry no amount,
    /// so in practice this is bottle intake; it matches `DailyIntakeTarget.totalML`.
    var amountML: Double = 0
    var bottleCount = 0
    var nursingCount = 0
    var nursingMinutes = 0
    /// All feeds that day, of any kind.
    var feedCount = 0
    /// Today is still under way, so its totals are partial.
    let isToday: Bool

    var id: Date { day }

    /// Whether anything was logged. A day with no feeds is missing data, not a day
    /// the baby took nothing, so the chart leaves it blank instead of drawing a zero.
    var hasFeeds: Bool { feedCount > 0 }
}

/// One calendar week of daily totals, for the long-range history chart where a bar
/// per day is too thin to read. Its figures are averages per logged day.
struct WeekFeedTotal: Sendable, Equatable, Identifiable {
    /// Midnight at the start of the week (the calendar's first weekday).
    let weekStart: Date
    /// The days of this week inside the history, oldest first.
    let days: [DayFeedTotal]

    var id: Date { weekStart }

    /// Whether this is the current week, so its figures are still moving.
    var includesToday: Bool { days.contains(where: \.isToday) }

    /// The days the averages are taken over: finished days with feeds logged. Today
    /// counts only when it is the week's sole logged day, so a new week still has a
    /// bar. Days with nothing logged are missing data and never count as zero.
    var averagedDays: [DayFeedTotal] {
        let finished = days.filter { $0.hasFeeds && !$0.isToday }
        return finished.isEmpty ? days.filter(\.hasFeeds) : finished
    }

    var hasFeeds: Bool { !averagedDays.isEmpty }

    /// Mean of `value` per logged day, or 0 with nothing logged.
    func averagePerDay(_ value: (DayFeedTotal) -> Double) -> Double {
        let logged = averagedDays
        guard !logged.isEmpty else { return 0 }
        return logged.map(value).reduce(0, +) / Double(logged.count)
    }
}

enum DailyFeedTotals {
    /// Days from the day of `oldest` through today, inclusive (at least 1).
    static func dayCount(since oldest: Date, now: Date = Date(), calendar: Calendar = .current) -> Int {
        let first = calendar.startOfDay(for: oldest)
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: first, to: today).day ?? 0
        return max(days, 0) + 1
    }

    /// Groups consecutive days into calendar weeks, oldest first.
    static func weekly(_ days: [DayFeedTotal], calendar: Calendar = .current) -> [WeekFeedTotal] {
        var weeks: [WeekFeedTotal] = []
        var current: [DayFeedTotal] = []
        var currentStart: Date?
        for day in days {
            let start = calendar.dateInterval(of: .weekOfYear, for: day.day)?.start ?? day.day
            if start != currentStart, let currentStart {
                weeks.append(WeekFeedTotal(weekStart: currentStart, days: current))
                current = []
            }
            currentStart = start
            current.append(day)
        }
        if let currentStart {
            weeks.append(WeekFeedTotal(weekStart: currentStart, days: current))
        }
        return weeks
    }

    /// One entry per day for the `days` days ending today, oldest first. Days with no
    /// feeds are still present (with `hasFeeds == false`) so the chart keeps its gaps.
    static func build(
        _ feeds: [FeedPoint],
        days: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [DayFeedTotal] {
        let today = calendar.startOfDay(for: now)
        let starts: [Date] = (0..<max(days, 0)).reversed().compactMap {
            calendar.date(byAdding: .day, value: -$0, to: today)
        }
        var totals = starts.map { DayFeedTotal(day: $0, isToday: $0 == today) }
        let index = Dictionary(uniqueKeysWithValues: starts.enumerated().map { ($1, $0) })

        for feed in feeds {
            guard let i = index[calendar.startOfDay(for: feed.date)] else { continue }
            totals[i].feedCount += 1
            totals[i].amountML += feed.volume ?? 0
            switch feed.kind {
            case .bottle: totals[i].bottleCount += 1
            case .breast:
                totals[i].nursingCount += 1
                totals[i].nursingMinutes += feed.minutes ?? 0
            case .unspecified: break
            }
        }
        return totals
    }

    /// The mean of `value` over the days in `totals` that are finished (not today)
    /// and had feeds logged, or nil with fewer than `minimumDays` such days.
    static func average(
        _ totals: some Collection<DayFeedTotal>,
        minimumDays: Int = 3,
        of value: (DayFeedTotal) -> Double
    ) -> (mean: Double, days: Int)? {
        let logged = totals.filter { $0.hasFeeds && !$0.isToday }
        guard logged.count >= max(minimumDays, 1) else { return nil }
        return (logged.map(value).reduce(0, +) / Double(logged.count), logged.count)
    }
}
