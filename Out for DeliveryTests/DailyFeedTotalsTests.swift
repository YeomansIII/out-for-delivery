//
//  DailyFeedTotalsTests.swift
//  Out for DeliveryTests
//
//  Covers `DailyFeedTotals` — the per-day sums behind the Insights "Day by day"
//  chart and its summary sentences. The chart states exact daily amounts, so a feed
//  landing on the wrong day, or a blank day counted as zero, would show a false number.
//

import Testing
import Foundation
@testable import Out_for_Delivery

@Suite("Daily feed totals")
struct DailyFeedTotalsTests {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// 2026-12-04 at `hour`:00 UTC, shifted by `days`.
    private func date(days: Int = 0, hour: Int) -> Date {
        let base = calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: hour))!
        return calendar.date(byAdding: .day, value: days, to: base)!
    }

    @Test("One entry per day, oldest first, ending with today")
    func daysAreContiguousAndEndToday() {
        let totals = DailyFeedTotals.build([], days: 3, now: date(hour: 15), calendar: calendar)
        #expect(totals.map(\.day) == [
            calendar.startOfDay(for: date(days: -2, hour: 0)),
            calendar.startOfDay(for: date(days: -1, hour: 0)),
            calendar.startOfDay(for: date(hour: 0)),
        ])
        #expect(totals.map(\.isToday) == [false, false, true])
        #expect(totals.allSatisfy { !$0.hasFeeds })
    }

    @Test("Feeds sum into their own calendar day by kind")
    func sumsByDayAndKind() {
        let feeds = [
            FeedPoint(date: date(hour: 1), kind: .bottle, volume: 120),
            FeedPoint(date: date(hour: 9), kind: .bottle, volume: 90),
            FeedPoint(date: date(hour: 11), kind: .breast, minutes: 20),
            FeedPoint(date: date(days: -1, hour: 23), kind: .breast, minutes: 15),
            FeedPoint(date: date(days: -1, hour: 22), kind: .unspecified),
        ]
        let totals = DailyFeedTotals.build(feeds, days: 2, now: date(hour: 15), calendar: calendar)

        let yesterday = totals[0]
        #expect(yesterday.feedCount == 2)
        #expect(yesterday.amountML == 0)
        #expect(yesterday.nursingCount == 1)
        #expect(yesterday.nursingMinutes == 15)

        let today = totals[1]
        #expect(today.feedCount == 3)
        #expect(today.amountML == 210)
        #expect(today.bottleCount == 2)
        #expect(today.nursingCount == 1)
        #expect(today.nursingMinutes == 20)
    }

    @Test("Feeds older than the window are ignored")
    func ignoresOlderFeeds() {
        let feeds = [FeedPoint(date: date(days: -5, hour: 8), kind: .bottle, volume: 100)]
        let totals = DailyFeedTotals.build(feeds, days: 3, now: date(hour: 15), calendar: calendar)
        #expect(totals.allSatisfy { !$0.hasFeeds })
    }

    /// The average must skip today (still under way) and days with nothing logged,
    /// so a forgotten day does not drag the average down as if the baby took nothing.
    @Test("Average skips today and blank days")
    func averageSkipsTodayAndBlankDays() throws {
        let feeds = [
            FeedPoint(date: date(days: -4, hour: 8), kind: .bottle, volume: 600),
            FeedPoint(date: date(days: -3, hour: 8), kind: .bottle, volume: 500),
            // day -2 left blank
            FeedPoint(date: date(days: -1, hour: 8), kind: .bottle, volume: 700),
            FeedPoint(date: date(hour: 8), kind: .bottle, volume: 90),
        ]
        let totals = DailyFeedTotals.build(feeds, days: 5, now: date(hour: 15), calendar: calendar)
        let average = try #require(DailyFeedTotals.average(totals, of: \.amountML))
        #expect(average.days == 3)
        #expect(average.mean == 600)
    }

    @Test("Day count runs from the first feed's day through today")
    func dayCountIsInclusive() {
        #expect(DailyFeedTotals.dayCount(since: date(hour: 2), now: date(hour: 20), calendar: calendar) == 1)
        #expect(DailyFeedTotals.dayCount(since: date(days: -9, hour: 23), now: date(hour: 1), calendar: calendar) == 10)
    }

    /// 2026-12-04 is a Friday. With Sunday-first weeks, the 10 days ending then split
    /// into Nov 25–28 (Wed–Sat), Nov 29–Dec 4 (Sun–Fri, holding today).
    @Test("Days group into calendar weeks")
    func groupsIntoWeeks() {
        var sundayFirst = calendar
        sundayFirst.firstWeekday = 1
        let totals = DailyFeedTotals.build([], days: 10, now: date(hour: 12), calendar: sundayFirst)
        let weeks = DailyFeedTotals.weekly(totals, calendar: sundayFirst)
        #expect(weeks.map(\.days.count) == [4, 6])
        #expect(weeks[1].weekStart == sundayFirst.startOfDay(for: date(days: -5, hour: 0)))
        #expect(!weeks[0].includesToday)
        #expect(weeks[1].includesToday)
    }

    /// A week's bar is the average per *logged* day: blank days are left out, and
    /// today (unfinished) only counts when it's the week's sole logged day.
    @Test("Week averages skip blank days and unfinished today")
    func weekAverages() {
        var sundayFirst = calendar
        sundayFirst.firstWeekday = 1
        let feeds = [
            FeedPoint(date: date(days: -3, hour: 8), kind: .bottle, volume: 600), // Tue
            FeedPoint(date: date(days: -1, hour: 8), kind: .bottle, volume: 700), // Thu
            FeedPoint(date: date(hour: 8), kind: .bottle, volume: 90),            // today
        ]
        let totals = DailyFeedTotals.build(feeds, days: 6, now: date(hour: 12), calendar: sundayFirst)
        let week = DailyFeedTotals.weekly(totals, calendar: sundayFirst)[0]
        #expect(week.averagedDays.count == 2)
        #expect(week.averagePerDay(\.amountML) == 650)

        let onlyToday = DailyFeedTotals.build([feeds[2]], days: 6, now: date(hour: 12), calendar: sundayFirst)
        let newWeek = DailyFeedTotals.weekly(onlyToday, calendar: sundayFirst)[0]
        #expect(newWeek.averagePerDay(\.amountML) == 90)
    }

    @Test("No average with fewer than three logged days")
    func averageNeedsEnoughDays() {
        let feeds = [
            FeedPoint(date: date(days: -2, hour: 8), kind: .bottle, volume: 600),
            FeedPoint(date: date(days: -1, hour: 8), kind: .bottle, volume: 500),
        ]
        let totals = DailyFeedTotals.build(feeds, days: 4, now: date(hour: 15), calendar: calendar)
        #expect(DailyFeedTotals.average(totals, of: \.amountML) == nil)
    }
}
