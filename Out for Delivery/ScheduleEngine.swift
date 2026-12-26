//
//  ScheduleEngine.swift
//  Out for Delivery
//
//  Projects the rest of a baby's day (naps, feeds, bedtime, dream feed) from what has
//  been logged so far. A pure function of the log, the time and a `ScheduleConfig`, so
//  it can be re-run on every change and always plans forward from what really happened.
//
//  The plan is informational. It never alerts, and the only amount it offers is for the
//  dream feed, worked out from the daily target the caregiver entered.
//

import Foundation

/// The caregiver's own feeding numbers, in canonical milliliters.
nonisolated struct FeedingGoal: Equatable, Sendable {
    var usualBottleML: Double
    /// The daily range the caregiver entered, if they have.
    var targetML: ClosedRange<Double>?
    /// Amounts are rounded up to a multiple of this: half an ounce by default.
    var stepML = 29.5735 / 2
    /// The most the dream feed may differ from the usual bottle.
    var dreamFeedSwingML = 29.5735
}

nonisolated struct ScheduleProjection: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case done
        /// Happening now (a nap only).
        case active
        /// Its time has come and it has not been logged.
        case due
        case planned
    }

    struct Nap: Equatable, Sendable {
        /// 1 for the first nap of the day.
        var number: Int
        var start: Date
        var end: Date
        var state: State
        var minutes: Int
        /// Nobody logged it, so it is taken to have gone as planned.
        var isAssumed = false
    }

    enum FeedRole: Equatable, Sendable {
        case logged
        /// On waking, in the morning or from a nap.
        case wake
        /// A small feed to offer if the baby is hungry, before a long gap.
        case optional
        case bedtime
    }

    struct Feed: Equatable, Sendable {
        var time: Date
        var role: FeedRole
        var state: State
        /// What was logged; nil for a feed still to come.
        var amountML: Double?
        /// The bedtime feed follows another feed closely, so expect a smaller one.
        var isFlexible = false
    }

    struct DreamFeed: Equatable, Sendable {
        var time: Date
        var state: State
        /// nil when the caregiver has set no target, or when a feed today has no amount
        /// recorded and the day's total is therefore unknown.
        var suggestedML: Double?
    }

    /// Why today's plan differs from the usual one.
    enum Adjustment: Equatable, Sendable {
        case shortNap(number: Int, minutes: Int)
        case lateStart
        case lastNapSkipped(byCaregiver: Bool)
    }

    var naps: [Nap]
    var feeds: [Feed]
    var bedtime: Date
    var bedtimeState: State
    var routineStart: Date
    var dreamFeed: DreamFeed?
    var adjustments: [Adjustment]
    /// While a nap is running, when the plan has the baby up.
    var wakeBy: Date?
    /// Sleep in naps today, logged and planned.
    var daySleepMinutes: Int
    /// Logged today plus the feeds still expected before the dream feed.
    var expectedBeforeDreamFeedML: Double?

    var skipsLastNap: Bool {
        adjustments.contains { if case .lastNapSkipped = $0 { true } else { false } }
    }
}

/// How the evening depends on when a running nap ends.
nonisolated struct NapChoice: Equatable, Sendable {
    /// Up by this time and the last nap still fits.
    var keepsLastNapUntil: Date
    var bedtimeWithLastNap: Date
    var bedtimeWithoutLastNap: Date
}

nonisolated enum ScheduleEngine {

    /// The plan for the log's day, or nil while the day has not started.
    static func project(
        _ log: ScheduleDayLog,
        now: Date,
        goal: FeedingGoal? = nil,
        config: ScheduleConfig = .sixMonthsThreeNaps,
        calendar: Calendar = .current
    ) -> ScheduleProjection? {
        guard let wake = log.wake, !config.naps.isEmpty else { return nil }
        let clock = ScheduleClock(day: log.day, calendar: calendar)
        var planner = Planner(log: log, wake: clock.minute(of: wake), now: clock.minute(of: now),
                              goal: goal, config: config, clock: clock)
        return planner.run()
    }

    /// While a nap before the last one is running: how late it can end and still leave
    /// room for the last nap. nil when the answer would not change the evening.
    static func napChoice(
        _ log: ScheduleDayLog,
        now: Date,
        config: ScheduleConfig = .sixMonthsThreeNaps,
        calendar: Calendar = .current
    ) -> NapChoice? {
        guard let napping = log.naps.last, napping.end.map({ $0 > now }) ?? true, !log.skipsLastNap else { return nil }
        let clock = ScheduleClock(day: log.day, calendar: calendar)
        var kept: (end: Date, bedtime: Date)?
        // Try each later wake time, on the five minutes, until the last nap drops out.
        var minute = Planner.roundUp(clock.minute(of: now))
        for _ in 0..<48 {
            let end = clock.date(atMinute: minute)
            var ended = log
            ended.naps[ended.naps.count - 1].end = end
            guard end > napping.start,
                  let plan = project(ended, now: end, config: config, calendar: calendar) else { return nil }
            if plan.skipsLastNap {
                return kept.map {
                    NapChoice(keepsLastNapUntil: $0.end, bedtimeWithLastNap: $0.bedtime,
                              bedtimeWithoutLastNap: plan.bedtime)
                }
            }
            kept = (end, plan.bedtime)
            minute += 5
        }
        return nil
    }
}

// MARK: - Planner

/// The working state of one projection. All times are minutes after the day's midnight.
nonisolated private struct Planner {
    typealias State = ScheduleProjection.State

    struct Nap {
        var start: Int
        var end: Int
        var state: State
        var isAssumed = false
        var length: Int { end - start }
    }

    struct Feed {
        var time: Int
        var role: ScheduleProjection.FeedRole
        var isFlexible = false
    }

    let log: ScheduleDayLog
    let wake: Int
    let now: Int
    let goal: FeedingGoal?
    let config: ScheduleConfig
    let clock: ScheduleClock

    private var naps: [Nap] = []
    private var skipped = false

    init(log: ScheduleDayLog, wake: Int, now: Int, goal: FeedingGoal?, config: ScheduleConfig, clock: ScheduleClock) {
        self.log = log
        self.wake = wake
        self.now = now
        self.goal = goal
        self.config = config
        self.clock = clock
    }

    static func round5(_ minute: Int) -> Int { Int((Double(minute) / 5).rounded()) * 5 }
    static func roundUp(_ minute: Int) -> Int { Int((Double(minute) / 5).rounded(.up)) * 5 }

    private var isLateStart: Bool { wake >= config.lateStart }
    private var isNight: Bool { log.nightStart != nil }
    private var daySleep: Int { naps.reduce(0) { $0 + $1.length } }
    private var hadShortNap: Bool { naps.contains { $0.length <= config.shortNapMinutes } }
    /// When the baby last woke, or will after the naps placed so far.
    private var lastWake: Int { naps.last?.end ?? wake }
    /// Whether the next nap follows a wake that has already happened, so that the
    /// current time limits when it can start.
    private var isAwakeNow: Bool { naps.allSatisfy { $0.state == .done } }
    /// The earliest the next nap can start, once the baby is awake.
    private var soonest: Int { max(now, log.notBefore.map(clock.minute) ?? 0) }

    mutating func run() -> ScheduleProjection {
        placeLoggedNaps()
        if !isNight { planNaps() }
        let bedtime = log.nightStart.map(clock.minute) ?? plannedBedtime()
        let upcoming = isNight ? [] : planFeeds(bedtime: bedtime)
        return projection(bedtime: bedtime, upcoming: upcoming)
    }

    // MARK: Naps

    private mutating func placeLoggedNaps() {
        for span in log.naps {
            let start = clock.minute(of: span.start)
            if let end = span.end.map(clock.minute) {
                naps.append(Nap(start: start, end: end, state: end > now ? .active : .done, isAssumed: span.isAssumed))
            } else {
                naps.append(Nap(start: start, end: max(now, plannedWake(napStart: start)), state: .active))
            }
        }
    }

    /// When a nap that is running should end.
    private func plannedWake(napStart: Int) -> Int {
        let index = naps.count
        let rule = config.naps[min(index, config.naps.count - 1)]
        var end = napStart + min(plannedLength(rule), sleepLeft(before: index))
        if rule.isOptional || index >= config.naps.count {
            end = min(end, config.bedtimeStretch - config.awakeBeforeBedAfterMicroNapMinutes)
        }
        return Self.round5(max(end, napStart + config.shortestNapMinutes))
    }

    private func plannedLength(_ rule: ScheduleConfig.NapRule) -> Int {
        if isLateStart { return rule.lateStartMinutes }
        return hadShortNap ? rule.maxMinutes : rule.targetMinutes
    }

    /// What is left of the day-sleep cap for the nap at `index`, holding back enough
    /// for the optional nap after it.
    private func sleepLeft(before index: Int) -> Int {
        let holdsBack = index < config.naps.count - 1 && config.naps.last?.isOptional == true && !log.skipsLastNap
        return config.daySleepCapMinutes - daySleep - (holdsBack ? config.microNapMinutes : 0)
    }

    private mutating func planNaps() {
        while naps.count < config.naps.count {
            let index = naps.count
            let rule = config.naps[index]
            let ideal = max(lastWake + rule.idealAwakeMinutes, index == 0 ? config.firstNapEarliest : 0)
            if rule.isOptional {
                guard let nap = optionalNap(rule, ideal: ideal) else {
                    skipped = true
                    return
                }
                naps.append(nap)
            } else {
                let length = max(config.shortestNapMinutes, min(plannedLength(rule), sleepLeft(before: index)))
                let usual = nap(at: ideal, length: length)
                if usual.end + awakeBeforeBed(afterNapOf: length) <= config.bedtimeStretch {
                    naps.append(usual)
                } else if let late = latestFittingNap(rule, ideal: ideal, room: length,
                                                      lengths: [length, 60, 45, 30, config.microNapMinutes]) {
                    // The day is running so late that the full nap would push bedtime back.
                    naps.append(late)
                } else {
                    skipped = true
                    return
                }
            }
        }
        // Naps that finished very early can leave the afternoon too long. Bridge it.
        while config.skippedNapBedtimeEarliest - lastWake > config.longestAwakeMinutes, let rule = config.naps.last {
            let next = nap(at: lastWake + rule.idealAwakeMinutes, length: config.microNapMinutes)
            guard next.end <= config.bedtimeLatest - config.awakeBeforeBedAfterMicroNapMinutes else { return }
            naps.append(next)
        }
    }

    /// A nap at `start`, or as soon as possible if that has already passed.
    private func nap(at start: Int, length: Int) -> Nap {
        let start = Self.round5(start)
        if isAwakeNow, soonest >= start {
            return Nap(start: soonest, end: soonest + length, state: soonest <= now ? .due : .planned)
        }
        return Nap(start: start, end: start + length, state: .planned)
    }

    private func optionalNap(_ rule: ScheduleConfig.NapRule, ideal: Int) -> Nap? {
        guard !log.skipsLastNap else { return nil }
        // The cap gives way to a micro-nap when skipping would mean a very long stretch awake.
        let mustNap = config.skippedNapBedtimeEarliest - lastWake > config.longestAwakeMinutes
        let room = max(config.daySleepCapMinutes - daySleep, mustNap ? config.microNapMinutes : 0)
        let wanted = hadShortNap ? rule.maxMinutes : isLateStart ? rule.lateStartMinutes : rule.targetMinutes
        let lengths = [wanted, rule.targetMinutes, config.microNapMinutes, min(room, config.microNapMinutes)]
        return latestFittingNap(rule, ideal: ideal, room: room, lengths: lengths.filter { $0 <= wanted })
    }

    /// The first of `lengths` that fits, as close to the ideal start as still leaves
    /// bedtime on time, or nil when none does.
    private func latestFittingNap(_ rule: ScheduleConfig.NapRule, ideal: Int, room: Int, lengths: [Int]) -> Nap? {
        let earliest = isAwakeNow ? max(lastWake + rule.minAwakeMinutes, soonest) : lastWake + rule.minAwakeMinutes

        func fit(_ length: Int, bedtimeBy: Int) -> Nap? {
            guard length >= config.shortestNapMinutes, length <= room else { return nil }
            let latest = bedtimeBy - awakeBeforeBed(afterNapOf: length) - length
            guard earliest <= latest else { return nil }
            return nap(at: min(max(ideal, earliest), latest), length: length)
        }

        for length in lengths {
            if let nap = fit(length, bedtimeBy: config.bedtimeLatest) { return nap }
        }
        // The nap could have started by now. Allow a slightly later bedtime before giving up.
        if isAwakeNow, soonest > lastWake + rule.minAwakeMinutes {
            return fit(config.microNapMinutes, bedtimeBy: config.bedtimeStretch)
                ?? fit(config.shortestNapMinutes, bedtimeBy: config.bedtimeStretch)
        }
        return nil
    }

    // MARK: Bedtime

    private func awakeBeforeBed(afterNapOf length: Int) -> Int {
        length <= config.microNapMinutes
            ? config.awakeBeforeBedAfterMicroNapMinutes
            : config.awakeBeforeBedMinutes
    }

    private func plannedBedtime() -> Int {
        let bedtime: Int
        if skipped {
            let early = min(max(lastWake + config.awakeBeforeBedAfterSkippedNapMinutes, config.skippedNapBedtimeEarliest),
                            config.skippedNapBedtimeLatest)
            // After a nap that itself ended late, an early bedtime would come too soon.
            let rested = naps.last.map { $0.end + awakeBeforeBed(afterNapOf: $0.length) } ?? 0
            bedtime = max(early, min(rested, config.bedtimeLatest))
        } else {
            let earliest = max(config.skippedNapBedtimeEarliest,
                               min(config.bedtimeEarliest, lastWake + config.longestAwakeMinutes))
            let isOverdue = naps.last.map { $0.state == .due || ($0.state == .planned && $0.start == soonest) } ?? false
            let latest = isLateStart || isOverdue ? config.bedtimeStretch : config.bedtimeLatest
            bedtime = min(max(lastWake + awakeBeforeBed(afterNapOf: naps.last?.length ?? 0), earliest), latest)
        }
        // The clock never puts a baby down who has only just woken.
        let atLeast = max(lastWake + config.awakeBeforeBedAtLeastMinutes, log.notBefore.map(clock.minute) ?? 0)
        return Self.round5(max(bedtime, atLeast))
    }

    // MARK: Feeds

    private func planFeeds(bedtime: Int) -> [Feed] {
        var planned: [Feed] = []
        let bedtimeFeed = Self.round5(bedtime - (skipped ? config.skippedNapBedtimeFeedLeadMinutes
                                                         : config.bedtimeFeedLeadMinutes))
        // The latest feed, logged or planned, and how long it holds off the next.
        var last = log.feeds.last.map { (time: clock.minute(of: $0.time), gap: gap(after: $0)) }

        // A feed follows each wake: the morning, then every nap but the optional one.
        let lastNumbered = config.naps.last?.isOptional == true ? config.naps.count - 1 : config.naps.count
        var wakes = [(time: wake, isPast: true, napStart: wake)]
        wakes += naps.prefix(lastNumbered).map { (time: $0.end, isPast: $0.state == .done, napStart: $0.start) }
        // When several wakes went by without a feed, only the latest one is still due.
        let pastWakes = wakes.filter(\.isPast).count
        for moment in wakes.dropFirst(max(pastWakes - 1, 0)) {
            if let last, last.time >= moment.time { continue }
            // Feed before a nap that has not begun when waiting until after it is too long.
            if let previous = last, !moment.isPast, moment.napStart >= now,
               moment.time - previous.time > config.longestFeedGapMinutes {
                let time = min(max(Self.round5(previous.time + previous.gap), now), moment.napStart)
                if time > previous.time, time < bedtimeFeed {
                    planned.append(Feed(time: time, role: .wake))
                    last = (time, config.feedGapMinutes)
                }
            }
            var time = moment.time
            if let last { time = max(time, last.time + last.gap) }
            time = afterNap(time)
            // Rounding must not push a feed that is due now into the future.
            time = time <= now ? min(Self.round5(time), now) : Self.round5(time)
            if time >= bedtimeFeed { continue }
            // Leave it to the bedtime feed unless that makes the wait too long.
            if let last, time > bedtimeFeed - config.topOffGapMinutes,
               bedtimeFeed - last.time <= config.longestFeedGapMinutes { continue }
            planned.append(Feed(time: time, role: .wake))
            last = (max(time, now), config.feedGapMinutes)
        }

        // A feed logged close to the bedtime feed's time was the bedtime feed.
        if let logged = log.feeds.last, clock.minute(of: logged.time) >= bedtimeFeed - 45 { return planned }

        // Naps that all finished early leave room for another full feed before bed.
        while let previous = last, bedtimeFeed - previous.time > 2 * config.feedGapMinutes {
            let time = max(Self.round5(afterNap(previous.time + config.feedGapMinutes)), now)
            // Too close to bed for both: the bedtime feed covers it.
            guard time < bedtimeFeed else { break }
            planned.append(Feed(time: time, role: .wake))
            last = (time, config.feedGapMinutes)
        }
        if let previous = last, bedtimeFeed - previous.time > config.longestFeedGapMinutes {
            // Offer it as the last nap ends, if that splits the wait reasonably.
            let lateNap = naps.dropFirst(lastNumbered).last {
                $0.end > previous.time && $0.end < bedtimeFeed
                    && $0.end - previous.time <= config.longestFeedGapMinutes
            }
            let time = lateNap?.end ?? Self.round5(afterNap((previous.time + bedtimeFeed) / 2))
            if time > now {
                planned.append(Feed(time: time, role: .optional))
                last = (time, config.smallFeedGapMinutes)
            }
        }
        let isFlexible = last.map { bedtimeFeed - $0.time < config.topOffGapMinutes } ?? false
        planned.append(Feed(time: bedtimeFeed, role: .bedtime, isFlexible: isFlexible))
        return planned
    }

    /// `time`, or the end of the nap it falls in.
    private func afterNap(_ time: Int) -> Int {
        naps.first { $0.start <= time && time < $0.end }?.end ?? time
    }

    private func gap(after feed: LoggedFeed) -> Int {
        guard let amount = feed.amountML, let usual = goal?.usualBottleML, amount < usual / 2 else {
            return config.feedGapMinutes
        }
        return config.smallFeedGapMinutes
    }

    // MARK: Dream feed

    private func dreamFeed(bedtime: Int, expected: Double?) -> ScheduleProjection.DreamFeed? {
        guard config.dreamFeedEnabled else { return nil }
        let time = Self.round5(max(config.dreamFeedEarliest, bedtime + config.dreamFeedAfterBedtimeMinutes))
        // Already given, or too late to be worth offering.
        let given = isNight && log.feeds.contains { clock.minute(of: $0.time) >= time - 90 }
        guard !given, now < time + 120 else { return nil }

        var suggested: Double?
        if let goal, let target = goal.targetML, let expected {
            let middle = (target.lowerBound + target.upperBound) / 2
            let needed = ((middle - expected) / goal.stepML).rounded(.up) * goal.stepML
            let smallest = max(goal.usualBottleML - goal.dreamFeedSwingML, 0)
            suggested = min(max(needed, smallest), goal.usualBottleML + goal.dreamFeedSwingML)
        }
        return .init(time: clock.date(atMinute: time), state: now >= time ? .due : .planned, suggestedML: suggested)
    }

    /// What the baby will have had before the dream feed if the plan holds. nil when it
    /// cannot be known.
    private func expectedIntake(_ upcoming: [Feed]) -> Double? {
        let today = log.feeds.filter { clock.minute(of: $0.time) < 1440 }
        guard let goal, today.allSatisfy({ $0.amountML != nil }) else { return nil }
        let logged = today.reduce(0) { $0 + ($1.amountML ?? 0) }
        return upcoming.reduce(logged) { $0 + goal.usualBottleML * ($1.role == .optional ? 0.4 : 1) }
    }

    // MARK: Result

    private func projection(bedtime: Int, upcoming: [Feed]) -> ScheduleProjection {
        var adjustments: [ScheduleProjection.Adjustment] = []
        if isLateStart { adjustments.append(.lateStart) }
        for (index, nap) in naps.enumerated().prefix(max(config.naps.count - 1, 0))
        where nap.state == .done && nap.length <= config.shortNapMinutes {
            // An assumed nap was short only if a feed ended it; otherwise it was planned that way.
            if nap.isAssumed, !log.feeds.contains(where: { clock.minute(of: $0.time) == nap.end }) { continue }
            adjustments.append(.shortNap(number: index + 1, minutes: nap.length))
        }
        if skipped { adjustments.append(.lastNapSkipped(byCaregiver: log.skipsLastNap)) }

        let expected = expectedIntake(upcoming)
        let logged = log.feeds.map {
            ScheduleProjection.Feed(time: $0.time, role: .logged, state: .done, amountML: $0.amountML)
        }
        let active = naps.last { $0.state == .active }
        return ScheduleProjection(
            naps: naps.enumerated().map { index, nap in
                .init(number: index + 1, start: clock.date(atMinute: nap.start), end: clock.date(atMinute: nap.end),
                      state: nap.state, minutes: nap.length, isAssumed: nap.isAssumed)
            },
            feeds: logged + upcoming.map {
                .init(time: clock.date(atMinute: $0.time), role: $0.role, state: $0.time <= now ? .due : .planned,
                      isFlexible: $0.isFlexible)
            },
            bedtime: clock.date(atMinute: bedtime),
            bedtimeState: isNight ? .done : now >= bedtime ? .due : .planned,
            routineStart: clock.date(atMinute: bedtime - config.bedtimeRoutineMinutes),
            dreamFeed: dreamFeed(bedtime: bedtime, expected: expected),
            adjustments: adjustments,
            wakeBy: active.map { clock.date(atMinute: wakeByMinute($0)) },
            daySleepMinutes: daySleep,
            expectedBeforeDreamFeedML: expected
        )
    }

    /// The planned end of a running nap, even once the nap has gone past it.
    private func wakeByMinute(_ nap: Nap) -> Int {
        if nap.isAssumed { return nap.end }
        var earlier = self
        earlier.naps = naps.filter { $0.state == .done }
        return earlier.plannedWake(napStart: nap.start)
    }
}
