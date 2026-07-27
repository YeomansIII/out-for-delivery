//
//  FeedInsights.swift
//  Out for Delivery
//
//  The feeding-pattern model behind the Insights tab and the opt-in adaptive feed
//  reminder. Newborns don't feed on a fixed clock — evening cluster feeding and a
//  long overnight stretch are the norm — so a single fixed interval is wrong twice
//  a day. This derives, per hour of day, how long the baby *actually* tends to go
//  between feeds.
//
//  Pure value-type logic like FeedMath / PatternAnalyzer / SessionGrouper: no Core
//  Data, no SwiftUI, no AlarmKit, so it is Sendable and unit-testable in isolation.
//  Callers map `Feed` managed objects to `FeedPoint` on the main actor.
//
//  Nothing here instructs. The charts describe what happened; the adaptive interval
//  only ever feeds the existing, caregiver-controlled reminder — bounded by a floor
//  and a per-baby ceiling so a learned value can never run away.
//

import Foundation

// MARK: - Input

/// One feed, flattened off the managed-object graph so the model stays pure.
struct FeedPoint: Sendable, Equatable {
    let date: Date
    let kind: FeedKind
    /// Bottle volume in canonical milliliters, when recorded.
    let volume: Double?
    /// Total nursing minutes across both sides, when recorded.
    let minutes: Int?

    init(date: Date, kind: FeedKind = .unspecified, volume: Double? = nil, minutes: Int? = nil) {
        self.date = date
        self.kind = kind
        self.volume = volume
        self.minutes = minutes
    }
}

// MARK: - Derived observations

/// One start-to-start interval: the baby fed at `start`, then next fed `gap` later.
/// Start-to-start (not end-to-start) matches how the contraction timer defines
/// interval, how parents speak ("she feeds every 3 hours"), and it is the only
/// definition available for bottle feeds, which carry no duration.
struct FeedGap: Sendable, Equatable {
    let start: Date
    let gap: TimeInterval
}

/// The model's read on one hour of the day.
struct HourStats: Sendable, Equatable {
    /// Hour of day this describes, 0..<24.
    let hour: Int
    /// Typical gap (weighted median).
    let median: TimeInterval
    /// Weighted 25th/75th percentile — the usual spread around `median`.
    let p25: TimeInterval
    let p75: TimeInterval
    /// Recency-weighted feeds per hour at this time of day. Peaks mark clustering.
    let feedsPerHour: Double
    /// How many observations meaningfully inform this hour (see `effectiveSampleSize`).
    let effectiveSamples: Double

    var isConfident: Bool { effectiveSamples >= FeedInsights.minEffectiveSamples }
}

/// A projected next feed. Deliberately a window, not a single instant — the honest
/// shape of the estimate, and it keeps the UI from reading as a schedule.
struct FeedProjection: Sendable, Equatable {
    /// Most likely next feed (weighted median gap applied to the last feed).
    let likely: Date
    /// The usual range around `likely` (p25–p75 of the gap distribution).
    let earliest: Date
    let latest: Date
    /// The gap this was built from, and the confidence behind it.
    let typicalGap: TimeInterval
    let effectiveSamples: Double
}

// MARK: - Model

/// Time-of-day feeding model over a recency-weighted window.
///
/// Each observed gap contributes to an hour's estimate in proportion to two weights:
///
/// - **recency** — `exp(-Δdays / tau)`. Newborn patterns shift fast; a 3-week-old and
///   a 6-week-old are different babies. Weighting keeps the model on the current stage
///   instead of averaging a month of change into mush.
/// - **proximity** — a circular Gaussian kernel on hour-of-day, wrapping at midnight.
///   Smoothing is what makes 24 hourly estimates viable on ~110 observations; without
///   it each hour would hold four or five samples. Hour 23 correctly borrows from 00.
///
/// Estimates are weighted *percentiles*, not means, so one missed log producing a
/// nine-hour "gap" shifts the answer barely at all.
struct FeedInsights: Sendable {

    // MARK: Tuning

    /// Observations older than this are ignored outright.
    static let windowDays: Double = 14
    /// Recency decay constant, in days (half-life ≈ 4.9 days).
    static let tauDays: Double = 7
    /// Circular kernel bandwidth, in hours.
    static let bandwidthHours: Double = 1.5
    /// Effective samples required before an hour's estimate is shown or acted on.
    /// Roughly "three recency-weighted days of support at this time of day". The window
    /// and decay cap the achievable total near 6, so this sits meaningfully below that
    /// without demanding an observation on nearly every day.
    static let minEffectiveSamples: Double = 3
    /// Total gaps in the window required before the adaptive interval engages at all.
    static let minGapsForAdaptive: Int = 20
    /// The adaptive interval never drops below this, so evening cluster feeding can't
    /// ratchet the reminder down into constant nagging.
    static let adaptiveFloor: TimeInterval = 90 * 60

    // MARK: Stored

    /// Feeds inside the window, oldest first.
    let feeds: [FeedPoint]
    /// Start-to-start gaps derived from `feeds`.
    let gaps: [FeedGap]
    /// End of the window — "now" for weighting purposes.
    let referenceDate: Date

    private let calendar: Calendar

    /// - Parameters:
    ///   - feeds: any order; filtered to the window and sorted internally.
    ///   - now: end of the window (injectable for tests).
    init(feeds: [FeedPoint], now: Date = Date(), calendar: Calendar = .current) {
        self.referenceDate = now
        self.calendar = calendar

        let cutoff = now.addingTimeInterval(-Self.windowDays * 86_400)
        let windowed = feeds
            .filter { $0.date >= cutoff && $0.date <= now }
            .sorted { $0.date < $1.date }
        self.feeds = windowed

        // Start-to-start between chronologically consecutive feeds. Outliers are kept:
        // percentile statistics absorb them, and dropping them would quietly hide real
        // long stretches too.
        self.gaps = zip(windowed, windowed.dropFirst()).map { earlier, later in
            FeedGap(start: earlier.date, gap: later.date.timeIntervalSince(earlier.date))
        }
    }

    /// Whether there is enough history for the adaptive reminder to engage at all.
    var hasAdaptiveBaseline: Bool { gaps.count >= Self.minGapsForAdaptive }

    // MARK: Weighting

    /// Recency weight for an observation, `exp(-Δdays / tau)`.
    private func recencyWeight(_ date: Date) -> Double {
        let days = referenceDate.timeIntervalSince(date) / 86_400
        return exp(-max(0, days) / Self.tauDays)
    }

    /// Shortest distance between two hours on a 24-hour circle: 23 and 00 are 1 apart.
    static func circularDistance(_ a: Double, _ b: Double) -> Double {
        let raw = abs(a - b).truncatingRemainder(dividingBy: 24)
        return min(raw, 24 - raw)
    }

    /// Gaussian kernel on that circular distance.
    private func proximityWeight(_ hourA: Double, _ hourB: Double) -> Double {
        let d = Self.circularDistance(hourA, hourB)
        let z = d / Self.bandwidthHours
        return exp(-0.5 * z * z)
    }

    /// Fractional hour of day, e.g. 14.5 for 2:30 PM.
    func hourOfDay(_ date: Date) -> Double {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        let h = Double(parts.hour ?? 0)
        let m = Double(parts.minute ?? 0)
        let s = Double(parts.second ?? 0)
        return h + m / 60 + s / 3600
    }

    // MARK: Estimates

    /// Weighted gap percentiles at a given hour of day, plus the confidence behind them.
    /// Returns nil when no observation carries meaningful weight there.
    func stats(atHour hour: Double) -> HourStats? {
        var values: [(value: Double, weight: Double)] = []
        values.reserveCapacity(gaps.count)

        for gap in gaps {
            let w = recencyWeight(gap.start) * proximityWeight(hourOfDay(gap.start), hour)
            // Negligible weights add nothing but rounding noise.
            guard w > 1e-6 else { continue }
            values.append((gap.gap, w))
        }
        guard !values.isEmpty else { return nil }

        // Confidence needs both *enough* evidence and evidence that isn't all riding on
        // one observation, so take the weaker of the two readings:
        //  - total weight answers "how much relevant support is there at this hour?"
        //    Feeds that only ever happen at 10 PM carry near-zero weight at 4 AM.
        //  - ESS answers "is that support spread across observations, or one spike?"
        // ESS alone is not enough: a dozen uniformly negligible weights score ESS ≈ 12
        // while summing to ~0, which would read as confident at an hour with no data.
        let weights = values.map(\.weight)
        let totalWeight = weights.reduce(0, +)
        let ess = min(totalWeight, Self.effectiveSampleSize(weights))

        return HourStats(
            hour: Int(hour.rounded(.down)) % 24,
            median: Self.weightedPercentile(values, 0.50),
            p25: Self.weightedPercentile(values, 0.25),
            p75: Self.weightedPercentile(values, 0.75),
            feedsPerHour: feedsPerHour(atHour: hour),
            effectiveSamples: ess
        )
    }

    /// Kernel-density estimate of feeds per hour at this time of day, averaged over the
    /// days actually covered. Peaks are cluster-feeding windows.
    ///
    /// Unweighted by recency on purpose: this is a descriptive "what does a typical day
    /// look like" readout over the whole window, and normalizing a recency-weighted count
    /// back into a per-day rate would need an equally weighted notion of "how many days",
    /// which buys nothing over a plain 14-day average.
    func feedsPerHour(atHour hour: Double) -> Double {
        guard !feeds.isEmpty else { return 0 }
        // Gaussian kernel integrates to σ√(2π) hours, so dividing the summed kernel
        // weights by it converts a count into a per-hour rate.
        let kernelArea = Self.bandwidthHours * sqrt(2 * Double.pi)
        let weighted = feeds.reduce(0.0) { $0 + proximityWeight(hourOfDay($1.date), hour) }
        return weighted / kernelArea / daysCovered
    }

    /// Days actually spanned by the data, floored at 1 so a single day's logs don't
    /// divide down to an implausibly small rate.
    private var daysCovered: Double {
        guard let first = feeds.first?.date, let last = feeds.last?.date else { return 1 }
        return max(1, last.timeIntervalSince(first) / 86_400)
    }

    /// One `HourStats` per hour 0...23, for the by-hour charts. Hours with no support
    /// are omitted rather than drawn as zero.
    func hourlyStats() -> [HourStats] {
        (0..<24).compactMap { stats(atHour: Double($0)) }
    }

    // MARK: Projection

    /// Projected next feed after `lastFeed`, or nil when the pattern isn't yet
    /// established enough to say (cold start shows the charts but not this).
    ///
    /// A predicted gap can land in a different hour than it started, so the estimate is
    /// refined once — recomputed at the hour the first estimate lands in, then averaged.
    /// One pass is stable; iterating further just oscillates across hour boundaries.
    func projection(lastFeed: Date) -> FeedProjection? {
        let startHour = hourOfDay(lastFeed)
        guard let first = stats(atHour: startHour), first.isConfident else { return nil }

        let landingHour = hourOfDay(lastFeed.addingTimeInterval(first.median))
        let refined = stats(atHour: landingHour)

        // Average the two reads when the refinement is itself trustworthy.
        func blend(_ a: TimeInterval, _ b: TimeInterval?) -> TimeInterval {
            guard let b, refined?.isConfident == true else { return a }
            return (a + b) / 2
        }

        let median = blend(first.median, refined?.median)
        let p25 = blend(first.p25, refined?.p25)
        let p75 = blend(first.p75, refined?.p75)

        return FeedProjection(
            likely: lastFeed.addingTimeInterval(median),
            earliest: lastFeed.addingTimeInterval(min(p25, median)),
            latest: lastFeed.addingTimeInterval(max(p75, median)),
            typicalGap: median,
            effectiveSamples: first.effectiveSamples
        )
    }

    // MARK: Adaptive reminder interval

    /// The interval the feed-on-demand reminder should use when the caregiver has opted
    /// into adapting to the baby's pattern.
    ///
    /// Built on **p75**, not the median: the reminder answers "the baby would usually
    /// have fed by now", and a median-based alert would fire before the baby was due
    /// roughly half the time — training the caregiver to ignore the one alert that
    /// matters. Bounded below by `adaptiveFloor` and above by the caregiver's own
    /// `maxInterval`, and falls back to `configured` whenever the data is too thin.
    func adaptiveInterval(
        lastFeed: Date,
        configured: TimeInterval,
        maxInterval: TimeInterval
    ) -> TimeInterval {
        guard hasAdaptiveBaseline,
              let stats = stats(atHour: hourOfDay(lastFeed)),
              stats.isConfident
        else { return configured }

        // A caregiver ceiling below the floor is a contradiction; honour the ceiling,
        // since it is the safety-relevant bound.
        let ceiling = max(maxInterval, 0)
        let floor = min(Self.adaptiveFloor, ceiling)
        return min(max(stats.p75, floor), ceiling)
    }

    // MARK: - Weighted statistics

    /// Effective sample size, `(Σw)² / Σw²` — the honest count of how many observations
    /// actually inform an estimate. Twenty samples with one dominant weight is not twenty
    /// samples, and gating on the raw count would let a single feed drive a projection.
    static func effectiveSampleSize(_ weights: [Double]) -> Double {
        let sum = weights.reduce(0, +)
        let sumSquares = weights.reduce(0) { $0 + $1 * $1 }
        guard sumSquares > 0 else { return 0 }
        return sum * sum / sumSquares
    }

    /// Weighted percentile, `p` in 0...1.
    ///
    /// Each observation is positioned at the *midpoint* of its own weight band, and the
    /// result interpolates between neighbouring positions. Interpolating across the band
    /// instead — from the previous value to the current one — lets a light neighbour drag
    /// a heavily-weighted observation a long way off, which defeats the point of weighting.
    static func weightedPercentile(_ pairs: [(value: Double, weight: Double)], _ p: Double) -> Double {
        guard !pairs.isEmpty else { return 0 }
        let sorted = pairs.sorted { $0.value < $1.value }
        let total = sorted.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return sorted[sorted.count / 2].value }

        // Cumulative midpoint position of each observation, in 0...1.
        var positions: [Double] = []
        positions.reserveCapacity(sorted.count)
        var cumulative = 0.0
        for entry in sorted {
            positions.append((cumulative + entry.weight / 2) / total)
            cumulative += entry.weight
        }

        if p <= positions[0] { return sorted[0].value }
        if p >= positions[positions.count - 1] { return sorted[sorted.count - 1].value }

        for index in 1..<positions.count {
            guard p <= positions[index] else { continue }
            let span = positions[index] - positions[index - 1]
            guard span > 0 else { return sorted[index].value }
            let fraction = (p - positions[index - 1]) / span
            let low = sorted[index - 1].value
            return low + (sorted[index].value - low) * fraction
        }
        return sorted[sorted.count - 1].value
    }
}
