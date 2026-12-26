//
//  ScheduleDayLogTests.swift
//  Out for DeliveryTests
//
//  Covers how raw sleeps become a day: which were the night, which were naps, and when
//  the day began. A mistake here puts every later time in the plan wrong.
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

/// A time on 2026-01-15. Negative hours fall on the evening before.
private func at(_ hour: Int, _ minute: Int = 0) -> Date {
    midnight.addingTimeInterval(TimeInterval(hour * 3600 + minute * 60))
}

private func day(_ sleeps: [(Date, Date?)], feeds: [Date] = [], now: Date) -> ScheduleDayLog {
    ScheduleDayLog(sleeps: sleeps.map { SleepSpan(start: $0.0, end: $0.1) },
                   feeds: feeds.map { LoggedFeed(time: $0, amountML: 150) },
                   now: now, calendar: utc)
}

@Suite("Schedule day log")
struct ScheduleDayLogTests {

    @Test("The end of the night starts the day, and later sleeps are naps")
    func ordinaryMorning() {
        let log = day([(at(-5), at(7)), (at(9), at(10, 15)), (at(12, 45), nil)], now: at(13))
        #expect(log.wake == at(7))
        #expect(log.wakeSource == .sleepLog)
        #expect(log.naps.map(\.start) == [at(9), at(12, 45)])
        #expect(log.naps.last?.end == nil)
        #expect(log.nightStart == nil)
    }

    @Test("Going back down after a 5:20 feed is still the night, not Nap 1")
    func backDownAfterAnEarlyFeed() {
        let log = day([(at(-5), at(5, 20)), (at(5, 40), at(7))], feeds: [at(5, 20)], now: at(7, 5))
        #expect(log.wake == at(7))
        #expect(log.naps.isEmpty)
    }

    @Test("A wake between 5 and 6 starts the day only once the baby has stayed up")
    func earlyWake() {
        let sleeps: [(Date, Date?)] = [(at(-5), at(5, 30))]
        #expect(day(sleeps, now: at(5, 45)).wake == nil)
        #expect(day(sleeps, now: at(6, 5)).wake == at(5, 30))
    }

    @Test("No day while the baby is still asleep in the morning")
    func stillAsleep() {
        let log = day([(at(-5), nil)], feeds: [at(5, 10)], now: at(6, 40))
        #expect(log.wake == nil)
        #expect(log.naps.isEmpty)
    }

    @Test("With no night logged, the first morning feed stands in for the wake")
    func wakeFromFeed() {
        let log = day([(at(9), at(10))], feeds: [at(2), at(7, 10)], now: at(10, 30))
        #expect(log.wake == at(7, 10))
        #expect(log.wakeSource == .firstFeed)
    }

    @Test("With only a nap logged, the wake is counted back from it")
    func wakeFromNap() {
        let log = day([(at(9, 30), nil)], now: at(10))
        #expect(log.wake == at(7, 30))
        #expect(log.wakeSource == .firstNap)
    }

    @Test("A wake time entered by a caregiver wins, but only for its own day")
    func enteredWake() {
        let sleeps = [SleepSpan(start: at(9), end: at(10))]
        func log(wake: Date) -> ScheduleDayLog {
            ScheduleDayLog(sleeps: sleeps, feeds: [LoggedFeed(time: at(7, 30), amountML: 150)], now: at(12),
                           enteredWake: wake, calendar: utc)
        }
        #expect(log(wake: at(6, 45)).wake == at(6, 45))
        #expect(log(wake: at(6, 45)).wakeSource == .caregiver)
        #expect(log(wake: at(-17)).wake == at(7, 30))
    }

    @Test("An evening sleep is the night, and waking during it is not a new nap")
    func evening() {
        let log = day([(at(-5), at(7)), (at(19, 30), at(20)), (at(20, 10), nil)], now: at(21))
        #expect(log.nightStart == at(19, 30))
        #expect(log.naps.isEmpty)
    }

    @Test("A short sleep just before the earliest bedtime was a late nap")
    func lateNap() {
        let night: (Date, Date?) = (at(-5), at(7))
        #expect(day([night, (at(17, 50), nil)], now: at(18)).nightStart == at(17, 50))
        let ended = day([night, (at(17, 50), at(18, 10))], now: at(18, 15))
        #expect(ended.nightStart == nil)
        #expect(ended.naps.count == 1)
    }

    @Test("Stirring for ten minutes does not split a nap in two")
    func mergesInterruptedNap() {
        let log = day([(at(-5), at(7)), (at(9), at(9, 30)), (at(9, 40), at(10, 15))], now: at(11))
        #expect(log.naps == [SleepSpan(start: at(9), end: at(10, 15))])
    }

    @Test("Before 5 AM it is still the night of the day before")
    func afterMidnight() {
        let log = day([(at(-17), at(-16)), (at(-5), nil)], now: at(2))
        #expect(log.day == at(-24))
        #expect(log.nightStart == at(-5))
    }

    @Test("A sleep left open since yesterday morning is ignored")
    func staleOpenSleep() {
        let log = day([(at(-15), nil)], feeds: [at(7)], now: at(8))
        #expect(log.wake == at(7))
        #expect(log.naps.isEmpty)
    }

    @Test("Feeds in the night's sleep leave the baby asleep; daytime feeds do not")
    func nightFeeds() {
        func keeps(_ start: Date, _ feed: Date) -> Bool {
            NightFeed.keepsSleeping(sleepStart: start, feedTime: feed, calendar: utc)
        }
        #expect(keeps(at(19, 30), at(22)))
        #expect(keeps(at(-5), at(5, 10)))
        #expect(!keeps(at(-5), at(6, 5)))
        #expect(!keeps(at(13), at(14)))
        // A late nap that ends with the bedtime feed.
        #expect(!keeps(at(17, 30), at(18, 30)))
        // Left open since the evening before last.
        #expect(!keeps(at(-29), at(5)))
    }
}
