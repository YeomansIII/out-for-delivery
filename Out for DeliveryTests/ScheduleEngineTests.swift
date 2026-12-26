//
//  ScheduleEngineTests.swift
//  Out for DeliveryTests
//
//  Covers `ScheduleEngine` against six real days, the cases where the plan has to give
//  way (late naps, skipped naps, very early naps), and a sweep of several thousand days
//  that checks the plan never contradicts itself.
//

import Testing
import Foundation
@testable import Out_for_Delivery

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}()

/// Midnight UTC, 2026-01-15.
private let midnight = Date(timeIntervalSince1970: 1_768_435_200)

private func at(_ hour: Int, _ minute: Int = 0) -> Date {
    midnight.addingTimeInterval(TimeInterval(hour * 3600 + minute * 60))
}

private func nap(_ start: Date, _ end: Date?) -> SleepSpan { SleepSpan(start: start, end: end) }

private func oz(_ amount: Double) -> Double { amount * 29.5735 }

private func feed(_ time: Date, _ ounces: Double?) -> LoggedFeed {
    LoggedFeed(time: time, amountML: ounces.map(oz))
}

private let goal = FeedingGoal(usualBottleML: oz(5), targetML: oz(24)...oz(30))

private func log(
    wake: Date, naps: [SleepSpan] = [], feeds: [LoggedFeed] = [], night: Date? = nil, skipsLastNap: Bool = false
) -> ScheduleDayLog {
    ScheduleDayLog(day: midnight, wake: wake, wakeSource: .sleepLog, naps: naps, feeds: feeds,
                   nightStart: night, skipsLastNap: skipsLastNap)
}

private func plan(
    _ log: ScheduleDayLog, now: Date, goal: FeedingGoal? = goal, config: ScheduleConfig = .sixMonthsThreeNaps
) throws -> ScheduleProjection {
    try #require(ScheduleEngine.project(log, now: now, goal: goal, config: config, calendar: utc))
}

/// "9:00-10:15", in UTC, so a failure reads as clock times.
private func times(_ nap: ScheduleProjection.Nap) -> String { "\(clock(nap.start))-\(clock(nap.end))" }

private func clock(_ date: Date) -> String {
    let parts = utc.dateComponents([.hour, .minute], from: date)
    return String(format: "%d:%02d", parts.hour!, parts.minute!)
}

private func upcoming(_ plan: ScheduleProjection) -> [String] {
    plan.feeds.filter { $0.state != .done }.map { "\($0.role) \(clock($0.time))" }
}

private func dreamOunces(_ plan: ScheduleProjection) -> Double? {
    plan.dreamFeed?.suggestedML.map { ($0 / 29.5735 * 100).rounded() / 100 }
}

@Suite("Schedule engine: real days")
struct ScheduleEngineRealDayTests {

    @Test("A 7:00 wake gives the standard three-nap day")
    func standardDay() throws {
        let plan = try plan(log(wake: at(7), feeds: [feed(at(7), 5)]), now: at(7))
        #expect(plan.naps.map(times) == ["9:00-10:15", "12:45-14:00", "16:30-17:00"])
        #expect(plan.daySleepMinutes == 180)
        #expect(upcoming(plan) == ["wake 10:15", "wake 14:00", "optional 17:00", "bedtime 18:30"])
        #expect(clock(plan.bedtime) == "19:30")
        #expect(clock(plan.routineStart) == "19:00")
        #expect(clock(try #require(plan.dreamFeed).time) == "22:00")
        #expect(plan.adjustments.isEmpty)
    }

    @Test("A 45-minute first nap counts as short, so the later naps grow within the cap")
    func shortFirstNap() throws {
        let plan = try plan(
            log(wake: at(6), naps: [nap(at(8, 15), at(9))], feeds: [feed(at(6, 6), 5.7)]), now: at(9))
        #expect(plan.naps.map(times) == ["8:15-9:00", "11:30-13:00", "15:30-16:15"])
        #expect(plan.daySleepMinutes == 180)
        #expect(clock(plan.bedtime) == "18:45")
        #expect(clock(try #require(plan.dreamFeed).time) == "21:30")
        #expect(plan.adjustments == [.shortNap(number: 1, minutes: 45)])
    }

    @Test("An 8:00 wake keeps a micro third nap and holds bedtime at 7:30")
    func lateStart() throws {
        let plan = try plan(log(wake: at(8), feeds: [feed(at(8), 4.7)]), now: at(8))
        #expect(plan.naps.map(times) == ["10:00-11:00", "13:30-14:45", "16:55-17:15"])
        #expect(clock(plan.bedtime) == "19:30")
        #expect(plan.adjustments == [.lateStart])
    }

    @Test("Skipping the third nap brings bedtime forward and suggests a bigger dream feed")
    func failedThirdNap() throws {
        let plan = try plan(
            log(wake: at(7), naps: [nap(at(9), at(10, 15)), nap(at(12, 30), at(13, 30))],
                feeds: [feed(at(7), 5), feed(at(10, 15), 4.5), feed(at(13, 30), 1.2), feed(at(15, 10), 2.7)],
                skipsLastNap: true),
            now: at(17, 15))
        #expect(plan.naps.count == 2)
        #expect(plan.adjustments == [.lastNapSkipped(byCaregiver: true)])
        #expect(upcoming(plan) == ["bedtime 17:30"])
        #expect(clock(plan.bedtime) == "18:15")
        #expect(dreamOunces(plan) == 6)
    }

    @Test("A late second nap decides whether the third nap happens")
    func lateSecondNap() throws {
        let feeds = [feed(at(7), 5), feed(at(11, 15), 4.5)]
        let first = nap(at(10), at(11, 15))
        let running = log(wake: at(7), naps: [first, nap(at(13, 50), nil)], feeds: feeds)

        let asleep = try plan(running, now: at(14, 6))
        #expect(asleep.naps.last?.state == .active)
        #expect(asleep.wakeBy.map(clock) == "15:05")

        let choice = try #require(ScheduleEngine.napChoice(running, now: at(14, 6), calendar: utc))
        #expect(clock(choice.keepsLastNapUntil) == "14:55")
        #expect(clock(choice.bedtimeWithLastNap) == "19:30")
        #expect(clock(choice.bedtimeWithoutLastNap) == "18:15")

        let late = try plan(
            log(wake: at(7), naps: [first, nap(at(13, 50), at(15, 15))], feeds: feeds), now: at(15, 15))
        #expect(late.adjustments == [.lastNapSkipped(byCaregiver: false)])
        #expect(clock(late.bedtime) == "18:15")
        // Last fed at 11:15, so the bedtime feed alone would be far too long a wait.
        #expect(upcoming(late) == ["wake 15:15", "bedtime 17:30"])

        let early = try plan(
            log(wake: at(7), naps: [first, nap(at(13, 50), at(14, 30))], feeds: feeds), now: at(14, 30))
        #expect(early.naps.last.map(times) == "16:30-17:00")
        #expect(clock(early.bedtime) == "19:30")
    }

    @Test("In the evening only the dream feed is left, sized to the day's target")
    func dreamFeedAfterALightDay() throws {
        let feeds = [feed(at(6, 6), 5.7), feed(at(9, 39), 3.7), feed(at(13, 8), 4.7),
                     feed(at(16, 37), 3.5), feed(at(18, 15), 2.5)]
        let naps = [nap(at(8, 15), at(9)), nap(at(11, 30), at(13)), nap(at(15, 30), at(16, 15))]
        let plan = try plan(log(wake: at(6), naps: naps, feeds: feeds, night: at(18, 45)), now: at(20, 51))
        #expect(upcoming(plan).isEmpty)
        #expect(plan.bedtimeState == .done)
        #expect(clock(try #require(plan.dreamFeed).time) == "21:30")
        #expect(dreamOunces(plan) == 6)

        let fed = log(wake: at(6), naps: naps, feeds: feeds + [feed(at(21, 40), 6)], night: at(18, 45))
        #expect(ScheduleEngine.project(fed, now: at(22), goal: goal, calendar: utc)?.dreamFeed == nil)
    }
}

@Suite("Schedule engine: rules")
struct ScheduleEngineRuleTests {

    @Test("An overdue nap moves to now, and everything after it follows")
    func overdueNap() throws {
        let plan = try plan(log(wake: at(7), feeds: [feed(at(7), 5)]), now: at(9, 40))
        #expect(plan.naps.first?.state == .due)
        #expect(plan.naps.map(times).prefix(2) == ["9:40-10:55", "13:25-14:40"])
    }

    @Test("With no nap by 1 PM, the feed comes first and the next nap shrinks to hold bedtime")
    func veryOverdueNap() throws {
        let plan = try plan(log(wake: at(7), feeds: [feed(at(7), 5)]), now: at(13))
        #expect(plan.naps.map(times) == ["13:00-14:15", "16:15-17:00"])
        #expect(clock(plan.bedtime) == "19:30")
        #expect(upcoming(plan).first == "wake 13:00")
        #expect(plan.feeds[1].state == .due)
    }

    @Test("An overdue last nap gets a short grace period, then is skipped")
    func lastNapGrace() throws {
        let day = log(wake: at(7), naps: [nap(at(9), at(10, 15)), nap(at(12, 45), at(14))],
                      feeds: [feed(at(7), 5), feed(at(14), 5)])
        let inGrace = try plan(day, now: at(17, 5))
        #expect(inGrace.naps.last.map(times) == "17:05-17:25")
        #expect(clock(inGrace.bedtime) == "19:40")
        let over = try plan(day, now: at(17, 20))
        #expect(over.adjustments == [.lastNapSkipped(byCaregiver: false)])
        #expect(clock(over.bedtime) == "18:15")
    }

    @Test("A nap running past its planned end keeps the original wake-by time")
    func overrunningNap() throws {
        let plan = try plan(log(wake: at(7), naps: [nap(at(9), nil)], feeds: [feed(at(7), 5)]), now: at(10, 40))
        #expect(plan.wakeBy.map(clock) == "10:15")
        #expect(plan.naps.first.map(times) == "9:00-10:40")
        #expect(plan.naps[1].start == at(13, 10))
    }

    @Test("Using up the sleep cap early still leaves room for a micro-nap")
    func capGivesWay() throws {
        let plan = try plan(
            log(wake: at(5, 30), naps: [nap(at(8), at(9, 30)), nap(at(10, 30), at(12, 30))],
                feeds: [feed(at(5, 30), 5), feed(at(9, 30), 5)]),
            now: at(12, 30))
        #expect(plan.naps.last?.minutes == 20)
        #expect(plan.naps.count >= 3)
    }

    @Test("A very small feed does not hold off the next one for three hours")
    func smallFeed() throws {
        let naps = [nap(at(9), at(10, 15))]
        func nextFeed(_ ounces: Double) throws -> String? {
            upcoming(try plan(log(wake: at(7), naps: naps, feeds: [feed(at(7), 5), feed(at(11, 30), ounces)]),
                              now: at(11, 30))).first
        }
        #expect(try nextFeed(5) == "wake 14:30")
        #expect(try nextFeed(1) == "wake 14:00")
    }

    @Test("A morning after a 5:20 feed waits before the next one")
    func snoozeFeed() throws {
        let plan = try plan(log(wake: at(7), feeds: [feed(at(5, 20), 5)]), now: at(7))
        #expect(upcoming(plan).first == "wake 8:20")
    }

    @Test("No dream feed amount without a target, or when a feed has no amount")
    func unknownIntake() throws {
        let measured = log(wake: at(7), feeds: [feed(at(7), 5)])
        let nursed = log(wake: at(7), feeds: [feed(at(7), nil)])
        #expect(try plan(measured, now: at(7)).dreamFeed?.suggestedML != nil)
        #expect(try plan(measured, now: at(7), goal: nil).dreamFeed?.suggestedML == nil)
        #expect(try plan(nursed, now: at(7)).dreamFeed?.suggestedML == nil)
    }

    @Test("Moving to two naps only takes a different config")
    func twoNaps() throws {
        let plan = try plan(log(wake: at(7), feeds: [feed(at(7), 5)]), now: at(7), config: .twoNaps)
        #expect(plan.naps.map(times) == ["10:00-11:30", "14:30-16:00"])
        #expect(clock(plan.bedtime) == "19:30")
        #expect(plan.adjustments.isEmpty)
    }

    @Test("Clock times hold on the day daylight saving starts")
    func daylightSaving() throws {
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        func local(_ hour: Int) throws -> Date {
            try #require(newYork.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: hour)))
        }
        let log = ScheduleDayLog(day: try local(0), wake: try local(7), wakeSource: .sleepLog)
        let plan = try #require(ScheduleEngine.project(log, now: try local(7), calendar: newYork))
        let bedtime = newYork.dateComponents([.hour, .minute], from: plan.bedtime)
        #expect(bedtime.hour == 19 && bedtime.minute == 30)
        #expect(plan.naps.first?.start == (try local(9)))
    }

    /// Thousands of two-nap days seen at several times of the afternoon. Whatever was
    /// logged, the plan has to be one a caregiver could actually follow.
    @Test("No logged day produces a plan that contradicts itself")
    func sweep() throws {
        let config = ScheduleConfig()
        var problems: [String] = []
        for wake in stride(from: 330, through: 570, by: 30) {
            for firstLength in stride(from: 20, through: 120, by: 20) {
                for secondLength in stride(from: 20, through: 130, by: 22) {
                    for awake in stride(from: 90, through: 210, by: 40) {
                        let start1 = max(wake + awake, 480), end1 = start1 + firstLength
                        let start2 = end1 + awake, end2 = start2 + secondLength
                        let day = log(wake: at(0, wake), naps: [nap(at(0, start1), at(0, end1)), nap(at(0, start2), at(0, end2))],
                                      feeds: [feed(at(0, wake), 5), feed(at(0, end1), 5)])
                        for now in stride(from: end2, through: end2 + 240, by: 60) {
                            let plan = try plan(day, now: at(0, now))
                            let label = "wake \(wake) naps \(start1)-\(end1) \(start2)-\(end2) now \(now)"
                            let lastWake = try #require(plan.naps.last).end
                            let awakeBeforeBed = plan.bedtime.timeIntervalSince(lastWake) / 60
                            let planned = plan.naps.filter { $0.state != .done }

                            if planned.contains(where: { $0.start < at(0, now) }) { problems.append("nap in the past: \(label)") }
                            if awakeBeforeBed < 118 { problems.append("too little time awake: \(label)") }
                            if now == end2, awakeBeforeBed > 240 { problems.append("too long awake: \(label)") }
                            if !planned.isEmpty, plan.bedtime > at(0, config.bedtimeStretch) { problems.append("bedtime too late: \(label)") }
                            if zip(plan.naps, plan.naps.dropFirst()).contains(where: { $0.end > $1.start }) {
                                problems.append("naps overlap: \(label)")
                            }
                            if zip(plan.feeds, plan.feeds.dropFirst()).contains(where: { $0.time > $1.time }) {
                                problems.append("feeds out of order: \(label)")
                            }
                            for (earlier, later) in zip(plan.feeds, plan.feeds.dropFirst()) where later.state == .planned {
                                let from = earlier.state == .due ? at(0, now) : earlier.time
                                if later.time.timeIntervalSince(from) > 285 * 60 { problems.append("long feed gap: \(label)") }
                            }
                        }
                    }
                }
            }
        }
        #expect(problems.isEmpty, "\(problems.count) problems, first: \(problems.prefix(5))")
    }
}
