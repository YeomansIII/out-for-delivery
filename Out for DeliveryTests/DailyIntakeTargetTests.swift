//
//  DailyIntakeTargetTests.swift
//  Out for DeliveryTests
//
//  Covers `DailyIntakeTarget` — the daily bottle-intake range behind the Home fill
//  bar. The status line on Home states an exact amount above or below the range, so
//  the total and the comparison must be literal and free of unit-rounding misses.
//

import Testing
import Foundation
@testable import Out_for_Delivery

@Suite("Daily intake target")
struct DailyIntakeTargetTests {

    private let oz = VolumeUnit.ounces

    @Test("No target when the low end is zero or the range is backwards")
    func rejectsUnsetOrBackwardRanges() {
        #expect(DailyIntakeTarget(minML: 0, maxML: 0) == nil)
        #expect(DailyIntakeTarget(minML: 0, maxML: 700) == nil)
        #expect(DailyIntakeTarget(minML: 700, maxML: 500) == nil)
        #expect(DailyIntakeTarget(minML: 500, maxML: 500) != nil)
    }

    @Test("Status below, within, and above the range")
    func statusAgainstRange() throws {
        let target = try #require(DailyIntakeTarget(minML: oz.toMilliliters(16), maxML: oz.toMilliliters(24)))

        guard case .below(let short) = target.status(totalML: oz.toMilliliters(10)) else {
            Issue.record("Expected below"); return
        }
        #expect(abs(short - oz.toMilliliters(6)) < 0.001)

        #expect(target.status(totalML: oz.toMilliliters(20)) == .within)

        guard case .above(let over) = target.status(totalML: oz.toMilliliters(25)) else {
            Issue.record("Expected above"); return
        }
        #expect(abs(over - oz.toMilliliters(1)) < 0.001)
    }

    /// Four 4-oz bottles converted to ml one at a time must still land exactly on a
    /// 16-oz low end, not a hair short of it.
    @Test("Totals on a range edge count as within")
    func edgesAreWithin() throws {
        let target = try #require(DailyIntakeTarget(minML: oz.toMilliliters(16), maxML: oz.toMilliliters(24)))
        let fourBottles = (0..<4).reduce(0.0) { total, _ in total + oz.toMilliliters(4) }
        #expect(target.status(totalML: fourBottles) == .within)
        #expect(target.status(totalML: oz.toMilliliters(24)) == .within)
    }

    @Test("The bar runs past the range, and further for a larger total")
    func barScale() throws {
        let target = try #require(DailyIntakeTarget(minML: 400, maxML: 600))
        #expect(abs(target.scaleML(totalML: 100) - 690) < 0.001)
        #expect(target.scaleML(totalML: 900) == 900)
    }

    @Test("Only today's amounts count, and feeds without an amount add nothing")
    func totalsToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let noon = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12)))
        let earlyToday = noon.addingTimeInterval(-11 * 3600)
        let lateYesterday = noon.addingTimeInterval(-13 * 3600)

        let feeds: [(timestamp: Date, volume: Double?)] = [
            (noon, 120),
            (earlyToday, 90),
            (noon, nil),          // nursing: no amount
            (lateYesterday, 150), // previous day
        ]
        #expect(DailyIntakeTarget.totalML(feeds, on: noon, calendar: calendar) == 210)
    }
}
