//
//  ScheduleDayLog.swift
//  Out for Delivery
//
//  Turns a baby's raw sleep and feed records into the one day the schedule engine
//  plans from. The app stores every sleep the same way, so this file decides which
//  ones were the night, which were naps, and when the day began.
//
//  Pure value-type logic: callers map `Sleep` and `Feed` managed objects on the main
//  actor.
//

import Foundation

/// A sleep reduced to its times. `end` is nil while a logged sleep is still open.
nonisolated struct SleepSpan: Equatable, Sendable {
    var start: Date
    var end: Date?
    /// Nobody logged it; it is taken to have gone as planned. Its `end` is always set
    /// and is still to come while the nap is running.
    var isAssumed = false
}

/// A time a caregiver said the baby was awake, so no nap is assumed in it.
nonisolated struct AwakeSpan: Codable, Equatable, Sendable {
    var start: Date
    var end: Date
}

/// A feed reduced to what the schedule needs. `amountML` is nil when no amount was
/// recorded, which includes nursing.
nonisolated struct LoggedFeed: Equatable, Sendable {
    var time: Date
    var amountML: Double?
}

/// One day of logged events, from the morning wake to the end of that night.
nonisolated struct ScheduleDayLog: Equatable, Sendable {
    /// How the morning wake time was found.
    enum WakeSource: Equatable, Sendable {
        /// Entered by a caregiver for today.
        case caregiver
        /// The end of the night's sleep.
        case sleepLog
        /// The night was not logged, so the first morning feed stands in for it.
        case firstFeed
        /// Only a nap was logged, so the wake is counted back from it.
        case firstNap
        /// There was a feed before the day starts and nothing since, so the baby is
        /// taken to have slept on until the usual time.
        case usualTime
    }

    /// Midnight at the start of the day being planned. Before `nightEnds` this is still
    /// yesterday, because the night belongs to the day it follows.
    var day: Date
    /// nil until the day has started, or when nothing logged shows when it did.
    var wake: Date?
    var wakeSource: WakeSource?
    /// Naps in order. The last one has no `end` while the baby is napping.
    var naps: [SleepSpan] = []
    /// Every feed since midnight in order, including night feeds.
    var feeds: [LoggedFeed] = []
    /// When the baby went down for the night, once they have.
    var nightStart: Date?
    /// The caregiver chose to skip today's optional last nap.
    var skipsLastNap = false
    /// The night began at the planned bedtime because nobody logged it.
    var nightIsAssumed = false
    /// The baby is known to be awake until then, so no nap or bedtime is planned sooner.
    var notBefore: Date?
}

extension ScheduleDayLog {
    /// An open sleep older than this was never closed, so it says nothing about today.
    nonisolated static let longestPlausibleSleep: TimeInterval = 16 * 3600

    nonisolated init(
        sleeps: [SleepSpan],
        feeds: [LoggedFeed],
        now: Date,
        enteredWake: Date? = nil,
        skipsLastNap: Bool = false,
        config: ScheduleConfig = .sixMonthsThreeNaps,
        calendar: Calendar = .current
    ) {
        let clock = ScheduleClock(containing: now, dayBegins: config.nightEnds, calendar: calendar)
        let nowMinute = clock.minute(of: now)
        day = clock.day
        self.skipsLastNap = skipsLastNap
        self.feeds = feeds
            .filter { $0.time >= clock.day && $0.time <= now }
            .sorted { $0.time < $1.time }

        let relevant = sleeps
            .filter { sleep in
                guard sleep.start <= now else { return false }
                if let end = sleep.end { return end > sleep.start && end > clock.day }
                return now.timeIntervalSince(sleep.start) < Self.longestPlausibleSleep
            }
            .sorted { $0.start < $1.start }

        // Last night: anything that began before the day starts.
        let lastNight = relevant.filter { clock.minute(of: $0.start) < config.dayStarts }
        var daytime = relevant.filter { clock.minute(of: $0.start) >= config.dayStarts }

        // Tonight: the first evening sleep. A short one that began just before the
        // earliest bedtime and is already over was a late nap instead.
        if let index = daytime.firstIndex(where: { sleep in
            let start = clock.minute(of: sleep.start)
            guard start >= config.eveningSleepStarts else { return false }
            guard start < config.skippedNapBedtimeEarliest, let end = sleep.end else { return true }
            return clock.minute(of: end) - start > config.shortNapMinutes
        }) {
            nightStart = daytime[index].start
            daytime.removeSubrange(index...)
        }

        naps = daytime.reduce(into: []) { merged, sleep in
            if let last = merged.last, let lastEnd = last.end,
               clock.minute(of: sleep.start) - clock.minute(of: lastEnd) <= config.napMergeGapMinutes {
                merged[merged.count - 1].end = sleep.end
            } else {
                merged.append(sleep)
            }
        }

        if let enteredWake, enteredWake >= clock.day, enteredWake <= now {
            wake = enteredWake
            wakeSource = .caregiver
            return
        }

        // The night has to be over before the day can begin.
        guard !lastNight.contains(where: { $0.end == nil }) else { return }

        if let lastEnd = lastNight.compactMap(\.end).max(), clock.minute(of: lastEnd) >= config.nightEnds {
            // Up between 5 and 6 may still go back down, so wait and see.
            if clock.minute(of: lastEnd) >= config.dayStarts || nowMinute >= config.dayStarts {
                wake = lastEnd
                wakeSource = .sleepLog
            }
        } else if nowMinute >= config.usualWake,
                  self.feeds.contains(where: { (config.nightEnds..<config.dayStarts).contains(clock.minute(of: $0.time)) }),
                  !self.feeds.contains(where: { (config.dayStarts...config.usualWake).contains(clock.minute(of: $0.time)) }),
                  naps.first.map({ clock.minute(of: $0.start) > config.usualWake }) ?? true {
            wake = clock.date(atMinute: config.usualWake)
            wakeSource = .usualTime
        } else if let feed = self.feeds.first(where: { clock.minute(of: $0.time) >= config.dayStarts }),
                  naps.first.map({ feed.time <= $0.start }) ?? true,
                  nightStart.map({ feed.time < $0 }) ?? true {
            wake = feed.time
            wakeSource = .firstFeed
        } else if let nap = naps.first, let rule = config.naps.first {
            wake = clock.date(atMinute: max(clock.minute(of: nap.start) - rule.idealAwakeMinutes, config.nightEnds))
            wakeSource = .firstNap
        }
    }
}

// MARK: - Night feeds

nonisolated enum NightFeed {
    /// Whether a feed logged during an open sleep should leave the baby asleep: the
    /// sleep is the night's, and the feed falls before the day starts. A dream feed or
    /// a 5 AM feed is given to a baby who goes straight back down, so ending the sleep
    /// there would make the rest of the night look like a nap.
    static func keepsSleeping(
        sleepStart: Date,
        feedTime: Date,
        config: ScheduleConfig = .sixMonthsThreeNaps,
        calendar: Calendar = .current
    ) -> Bool {
        let length = feedTime.timeIntervalSince(sleepStart)
        guard length >= 0, length < ScheduleDayLog.longestPlausibleSleep else { return false }
        func isNight(_ date: Date) -> Bool {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            let minute = ScheduleConfig.clock(parts.hour ?? 0, parts.minute ?? 0)
            return minute >= config.skippedNapBedtimeEarliest || minute < config.dayStarts
        }
        return isNight(sleepStart) && isNight(feedTime)
    }
}

// MARK: - Clock conversion

/// Converts between dates and minutes after one day's midnight. It reads the clock on
/// the wall rather than elapsed time, so 7:00 PM is 1140 on a daylight-saving day too.
/// Times after the next midnight run past 1440.
nonisolated struct ScheduleClock: Sendable {
    let day: Date
    let calendar: Calendar

    init(day: Date, calendar: Calendar) {
        self.day = calendar.startOfDay(for: day)
        self.calendar = calendar
    }

    /// The day `now` belongs to when days begin at `dayBegins` instead of midnight.
    init(containing now: Date, dayBegins: Int, calendar: Calendar) {
        let today = ScheduleClock(day: now, calendar: calendar)
        if today.minute(of: now) < dayBegins,
           let yesterday = calendar.date(byAdding: .day, value: -1, to: today.day) {
            self.init(day: yesterday, calendar: calendar)
        } else {
            self = today
        }
    }

    func minute(of date: Date) -> Int {
        let days = calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: date)).day ?? 0
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return days * 1440 + ScheduleConfig.clock(parts.hour ?? 0, parts.minute ?? 0)
    }

    func date(atMinute minute: Int) -> Date {
        let days = Int((Double(minute) / 1440).rounded(.down))
        let rest = minute - days * 1440
        let base = calendar.date(byAdding: .day, value: days, to: day) ?? day
        return calendar.date(bySettingHour: rest / 60, minute: rest % 60, second: 0, of: base)
            ?? base.addingTimeInterval(TimeInterval(rest * 60))
    }
}
