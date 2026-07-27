//
//  RasterLayoutTests.swift
//  Out for DeliveryTests
//
//  Covers the raster's pure layout: turning events into per-row bands.
//
//  The interesting case is midnight. A raster row *is* a calendar day, so a sleep from
//  23:40 to 01:20 cannot be one band — drawn naively it would run from hour 23.67 back
//  to hour 1.33, which is either invisible or backwards. Splitting it correctly is the
//  difference between "the overnight stretch is legible" and "the chart is wrong at
//  exactly the hours you care most about".
//
//  A fixed UTC calendar keeps hour assertions independent of the machine's time zone.
//

import Testing
import Foundation
@testable import Out_for_Delivery

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

/// Fixed reference point: 2026-01-15 12:00 UTC.
private let now = Date(timeIntervalSince1970: 1_768_478_400)
private let today = utc.startOfDay(for: now)

/// A date `daysAgo` whole days back, at `hour` UTC.
private func at(daysAgo: Int, hour: Double) -> Date {
    utc.date(byAdding: .day, value: -daysAgo, to: today)!.addingTimeInterval(hour * 3_600)
}

private func event(
    _ id: String = "e",
    kind: NewbornEvent = .sleep,
    start: Date,
    span: RasterSpan
) -> RasterEvent {
    RasterEvent(id: id, kind: kind, start: start, span: span, detail: "")
}

private func segments(_ event: RasterEvent) -> [RasterSegment] {
    RasterLayout.segments(for: event, anchorDay: today, now: now, calendar: utc)
}

// MARK: -

@Suite("Raster day offsets")
struct RasterDayOffsetTests {

    @Test("Today is row 0 and earlier days count down")
    func offsetsCountBackFromToday() {
        #expect(RasterLayout.dayOffset(of: today, from: today, calendar: utc) == 0)
        #expect(RasterLayout.dayOffset(of: at(daysAgo: 1, hour: 3), from: today, calendar: utc) == -1)
        #expect(RasterLayout.dayOffset(of: at(daysAgo: 30, hour: 23), from: today, calendar: utc) == -30)
    }

    @Test("Offset depends on the calendar day, not the clock time within it")
    func offsetIgnoresTimeOfDay() {
        let early = RasterLayout.dayOffset(of: at(daysAgo: 2, hour: 0.1), from: today, calendar: utc)
        let late = RasterLayout.dayOffset(of: at(daysAgo: 2, hour: 23.9), from: today, calendar: utc)
        #expect(early == late)
    }
}

@Suite("Raster point events")
struct RasterPointEventTests {

    @Test("A point event becomes exactly one band with no end")
    func pointProducesOneSegment() {
        let result = segments(event(start: at(daysAgo: 3, hour: 14.5), span: .point))

        #expect(result.count == 1)
        #expect(result[0].dayOffset == -3)
        #expect(abs(result[0].startHour - 14.5) < 0.001)
        #expect(result[0].endHour == nil)
    }

    @Test("A point at midnight sits at hour 0 of its own day, not hour 24 of the previous")
    func midnightPointBelongsToTheNewDay() {
        let result = segments(event(start: at(daysAgo: 1, hour: 0), span: .point))

        #expect(result.count == 1)
        #expect(result[0].dayOffset == -1)
        #expect(result[0].startHour == 0)
    }
}

@Suite("Raster ranged events")
struct RasterRangedEventTests {

    @Test("A range inside one day stays one band")
    func rangeWithinADayIsOneSegment() {
        let start = at(daysAgo: 2, hour: 13)
        let result = segments(event(start: start, span: .range(end: start.addingTimeInterval(90 * 60))))

        #expect(result.count == 1)
        #expect(result[0].dayOffset == -2)
        #expect(abs(result[0].startHour - 13) < 0.001)
        #expect(abs((result[0].endHour ?? 0) - 14.5) < 0.001)
    }

    @Test("A range crossing midnight splits into two bands that meet at the boundary")
    func rangeAcrossMidnightSplits() {
        // 23:40 on the day before yesterday → 01:20 yesterday.
        let start = at(daysAgo: 2, hour: 23) .addingTimeInterval(40 * 60)
        let end = at(daysAgo: 1, hour: 1).addingTimeInterval(20 * 60)
        let result = segments(event(start: start, span: .range(end: end))).sorted { $0.dayOffset < $1.dayOffset }

        #expect(result.count == 2)

        // Earlier row: runs from 23:40 to the end of the day.
        #expect(result[0].dayOffset == -2)
        #expect(abs(result[0].startHour - 23.6667) < 0.001)
        #expect(abs((result[0].endHour ?? 0) - 24) < 0.001)

        // Later row: picks up at midnight and ends at 01:20.
        #expect(result[1].dayOffset == -1)
        #expect(result[1].startHour == 0)
        #expect(abs((result[1].endHour ?? 0) - 1.3333) < 0.001)
    }

    @Test("Both halves stay inside their own row's 0...24 clock")
    func splitBandsNeverLeaveTheDay() {
        let start = at(daysAgo: 3, hour: 22)
        let result = segments(event(start: start, span: .range(end: at(daysAgo: 2, hour: 6))))

        for segment in result {
            #expect(segment.startHour >= 0)
            #expect((segment.endHour ?? 0) <= 24)
            #expect((segment.endHour ?? 0) > segment.startHour)
        }
    }

    @Test("A range ending exactly at midnight leaves no sliver on the next row")
    func rangeEndingAtMidnightProducesOneSegment() {
        let start = at(daysAgo: 2, hour: 22)
        let result = segments(event(start: start, span: .range(end: at(daysAgo: 1, hour: 0))))

        #expect(result.count == 1)
        #expect(result[0].dayOffset == -2)
        #expect(abs((result[0].endHour ?? 0) - 24) < 0.001)
    }

    @Test("An end before the start is treated as zero-length rather than drawn backwards")
    func invertedRangeDoesNotDrawBackwards() {
        let start = at(daysAgo: 1, hour: 10)
        let result = segments(event(start: start, span: .range(end: at(daysAgo: 1, hour: 8))))

        for segment in result {
            #expect((segment.endHour ?? 0) > segment.startHour)
        }
    }
}

@Suite("Raster ongoing events")
struct RasterOngoingEventTests {

    @Test("An in-progress sleep is drawn up to now, never past it")
    func ongoingClampsToNow() {
        // Started at 09:00 today; `now` is 12:00.
        let result = segments(event(start: at(daysAgo: 0, hour: 9), span: .ongoing))

        #expect(result.count == 1)
        #expect(result[0].dayOffset == 0)
        #expect(abs(result[0].startHour - 9) < 0.001)
        #expect(abs((result[0].endHour ?? 0) - 12) < 0.001)
    }

    @Test("An in-progress sleep started yesterday bands across both rows up to now")
    func ongoingAcrossMidnight() {
        let result = segments(event(start: at(daysAgo: 1, hour: 21), span: .ongoing))
            .sorted { $0.dayOffset < $1.dayOffset }

        #expect(result.count == 2)
        #expect(abs(result[0].startHour - 21) < 0.001)
        #expect(abs((result[0].endHour ?? 0) - 24) < 0.001)
        #expect(result[1].dayOffset == 0)
        #expect(abs((result[1].endHour ?? 0) - 12) < 0.001)
    }

    @Test("A sleep left open for weeks is capped instead of smearing every row")
    func runawayOngoingIsCapped() {
        // A caregiver who forgot to log the wake-up shouldn't paint the whole chart.
        let result = segments(event(start: at(daysAgo: 40, hour: 20), span: .ongoing))

        #expect(result.count <= RasterLayout.maxSpanDays + 1)
    }
}

/// The clock convention is passed in explicitly rather than read from the machine, so
/// these assertions hold whichever way the test host is configured.
@Suite("Raster clock labels")
struct RasterClockLabelTests {

    @Test("Whole hours read as plain clock times")
    func wholeHours() {
        #expect(RasterChart.clockLabel(hour: 0, twelveHour: true) == "12 AM")
        #expect(RasterChart.clockLabel(hour: 7, twelveHour: true) == "7 AM")
        #expect(RasterChart.clockLabel(hour: 12, twelveHour: true) == "noon")
        #expect(RasterChart.clockLabel(hour: 19, twelveHour: true) == "7 PM")
    }

    @Test("Hour 24 is the same midnight as hour 0, not '24 AM'")
    func endOfDayWrapsToMidnight() {
        #expect(RasterChart.clockLabel(hour: 24, twelveHour: true) == "12 AM")
        #expect(RasterChart.clockLabel(hour: 24, twelveHour: false) == "00:00")
    }

    @Test("Zoomed-in ticks show minutes")
    func fractionalHours() {
        #expect(RasterChart.clockLabel(hour: 18.5, twelveHour: true) == "6:30 PM")
        #expect(RasterChart.clockLabel(hour: 0.25, twelveHour: true) == "12:15 AM")
        #expect(RasterChart.clockLabel(hour: 13.75, twelveHour: true) == "1:45 PM")
    }

    @Test("A 24-hour device gets 24-hour axis labels, matching the rest of the app")
    func twentyFourHourClock() {
        #expect(RasterChart.clockLabel(hour: 0, twelveHour: false) == "00:00")
        #expect(RasterChart.clockLabel(hour: 7, twelveHour: false) == "07:00")
        #expect(RasterChart.clockLabel(hour: 12, twelveHour: false) == "12:00")
        #expect(RasterChart.clockLabel(hour: 18.5, twelveHour: false) == "18:30")
    }
}
