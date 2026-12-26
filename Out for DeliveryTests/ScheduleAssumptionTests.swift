//
//  ScheduleAssumptionTests.swift
//  Out for DeliveryTests
//
//  Covers days when only feeds are logged: naps are taken to have gone to plan, feeds
//  and logged sleeps correct them, and the past never shifts as the day goes on.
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

private func clock(_ date: Date) -> String {
    let parts = utc.dateComponents([.hour, .minute], from: date)
    return String(format: "%d:%02d", parts.hour!, parts.minute!)
}

/// The day as the app sees it: what was logged, with the rest assumed.
private func day(
    feeds: [Date], sleeps: [(Date, Date?)] = [], awake: [AwakeSpan] = [], skipsLastNap: Bool = false, now: Date
) -> ScheduleDayLog {
    ScheduleDayLog(sleeps: sleeps.map { SleepSpan(start: $0.0, end: $0.1) },
                   feeds: feeds.map { LoggedFeed(time: $0, amountML: 150) },
                   now: now, skipsLastNap: skipsLastNap, calendar: utc)
        .assumingPlan(now: now, awake: awake, calendar: utc)
}

private func plan(_ log: ScheduleDayLog, now: Date) throws -> ScheduleProjection {
    try #require(ScheduleEngine.project(log, now: now, calendar: utc))
}

/// "~9:00-10:15" is assumed; without the mark it was logged.
private func naps(_ log: ScheduleDayLog) -> [String] {
    log.naps.map { "\($0.isAssumed ? "~" : "")\(clock($0.start))-\($0.end.map(clock) ?? "")" }
}

@Suite("Schedule assumptions")
struct ScheduleAssumptionTests {

    @Test("With only feeds logged, each nap counts once its time comes")
    func followsThePlan() throws {
        let feeds = [at(7), at(10, 20), at(14, 5)]
        #expect(naps(day(feeds: [at(7)], now: at(8, 50))).isEmpty)

        let napping = day(feeds: [at(7)], now: at(9, 20))
        #expect(naps(napping) == ["~9:00-10:15"])
        let running = try plan(napping, now: at(9, 20))
        #expect(running.naps.first?.state == .active)
        #expect(running.wakeBy.map(clock) == "10:15")

        let later = day(feeds: feeds, now: at(15))
        #expect(naps(later) == ["~9:00-10:15", "~12:45-14:00"])
        #expect(try plan(later, now: at(15)).naps.last.map { clock($0.start) } == "16:30")
    }

    @Test("Bedtime is assumed too, and leaves only the dream feed")
    func assumedNight() throws {
        let feeds = [at(7), at(10, 20), at(14, 5), at(18, 30)]
        let evening = day(feeds: feeds, now: at(20))
        #expect(evening.nightStart.map(clock) == "19:30")
        #expect(evening.nightIsAssumed)
        let rest = try plan(evening, now: at(20))
        #expect(rest.bedtimeState == .done)
        #expect(rest.dreamFeed.map { clock($0.time) } == "22:00")
        #expect(rest.feeds.allSatisfy { $0.state == .done })

        // Once the dream feed is logged there is nothing left.
        let fed = day(feeds: feeds + [at(21, 50)], now: at(22))
        #expect(ScheduleEngine.project(fed, now: at(22), calendar: utc)?.dreamFeed == nil)
        // A feed that runs past bedtime moves it.
        #expect(day(feeds: feeds + [at(19, 40)], now: at(20)).nightStart.map(clock) == "19:55")
    }

    @Test("A feed well into a nap ended it, and one near its start means it had not begun")
    func feedsAreEvidence() throws {
        let ended = day(feeds: [at(7), at(9, 45)], now: at(9, 50))
        #expect(naps(ended) == ["~9:00-9:45"])
        #expect(try plan(ended, now: at(9, 50)).adjustments == [.shortNap(number: 1, minutes: 45)])

        let late = day(feeds: [at(7), at(9, 10)], now: at(9, 12))
        #expect(naps(late).isEmpty)
        #expect(try plan(late, now: at(9, 12)).naps.first.map { clock($0.start) } == "9:25")
        #expect(naps(day(feeds: [at(7), at(9, 10)], now: at(9, 30))) == ["~9:25-10:40"])
    }

    @Test("A logged sleep replaces the nap it falls on and leaves the others assumed")
    func loggedSleepWins() {
        let feeds = [at(7), at(10, 20)]
        #expect(naps(day(feeds: feeds, sleeps: [(at(9, 30), at(10, 15))], now: at(12))) == ["9:30-10:15"])
        #expect(naps(day(feeds: feeds, sleeps: [(at(13, 10), nil)], now: at(13, 30))) == ["~9:00-10:15", "13:10-"])
        // Too soon after the assumed nap for both to have happened.
        #expect(naps(day(feeds: feeds, sleeps: [(at(11, 15), nil)], now: at(11, 30))) == ["11:15-"])
        // Bedtime taps still count.
        let night = day(feeds: feeds, sleeps: [(at(18, 50), nil)], now: at(19))
        #expect(night.nightStart == at(18, 50))
        #expect(!night.nightIsAssumed)
    }

    @Test("Saying the baby is still awake moves the nap, and only that nap")
    func stillAwake() throws {
        let awake = [AwakeSpan(start: at(12, 45), end: at(13, 10))]
        let waiting = day(feeds: [at(7), at(10, 20)], awake: awake, now: at(12, 55))
        #expect(naps(waiting) == ["~9:00-10:15"])
        #expect(try plan(waiting, now: at(12, 55)).naps[1].start == at(13, 10))
        #expect(naps(day(feeds: [at(7), at(10, 20)], awake: awake, now: at(13, 20))).last == "~13:10-14:25")
    }

    @Test("After a 5:20 feed the baby is taken to have slept on until the usual time")
    func earlyFeed() {
        let log = day(feeds: [at(5, 20), at(8, 20)], now: at(8, 30))
        #expect(log.wake == at(7))
        #expect(log.wakeSource == .usualTime)
        #expect(day(feeds: [at(5, 20)], now: at(6, 30)).wake == nil)
        #expect(day(feeds: [at(5, 20), at(6, 40)], now: at(8)).wake == at(6, 40))
    }

    @Test("Before the first feed there is no day to assume anything about")
    func noFeedYet() {
        #expect(day(feeds: [], now: at(8)).wake == nil)
        #expect(day(feeds: [at(2)], now: at(8)).naps.isEmpty)
    }

    /// Many wake times and three feeding patterns, looked at all day long. A nap that
    /// has already been assumed must not move just because time passed.
    @Test("The past does not shift as the day goes on", arguments: 0..<3)
    func stable(pattern: Int) throws {
        var problems: [String] = []
        for wake in stride(from: 360, through: 570, by: 15) {
            let feeds = pattern == 0 ? [wake] : pattern == 1 ? [wake, wake + 190, wake + 420, wake + 600]
                : [wake, wake + 125, wake + 290, wake + 480, wake + 640]
            var before = ScheduleDayLog(day: midnight)
            for now in stride(from: wake, through: 1435, by: 5) {
                let known = feeds.filter { $0 <= now }.map { at(0, $0) }
                let log = day(feeds: known, now: at(0, now))
                let label = "wake \(wake) pattern \(pattern) now \(now)"
                // A nap still running, or a feed logged this minute, may change the latest one.
                let settled = before.naps.filter { $0.end! < at(0, now - 5) }
                if Array(log.naps.prefix(settled.count)) != settled { problems.append("naps moved: \(label)") }
                if zip(log.naps, log.naps.dropFirst()).contains(where: { $0.end! > $1.start }) { problems.append("overlap: \(label)") }
                if let night = log.nightStart, let last = log.naps.last, night < last.end! + 7000 { problems.append("bed too soon: \(label)") }
                // A feed logged just after bedtime does move it.
                if before.nightStart != nil, log.nightStart == nil, known.last != at(0, now) { problems.append("night undone: \(label)") }
                let plan = try plan(log, now: at(0, now))
                if plan.naps.contains(where: { $0.state == .planned && $0.start < at(0, now) }) { problems.append("planned in the past: \(label)") }
                if now > 1200, log.nightStart == nil { problems.append("no night by 8 PM: \(label)") }
                before = log
            }
        }
        #expect(problems.isEmpty, "\(problems.count) problems, first: \(problems.prefix(5))")
    }
}
