//
//  FeedInsightsTests.swift
//  Out for DeliveryTests
//
//  Covers the pure feeding-pattern model: gap derivation, the weighted-statistics
//  primitives, circular hour-of-day smoothing, confidence gating, the projection,
//  and the bounds on the adaptive reminder interval.
//
//  All tests build synthetic histories against a fixed `now` and a fixed UTC calendar,
//  so hour-of-day assertions don't depend on the machine's time zone.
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

/// A feed at `hour` (UTC) on a whole day in the past: `daysAgo: 0` is the most recent
/// *complete* day. Anchoring on complete days matters — `now` is midday, so anchoring on
/// today would put afternoon feeds in the future, where the window filter drops them and
/// silently guts the newest day's support.
private func feed(daysAgo: Double, hour: Double) -> FeedPoint {
    let base = utc.startOfDay(for: now).addingTimeInterval(-(daysAgo + 1) * 86_400)
    return FeedPoint(date: base.addingTimeInterval(hour * 3_600))
}

/// A history where feeds sit every `spacingHours` around the clock for `days` days.
private func evenHistory(days: Int, spacingHours: Double) -> [FeedPoint] {
    var points: [FeedPoint] = []
    let perDay = Int(24 / spacingHours)
    for day in 0..<days {
        for slot in 0..<perDay {
            points.append(feed(daysAgo: Double(day), hour: Double(slot) * spacingHours))
        }
    }
    return points
}

// MARK: - Weighted statistics primitives

struct WeightedStatisticsTests {
    @Test func weightedPercentileMatchesHandComputedValues() {
        // Midpoint positions for equal weights are .125/.375/.625/.875, so p50 lands
        // halfway between 2 and 3 and p75 halfway between 3 and 4.
        let pairs: [(value: Double, weight: Double)] = [(1, 1), (2, 1), (3, 1), (4, 1)]
        #expect(FeedInsights.weightedPercentile(pairs, 0.50) == 2.5)
        #expect(FeedInsights.weightedPercentile(pairs, 0.75) == 3.5)
    }

    @Test func weightedPercentileRespectsWeightNotCount() {
        // Three cheap 1s and one heavy 10: over 95% of the weight sits at 10, so the
        // median must land near it rather than being dragged back by the light values.
        let pairs: [(value: Double, weight: Double)] = [(1, 1), (1, 1), (1, 1), (10, 100)]
        #expect(FeedInsights.weightedPercentile(pairs, 0.50) > 9)
    }

    @Test func weightedPercentileClampsAtTheExtremes() {
        let pairs: [(value: Double, weight: Double)] = [(1, 1), (2, 1), (3, 1)]
        #expect(FeedInsights.weightedPercentile(pairs, 0) == 1)
        #expect(FeedInsights.weightedPercentile(pairs, 1) == 3)
    }

    @Test func weightedPercentileHandlesSingleObservation() {
        #expect(FeedInsights.weightedPercentile([(value: 7, weight: 3)], 0.5) == 7)
    }

    @Test func effectiveSampleSizeEqualsCountForEqualWeights() {
        #expect(FeedInsights.effectiveSampleSize([1, 1, 1, 1]) == 4)
    }

    @Test func effectiveSampleSizeCollapsesWhenOneWeightDominates() {
        // Twenty observations, one carrying nearly all the weight, is not twenty samples.
        let weights = [1000.0] + Array(repeating: 1.0, count: 19)
        #expect(FeedInsights.effectiveSampleSize(weights) < 2)
    }

    @Test func effectiveSampleSizeIsZeroForNoWeight() {
        #expect(FeedInsights.effectiveSampleSize([]) == 0)
        #expect(FeedInsights.effectiveSampleSize([0, 0]) == 0)
    }

    @Test func circularDistanceWrapsAroundMidnight() {
        #expect(FeedInsights.circularDistance(23, 0) == 1)
        #expect(FeedInsights.circularDistance(0, 23) == 1)
        #expect(FeedInsights.circularDistance(22, 2) == 4)
        #expect(FeedInsights.circularDistance(0, 12) == 12)
        #expect(FeedInsights.circularDistance(6, 6) == 0)
    }
}

// MARK: - Gap derivation

struct FeedGapTests {
    @Test func gapsAreStartToStartBetweenConsecutiveFeeds() {
        let points = [
            feed(daysAgo: 1, hour: 0),
            feed(daysAgo: 1, hour: 3),
            feed(daysAgo: 1, hour: 7),
        ]
        let insights = FeedInsights(feeds: points, now: now, calendar: utc)
        #expect(insights.gaps.count == 2)
        #expect(insights.gaps[0].gap == 3 * 3_600)
        #expect(insights.gaps[1].gap == 4 * 3_600)
    }

    @Test func gapsAreDerivedInChronologicalOrderRegardlessOfInputOrder() {
        let ordered = [feed(daysAgo: 1, hour: 0), feed(daysAgo: 1, hour: 2)]
        let shuffled = [ordered[1], ordered[0]]
        let insights = FeedInsights(feeds: shuffled, now: now, calendar: utc)
        #expect(insights.gaps.count == 1)
        #expect(insights.gaps[0].gap == 2 * 3_600)
    }

    @Test func feedsOutsideTheWindowAreExcluded() {
        let points = [
            feed(daysAgo: 30, hour: 4),   // outside the 14-day window
            feed(daysAgo: 1, hour: 0),
            feed(daysAgo: 1, hour: 3),
        ]
        let insights = FeedInsights(feeds: points, now: now, calendar: utc)
        #expect(insights.feeds.count == 2)
        #expect(insights.gaps.count == 1)
    }

    @Test func singleFeedProducesNoGaps() {
        let insights = FeedInsights(feeds: [feed(daysAgo: 0, hour: 6)], now: now, calendar: utc)
        #expect(insights.gaps.isEmpty)
        #expect(insights.stats(atHour: 6) == nil)
    }
}

// MARK: - Time-of-day model

struct TimeOfDayModelTests {
    /// Baby feeds every 2h during the day and every 4h overnight (22:00–06:00).
    private func dayNightHistory(days: Int) -> [FeedPoint] {
        var points: [FeedPoint] = []
        for day in 0..<days {
            // Overnight: 22, 02, 06 — four-hour spacing.
            for hour in [22.0, 2.0, 6.0] {
                points.append(feed(daysAgo: Double(day), hour: hour))
            }
            // Daytime: 08 through 20 at two-hour spacing.
            for hour in stride(from: 8.0, through: 20.0, by: 2.0) {
                points.append(feed(daysAgo: Double(day), hour: hour))
            }
        }
        return points
    }

    @Test func overnightGapsReadLongerThanDaytimeGaps() {
        let insights = FeedInsights(feeds: dayNightHistory(days: 10), now: now, calendar: utc)
        let night = insights.stats(atHour: 2)
        let day = insights.stats(atHour: 12)

        #expect(night != nil)
        #expect(day != nil)
        // The whole point of the model: 2 AM should read materially longer than noon.
        #expect(night!.median > day!.median)
        #expect(night!.median > 3 * 3_600)
        #expect(day!.median < 3 * 3_600)
    }

    @Test func midnightWrapPullsSupportFromTheOtherSideOfTheClock() {
        // Feeds only ever at 23:30 and 00:30 — an hour-00 query must see both.
        var points: [FeedPoint] = []
        for day in 0..<12 {
            points.append(feed(daysAgo: Double(day), hour: 23.5))
            points.append(feed(daysAgo: Double(day), hour: 0.5))
        }
        let insights = FeedInsights(feeds: points, now: now, calendar: utc)
        let atMidnight = insights.stats(atHour: 0)
        #expect(atMidnight != nil)
        // Without circular wrapping the 23:30 observations would be ~23 hours away and
        // contribute nothing, leaving this far below the confidence threshold.
        #expect(atMidnight!.isConfident)
    }

    @Test func recencyWeightingFavorsTheRecentPattern() {
        // Nine older days at 4h spacing, four recent days at 2h spacing. The older era
        // contributes more observations at any given hour, so an unweighted median would
        // read 4h; recency weighting should land on the recent 2h pattern instead.
        var points: [FeedPoint] = []
        for day in 4..<13 {
            for hour in stride(from: 0.0, to: 24.0, by: 4.0) {
                points.append(feed(daysAgo: Double(day), hour: hour))
            }
        }
        for day in 0..<4 {
            for hour in stride(from: 0.0, to: 24.0, by: 2.0) {
                points.append(feed(daysAgo: Double(day), hour: hour))
            }
        }
        let insights = FeedInsights(feeds: points, now: now, calendar: utc)
        let stats = insights.stats(atHour: 12)
        #expect(stats != nil)
        // Closer to the recent 2h pattern than the older, more numerous 4h one.
        #expect(stats!.median < 3 * 3_600)
    }

    @Test func hourlyStatsCoverTheClockForADenseHistory() {
        let insights = FeedInsights(feeds: evenHistory(days: 12, spacingHours: 3), now: now, calendar: utc)
        let hourly = insights.hourlyStats()
        #expect(hourly.count == 24)
        #expect(hourly.allSatisfy { $0.isConfident })
    }

    @Test func outlierGapDoesNotDragTheMedian() {
        // A dense, regular 3h history plus one missed-log 15h gap.
        var points = evenHistory(days: 12, spacingHours: 3)
        points.append(FeedPoint(date: feed(daysAgo: 6, hour: 12).date.addingTimeInterval(15 * 3_600)))
        let insights = FeedInsights(feeds: points, now: now, calendar: utc)
        let stats = insights.stats(atHour: 12)
        #expect(stats != nil)
        // Percentile statistics absorb it; a mean would have been visibly pulled up.
        #expect(stats!.median < 4 * 3_600)
    }

    @Test func feedsPerHourPeaksWhereFeedsCluster() {
        // Cluster feeding 18:00–21:00, sparse elsewhere.
        var points: [FeedPoint] = []
        for day in 0..<12 {
            for hour in [18.0, 19.0, 20.0, 21.0] {
                points.append(feed(daysAgo: Double(day), hour: hour))
            }
            for hour in [3.0, 9.0] {
                points.append(feed(daysAgo: Double(day), hour: hour))
            }
        }
        let insights = FeedInsights(feeds: points, now: now, calendar: utc)
        #expect(insights.feedsPerHour(atHour: 19.5) > insights.feedsPerHour(atHour: 3))
    }
}

// MARK: - Projection

struct FeedProjectionTests {
    @Test func projectionIsNilWhenHistoryIsTooThin() {
        let points = [feed(daysAgo: 0, hour: 6), feed(daysAgo: 0, hour: 9)]
        let insights = FeedInsights(feeds: points, now: now, calendar: utc)
        #expect(insights.projection(lastFeed: points[1].date) == nil)
    }

    @Test func projectionLandsNearTheTypicalGapForASteadyPattern() {
        let insights = FeedInsights(feeds: evenHistory(days: 12, spacingHours: 3), now: now, calendar: utc)
        let last = feed(daysAgo: 0, hour: 9).date
        let projection = insights.projection(lastFeed: last)

        #expect(projection != nil)
        let gap = projection!.likely.timeIntervalSince(last)
        // A uniform 3h history should project ~3h, allowing for kernel smoothing.
        #expect(abs(gap - 3 * 3_600) < 45 * 60)
    }

    @Test func projectionWindowBracketsTheLikelyTime() {
        let insights = FeedInsights(feeds: evenHistory(days: 12, spacingHours: 3), now: now, calendar: utc)
        let last = feed(daysAgo: 0, hour: 9).date
        let projection = insights.projection(lastFeed: last)

        #expect(projection != nil)
        #expect(projection!.earliest <= projection!.likely)
        #expect(projection!.likely <= projection!.latest)
    }

    @Test func projectionIsStableAcrossAnHourBoundary() {
        // Refinement must not oscillate: two last-feed times a minute apart either side
        // of the hour should project nearly the same gap.
        let insights = FeedInsights(feeds: evenHistory(days: 12, spacingHours: 3), now: now, calendar: utc)
        let before = feed(daysAgo: 0, hour: 8).date.addingTimeInterval(59 * 60)
        let after = before.addingTimeInterval(120)

        let a = insights.projection(lastFeed: before)
        let b = insights.projection(lastFeed: after)
        #expect(a != nil)
        #expect(b != nil)
        #expect(abs(a!.typicalGap - b!.typicalGap) < 10 * 60)
    }
}

// MARK: - Adaptive reminder interval

struct AdaptiveIntervalTests {
    private let configured: TimeInterval = 3 * 3_600
    private let ceiling: TimeInterval = 4 * 3_600

    @Test func fallsBackToConfiguredWhenBelowTheGapBaseline() {
        // Only a handful of gaps — under `minGapsForAdaptive`.
        let points = (0..<5).map { feed(daysAgo: 0, hour: Double($0) * 3) }
        let insights = FeedInsights(feeds: points, now: now, calendar: utc)
        let interval = insights.adaptiveInterval(
            lastFeed: points.last!.date, configured: configured, maxInterval: ceiling
        )
        #expect(interval == configured)
    }

    @Test func fallsBackToConfiguredWhenTheHourItselfIsUnsupported() {
        // Plenty of gaps overall, but all clustered in the evening: a 4 AM query has
        // no local support and must not invent an interval.
        var points: [FeedPoint] = []
        for day in 0..<12 {
            for hour in stride(from: 17.0, through: 22.0, by: 1.0) {
                points.append(feed(daysAgo: Double(day), hour: hour))
            }
        }
        let insights = FeedInsights(feeds: points, now: now, calendar: utc)
        #expect(insights.hasAdaptiveBaseline)

        let fourAM = feed(daysAgo: 0, hour: 4).date
        let interval = insights.adaptiveInterval(
            lastFeed: fourAM, configured: configured, maxInterval: ceiling
        )
        #expect(interval == configured)
    }

    @Test func neverExceedsTheCaregiverCeiling() {
        // A very long 8h pattern would push well past the ceiling if unbounded.
        let insights = FeedInsights(feeds: evenHistory(days: 13, spacingHours: 8), now: now, calendar: utc)
        let last = feed(daysAgo: 0, hour: 8).date
        let interval = insights.adaptiveInterval(
            lastFeed: last, configured: configured, maxInterval: ceiling
        )
        #expect(interval <= ceiling)
    }

    @Test func neverDropsBelowTheFloorDuringClusterFeeding() {
        // Tight 1h cluster spacing must not ratchet the reminder down to an hour.
        let insights = FeedInsights(feeds: evenHistory(days: 13, spacingHours: 1), now: now, calendar: utc)
        let last = feed(daysAgo: 0, hour: 19).date
        let interval = insights.adaptiveInterval(
            lastFeed: last, configured: configured, maxInterval: ceiling
        )
        #expect(interval >= FeedInsights.adaptiveFloor)
    }

    @Test func mayExceedTheConfiguredIntervalWhenThePatternIsGenuinelyLonger() {
        // The agreed behavior: adaptive is allowed to stretch past the configured value,
        // bounded only by the ceiling.
        let insights = FeedInsights(feeds: evenHistory(days: 13, spacingHours: 4), now: now, calendar: utc)
        let last = feed(daysAgo: 0, hour: 8).date
        let interval = insights.adaptiveInterval(
            lastFeed: last, configured: configured, maxInterval: 6 * 3_600
        )
        #expect(interval > configured)
    }

    @Test func ceilingWinsWhenItIsBelowTheFloor() {
        // A contradictory configuration must resolve to the safety-relevant bound.
        let insights = FeedInsights(feeds: evenHistory(days: 13, spacingHours: 3), now: now, calendar: utc)
        let last = feed(daysAgo: 0, hour: 9).date
        let tightCeiling: TimeInterval = 30 * 60
        let interval = insights.adaptiveInterval(
            lastFeed: last, configured: configured, maxInterval: tightCeiling
        )
        #expect(interval == tightCeiling)
    }
}
