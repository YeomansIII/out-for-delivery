//
//  ScheduleAssumptions.swift
//  Out for Delivery
//
//  Fills in the sleeps nobody logged. A caregiver logs feeds and only mentions sleep when
//  it did not go to plan, so every nap whose planned time has come is taken to have
//  happened, and bedtime too. What was logged always wins, and feeds count as evidence:
//  a baby being fed is awake.
//
//  Assumed sleeps exist only in the plan. They are never saved as sleep records.
//

import Foundation

extension ScheduleDayLog {

    /// This day with the unlogged naps and bedtime filled in up to `now`. Each one is
    /// placed where the plan had it at the wake before it, so the past does not shift as
    /// the day goes on.
    nonisolated func assumingPlan(
        now: Date,
        awake: [AwakeSpan] = [],
        config: ScheduleConfig = .sixMonthsThreeNaps,
        calendar: Calendar = .current
    ) -> ScheduleDayLog {
        guard var lastWake = wake else { return self }
        let clock = ScheduleClock(day: day, calendar: calendar)
        func minutes(_ count: Int) -> TimeInterval { TimeInterval(count * 60) }

        var result = self
        result.naps = []
        result.nightStart = nil
        var logged = naps[...]

        /// The next nap the plan would hold after `lastWake`, moved past any time the
        /// baby is known to have been awake. nil when no more naps fit.
        func nextNap() -> ScheduleProjection.Nap? {
            result.notBefore = nil
            while let plan = ScheduleEngine.project(result, now: lastWake, config: config, calendar: calendar),
                  let nap = plan.naps.first(where: { $0.state == .planned || $0.state == .due }) {
                if let span = awake.first(where: { $0.start < nap.end && $0.end > nap.start }) {
                    result.notBefore = span.end
                } else if let feed = feeds.first(where: {
                    $0.time >= nap.start && $0.time < min(nap.start + minutes(config.assumedNapWokenAfterMinutes), nap.end)
                }) {
                    result.notBefore = clock.settled(after: feed.time, config: config)
                } else {
                    return nap
                }
            }
            return nil
        }

        while true {
            let nap = nextNap()
            let clearBy = nap.map { $0.end + minutes(config.assumedNapClearMinutes) }

            // A logged sleep that leaves no room for the assumed nap takes its place.
            if let sleep = logged.first, clearBy.map({ $0 > sleep.start }) ?? true {
                result.naps.append(sleep)
                logged.removeFirst()
                guard let end = sleep.end else { return result }
                lastWake = end
                continue
            }
            if let nightStart, clearBy.map({ $0 > nightStart }) ?? true {
                result.nightStart = nightStart
                return result
            }
            guard let nap else { break }
            guard nap.start < now else { return result }

            let fed = feeds.first {
                $0.time >= nap.start + minutes(config.assumedNapWokenAfterMinutes) && $0.time < nap.end
            }
            let end = fed?.time ?? nap.end
            result.naps.append(SleepSpan(start: nap.start, end: end, isAssumed: true))
            guard end <= now else { return result }
            lastWake = end
        }

        // The naps are over. Bedtime went to plan too, unless a feed ran past it.
        guard let plan = ScheduleEngine.project(result, now: lastWake, config: config, calendar: calendar) else { return result }
        var bedtime = plan.bedtime
        for feed in feeds where feed.time >= bedtime - minutes(10) && feed.time < bedtime + minutes(60) {
            bedtime = clock.settled(after: feed.time, config: config)
        }
        if bedtime <= now {
            result.nightStart = bedtime
            result.nightIsAssumed = true
        } else if bedtime > plan.bedtime {
            result.notBefore = bedtime
        }
        return result
    }
}

extension ScheduleClock {
    /// When a baby who is awake at `date` could next be asleep, on the five minutes.
    nonisolated func settled(after date: Date, config: ScheduleConfig) -> Date {
        let minute = minute(of: date) + config.settleMinutes
        return self.date(atMinute: (minute + 4) / 5 * 5)
    }
}
