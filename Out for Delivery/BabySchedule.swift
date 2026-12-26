//
//  BabySchedule.swift
//  Out for Delivery
//
//  One baby's schedule at one moment, ready to show: maps the logged records into the
//  engine and puts its answer into words. The Home card and the Schedule tab both read
//  from this, so they always agree.
//

import Foundation

struct BabySchedule {
    enum Phase {
        /// The baby has not woken for the day yet.
        case asleepForNight(since: Date)
        /// Nothing logged shows that the day has begun. The first feed after the day
        /// starts will.
        case awaitingFirstFeed
        case planned(ScheduleProjection)
    }

    /// Something still to come today.
    struct Event: Identifiable {
        let id: String
        let kind: NewbornEvent
        let title: String
        let detail: String?
        let time: Date
        let isDue: Bool
    }

    let babyName: String
    let now: Date
    let log: ScheduleDayLog
    let phase: Phase
    /// How late a running nap can go, when that decides the evening.
    let napChoice: NapChoice?
    let intakeTarget: DailyIntakeTarget?
    let daySleepCapMinutes: Int

    private let usualBottleML: Double?
    private let unit: VolumeUnit

    /// `sleeps` and `feeds` must be newest first, as the screens fetch them.
    init(baby: Baby, sleeps: some Sequence<Sleep>, feeds: some Sequence<Feed>, at date: Date) {
        let now = Self.debugNow ?? date
        let config = baby.scheduleSettings.config
        let since = now.addingTimeInterval(-2 * 86_400)
        let recentFeeds = feeds.prefix { $0.timestamp > since }
        let day = ScheduleClock(containing: now, dayBegins: config.nightEnds, calendar: .current).day
        let state = baby.scheduleDayState(for: day)

        let log = ScheduleDayLog(
            sleeps: sleeps.prefix { $0.startDate > since }.map { SleepSpan(start: $0.startDate, end: $0.endDate) },
            feeds: recentFeeds.map { LoggedFeed(time: $0.timestamp, amountML: $0.volume) },
            now: now,
            enteredWake: state.wake,
            skipsLastNap: state.skipsLastNap,
            config: config
        ).assumingPlan(now: now, awake: state.awake, config: config)

        let unit = AppState.shared.volumeUnit
        let amounts = recentFeeds.compactMap(\.volume).filter { $0 > 0 }.sorted()
        let usual = baby.defaultBottleVolumeML ?? (amounts.isEmpty ? nil : amounts[amounts.count / 2])
        let target = baby.dailyIntakeTarget
        let goal = usual.map {
            FeedingGoal(usualBottleML: $0,
                        targetML: target.map { $0.minML...$0.maxML },
                        stepML: unit == .ounces ? unit.toMilliliters(0.5) : 10,
                        dreamFeedSwingML: unit == .ounces ? unit.toMilliliters(1) : 30)
        }

        babyName = baby.name
        self.now = now
        self.log = log
        self.unit = unit
        usualBottleML = usual
        intakeTarget = target
        daySleepCapMinutes = config.daySleepCapMinutes
        napChoice = ScheduleEngine.napChoice(log, now: now, config: config)

        if let plan = ScheduleEngine.project(log, now: now, goal: goal, config: config) {
            phase = .planned(plan)
        } else if let open = sleeps.first(where: { $0.isInProgress }),
                  now.timeIntervalSince(open.startDate) < ScheduleDayLog.longestPlausibleSleep {
            phase = .asleepForNight(since: open.startDate)
        } else {
            phase = .awaitingFirstFeed
        }
    }

    /// Lets a UI test look at a fixed time of day: `-ScheduleNow 09:02`.
    private static var debugNow: Date? {
        #if DEBUG
        guard let raw = UserDefaults.standard.string(forKey: "ScheduleNow") else { return nil }
        let parts = raw.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: Date())
        #else
        return nil
        #endif
    }

    // MARK: - Reading the plan

    var plan: ScheduleProjection? {
        if case .planned(let plan) = phase { return plan }
        return nil
    }

    var activeNap: ScheduleProjection.Nap? { plan?.naps.last { $0.state == .active } }

    /// A nap taken to be going on now because its planned time has come.
    var assumedActiveNap: ScheduleProjection.Nap? { activeNap.flatMap { $0.isAssumed ? $0 : nil } }

    /// Whether today's optional last nap can still be skipped.
    var canSkipLastNap: Bool {
        guard let plan, let last = plan.naps.last, !plan.skipsLastNap, log.nightStart == nil else { return false }
        return (last.state == .planned || last.state == .due) && last.number == 3
    }

    var intakeTodayML: Double {
        DailyIntakeTarget.totalML(log.feeds.map { (timestamp: $0.time, volume: $0.amountML) }, on: now)
    }

    func volume(_ ml: Double) -> String { unit.formatted(fromMilliliters: ml) }

    /// Everything still to come, soonest first.
    var upcoming: [Event] {
        guard let plan else { return [] }
        var events: [Event] = plan.naps.filter { $0.state == .planned || $0.state == .due }.map { nap in
            Event(id: "nap\(nap.number)", kind: .sleep, title: "Nap \(nap.number)",
                  detail: "About \(TimeFormatting.elapsedShort(TimeInterval(nap.minutes * 60)))",
                  time: nap.start, isDue: nap.state == .due)
        }
        for (index, feed) in plan.feeds.enumerated() where feed.state != .done {
            events.append(Event(id: "feed\(index)", kind: .feed, title: Self.title(of: feed),
                                detail: detail(of: feed), time: feed.time, isDue: feed.state == .due))
        }
        if plan.bedtimeState != .done {
            events.append(Event(id: "bedtime", kind: .sleep, title: "Bedtime",
                                detail: "Routine from \(TimeFormatting.clock(plan.routineStart))",
                                time: plan.bedtime, isDue: plan.bedtimeState == .due))
        }
        if let dream = plan.dreamFeed {
            events.append(Event(id: "dream", kind: .feed, title: "Dream feed", detail: dreamFeedDetail(plan),
                                time: dream.time, isDue: dream.state == .due))
        }
        return events.sorted { $0.time < $1.time }
    }

    static func title(of feed: ScheduleProjection.Feed) -> String {
        switch feed.role {
        case .logged, .wake: "Feed"
        case .optional: "Small feed if hungry"
        case .bedtime: "Bedtime feed"
        }
    }

    private func detail(of feed: ScheduleProjection.Feed) -> String? {
        if feed.isFlexible { return "May be smaller, soon after the last one" }
        guard feed.role != .optional else { return "Optional" }
        return usualBottleML.map { "Usual bottle \(volume($0))" }
    }

    private func dreamFeedDetail(_ plan: ScheduleProjection) -> String? {
        guard let amount = plan.dreamFeed?.suggestedML, let before = plan.expectedBeforeDreamFeedML else { return nil }
        return "\(volume(amount)) would bring the day to \(volume(before + amount))"
    }

    // MARK: - Why the plan changed

    /// One sentence on what is different about today, or nil on an ordinary day.
    var reason: String? {
        guard let plan else { return nil }
        if log.nightStart != nil { return eveningIntakeNote }
        let bedtime = TimeFormatting.clock(plan.bedtime)

        for case .lastNapSkipped(let byCaregiver) in plan.adjustments {
            if byCaregiver { return "Nap 3 skipped. Bedtime is around \(bedtime)." }
            if let nap = activeNap, let wakeBy = plan.wakeBy {
                return "If Nap \(nap.number) runs to \(TimeFormatting.clock(wakeBy)), Nap 3 won’t fit and bedtime is around \(bedtime)."
            }
            return "There’s no room for Nap 3 today. Bedtime is around \(bedtime)."
        }
        let next = plan.naps.first { $0.state == .planned || $0.state == .due }
        if plan.adjustments.contains(.lateStart), next != nil {
            return "Late start, so naps are shorter to keep bedtime around \(bedtime)."
        }
        for case .shortNap(let number, let minutes) in plan.adjustments.reversed() {
            guard let next else { return nil }
            let length = TimeFormatting.elapsedShort(TimeInterval(minutes * 60))
            return next.minutes > 45
                ? "Nap \(number) was \(length), so Nap \(next.number) can run longer."
                : "Nap \(number) was \(length), so Nap \(next.number) is planned for \(TimeFormatting.clock(next.start))."
        }
        return nil
    }

    private var eveningIntakeNote: String? {
        guard let intakeTarget, case .below = intakeTarget.status(totalML: intakeTodayML) else { return nil }
        return "Bottles are at \(volume(intakeTodayML)) today. Your target is \(volume(intakeTarget.minML)) to \(volume(intakeTarget.maxML))."
    }
}
