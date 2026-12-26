//
//  FeedInsightsView.swift
//  Out for Delivery
//
//  The Insights tab: what this baby's feeding actually looks like over the last two
//  weeks, and — once there's enough history — when the next feed is likely.
//
//  Reading order is deliberate. The projection answers "what now?", the raster shows
//  the shape of recent days, "Day by day" shows how much the baby took each day, the
//  by-hour charts explain *why* the projection says what
//  it says, and the takeaways say it in words for anyone who doesn't want to read a
//  chart at 3 AM.
//
//  Everything here is descriptive. Nothing instructs, and nothing alerts — the one
//  alerting feature (the feed reminder) lives in the feed settings and is opt-in.
//

import SwiftUI
import Charts
import CoreData

struct FeedInsightsView: View {
    @ObservedObject var baby: Baby
    @FetchRequest private var feeds: FetchedResults<Feed>
    @FetchRequest private var sleeps: FetchedResults<Sleep>

    /// Which figure the "Day by day" chart shows. nil until the caregiver picks one.
    @State private var chosenDailyMetric: DailyMetric?
    /// The day tapped on the "Day by day" chart. nil shows today.
    @State private var selectedDay: Date?

    private var unit: VolumeUnit { AppState.shared.volumeUnit }

    /// The fetched feeds flattened for the pure models.
    private var feedPoints: [FeedPoint] {
        feeds.map {
            FeedPoint(date: $0.timestamp, kind: $0.feedKind, volume: $0.volume, minutes: $0.nursingMinutes)
        }
    }

    /// Recomputed when the fetch changes. Cheap (~110 gaps), but the charts redraw
    /// often, so the model is built once per body pass rather than per mark.
    private var insights: FeedInsights {
        FeedInsights(feeds: feedPoints)
    }

    init(baby: Baby) {
        _baby = ObservedObject(wrappedValue: baby)
        _feeds = FetchRequest(
            sortDescriptors: [NSSortDescriptor(key: "timestamp", ascending: true)],
            predicate: NSPredicate(format: "babyID == %@", baby.id as CVarArg)
        )
        _sleeps = FetchRequest(
            sortDescriptors: [NSSortDescriptor(key: "startDate", ascending: true)],
            predicate: NSPredicate(format: "babyID == %@", baby.id as CVarArg)
        )
    }

    var body: some View {
        Group {
            if feeds.isEmpty {
                ContentUnavailableView(
                    "No feeds logged",
                    systemImage: "chart.dots.scatter",
                    description: Text("Once you've logged a few feeds, patterns and a projected next feed appear here.")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        projectionCard
                        rasterSection
                        dailySection
                        intervalByHourSection
                        densitySection
                        takeawaysSection
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    // Clears the floating Liquid Glass tab bar so the last chart can be
                    // scrolled fully into view rather than sitting behind it.
                    .padding(.bottom, 90)
                }
                .background(Color(.systemGroupedBackground))
            }
        }
        .navigationTitle("Insights")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Projection

    /// Projected next feed, or nil while the pattern is still too thin to say.
    private var projection: FeedProjection? {
        guard let last = feeds.last?.timestamp else { return nil }
        return insights.projection(lastFeed: last)
    }

    @ViewBuilder
    private var projectionCard: some View {
        card {
            Label("Next feed", systemImage: "clock.badge.questionmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            if let projection {
                Text(TimeFormatting.clock(projection.likely))
                    .font(.system(.largeTitle, design: .rounded).weight(.semibold).monospacedDigit())

                Text("usually between \(TimeFormatting.clock(projection.earliest)) and \(TimeFormatting.clock(projection.latest))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Text("Based on how \(babyName) has fed around this time of day over the last two weeks. It's an estimate, not a schedule.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                Text("Still learning")
                    .font(.title3.weight(.semibold))
                Text(learningMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var learningMessage: String {
        let needed = max(0, FeedInsights.minGapsForAdaptive - insights.gaps.count)
        if needed > 0 {
            return "About \(needed) more logged feed\(needed == 1 ? "" : "s") and a projection will appear here."
        }
        return "There isn't enough history around this time of day yet. Feeds logged at other hours don't tell us much about this one."
    }

    private var babyName: String { baby.name.isEmpty ? "your baby" : baby.name }

    // MARK: - Raster

    /// The raster's layers, built from the live fetches.
    ///
    /// Note this covers *all* logged history, not the model's 14-day window. The two
    /// are deliberately independent: scrolling back to last month in the explorer is a
    /// question about the past, and it must not change what the projection predicts.
    private var rasterLayers: [RasterLayer] {
        let anchor = rasterAnchorDay
        let now = Date()

        let feedEvents = feeds.map { feed in
            RasterEvent(
                id: feed.id.uuidString,
                kind: .feed,
                start: feed.timestamp,
                // Timed nursing has a real duration worth drawing; a bottle logged
                // without one is a moment. Only visible once you zoom in.
                span: feed.nursingMinutes.map { .range(end: feed.timestamp.addingTimeInterval(Double($0) * 60)) } ?? .point,
                detail: feed.timelineSummary
            )
        }
        let sleepEvents = sleeps.map { sleep in
            RasterEvent(
                id: sleep.id.uuidString,
                kind: .sleep,
                start: sleep.startDate,
                span: sleep.endDate.map { .range(end: $0) } ?? .ongoing,
                detail: sleep.timelineSummary
            )
        }

        // Sleep first so its broad bands sit behind the feed marks.
        var layers: [RasterLayer] = []
        if !sleepEvents.isEmpty {
            layers.append(RasterLayer(kind: .sleep, events: sleepEvents, anchorDay: anchor, now: now))
        }
        layers.append(RasterLayer(kind: .feed, events: feedEvents, anchorDay: anchor, now: now))
        return layers
    }

    /// Row 0 is today, so the newest row is always the top one and the "now" line lands
    /// on it even before today's first feed is logged.
    private var rasterAnchorDay: Date { Calendar.current.startOfDay(for: Date()) }

    /// How far back history goes, in row offsets. Bounds how far the explorer can pan.
    private var rasterDayRange: ClosedRange<Double> {
        let oldest = min(feeds.first?.timestamp ?? Date(), sleeps.first?.startDate ?? Date())
        let offset = RasterLayout.dayOffset(of: oldest, from: rasterAnchorDay)
        return min(offset, -1)...0
    }

    /// Days shown in the inline preview. The explorer is where longer history lives.
    private static let previewDays: Double = 9

    @ViewBuilder
    private var rasterSection: some View {
        let layers = rasterLayers
        let dayRange = rasterDayRange

        section("When feeds happen", subtitle: rasterSubtitle) {
            // A static preview on purpose: any pan gesture here would compete with the
            // page's own scrolling. Tapping through to the explorer is what makes the
            // chart interactive, on a screen where gestures have nothing to fight.
            NavigationLink {
                RasterExplorerView(
                    layers: layers,
                    anchorDay: rasterAnchorDay,
                    now: Date(),
                    dayRange: dayRange
                )
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    RasterChart(
                        layers: layers,
                        anchorDay: rasterAnchorDay,
                        now: Date(),
                        xDomain: 0...24,
                        yDomain: max(dayRange.lowerBound, -Self.previewDays)...0
                    )
                    .frame(height: 190)

                    HStack(spacing: 10) {
                        ForEach(layers) { layer in
                            Label(layer.label, systemImage: "square.fill")
                                .font(.caption2)
                                .foregroundStyle(layer.kind.tint)
                        }
                        Spacer()
                        Label("Explore", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.medium))
                            .labelStyle(.titleAndIcon)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the full-screen raster, where you can zoom, pan and tap marks.")
        }
    }

    private var rasterSubtitle: String {
        sleeps.isEmpty
            ? "Each mark is one feed. Tight groups are cluster feeding. Tap to explore."
            : "Feeds over sleep, night shaded. Tap to zoom in and pan back through history."
    }

    // MARK: - Day by day

    /// Days on the chart, today included.
    private static let chartDays = 14

    /// The chart's 14 days plus the day before them, so the summary can compare the
    /// last 7 finished days with the 7 before those. Oldest first; today is last.
    private var dailyTotals: [DayFeedTotal] {
        DailyFeedTotals.build(feedPoints, days: Self.chartDays + 1)
    }

    @ViewBuilder
    private var dailySection: some View {
        let bars = dailyTotals.suffix(Self.chartDays).map(FeedTotalBar.init(day:))
        let metrics = DailyMetric.available(in: bars)
        let metric = chosenDailyMetric.flatMap { metrics.contains($0) ? $0 : nil } ?? metrics[0]
        let target = metric == .amount ? baby.dailyIntakeTarget : nil

        section("Day by day", subtitle: FeedTotalsText.subtitle(
            metric, hasTarget: target != nil, weekly: false, nursingMarks: true)) {
            VStack(alignment: .leading, spacing: 12) {
                if metrics.count > 1 {
                    Picker("Show", selection: Binding(
                        get: { metric },
                        set: { chosenDailyMetric = $0 }
                    )) {
                        ForEach(metrics) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                FeedTotalsChart(
                    bars: bars,
                    metric: metric,
                    target: target,
                    unit: unit,
                    showsNursingMarks: true,
                    layout: .fixed,
                    selection: $selectedDay
                )
                .frame(height: 190)

                if let bar = bars.bar(containing: selectedDay) ?? bars.last {
                    FeedTotalsCallout(bar: bar, unit: unit)
                }

                NavigationLink {
                    FeedHistoryView(baby: baby, metric: metric)
                } label: {
                    HStack {
                        Label("See all history", systemImage: "calendar")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Plain sentences comparing the last 7 finished days with the 7 before. Bottle
    /// amounts when there are any, otherwise the number of feeds.
    private var dailyTakeaways: [String] {
        let all = dailyTotals
        guard all.count == Self.chartDays + 1 else { return [] }
        let previousWeek = all[0..<7]
        let lastWeek = all[7..<14]
        var lines: [String] = []

        if lastWeek.contains(where: { $0.amountML > 0 }),
           let average = DailyFeedTotals.average(lastWeek, of: \.amountML) {
            var line = "Bottles averaged \(unit.formatted(fromMilliliters: average.mean)) a day \(weekSpan(average.days))"
            if let before = DailyFeedTotals.average(previousWeek, of: \.amountML), before.mean > 0 {
                line += comparison(average.mean, before.mean, beforeText: unit.formatted(fromMilliliters: before.mean))
            }
            lines.append(line + ".")

            if let target = baby.dailyIntakeTarget {
                let logged = lastWeek.filter(\.hasFeeds)
                let within = logged.filter { target.status(totalML: $0.amountML) == .within }.count
                lines.append("Within the daily target on \(within) of \(logged.count) logged days.")
            }
        } else if let average = DailyFeedTotals.average(lastWeek, of: { Double($0.feedCount) }) {
            let count = { (n: Double) in n.formatted(.number.precision(.fractionLength(0...1))) }
            var line = "Averaged \(count(average.mean)) feeds a day \(weekSpan(average.days))"
            if let before = DailyFeedTotals.average(previousWeek, of: { Double($0.feedCount) }) {
                line += comparison(average.mean, before.mean, beforeText: count(before.mean))
            }
            lines.append(line + ".")
        }
        return lines
    }

    private func weekSpan(_ days: Int) -> String {
        days == 7 ? "over the last 7 days" : "over the \(days) logged days of the last week"
    }

    /// ", up from …", ", down from …", or ", about the same as …" (within 5%).
    private func comparison(_ now: Double, _ before: Double, beforeText: String) -> String {
        guard before > 0 else { return "" }
        let change = (now - before) / before
        if abs(change) < 0.05 { return ", about the same as the week before (\(beforeText))" }
        return change > 0
            ? ", up from \(beforeText) the week before"
            : ", down from \(beforeText) the week before"
    }

    // MARK: - Interval by hour

    private var hourly: [HourStats] { insights.hourlyStats().filter(\.isConfident) }

    @ViewBuilder
    private var intervalByHourSection: some View {
        if hourly.count >= 4 {
            section("How long between feeds", subtitle: "Typical gap by time of day, with the usual range around it.") {
                Chart {
                    ForEach(hourly, id: \.hour) { stat in
                        AreaMark(
                            x: .value("Hour", stat.hour),
                            yStart: .value("Shortest", stat.p25 / 3600),
                            yEnd: .value("Longest", stat.p75 / 3600)
                        )
                        .foregroundStyle(NewbornEvent.feed.tint.opacity(0.15))
                        .interpolationMethod(.catmullRom)
                    }
                    ForEach(hourly, id: \.hour) { stat in
                        LineMark(
                            x: .value("Hour", stat.hour),
                            y: .value("Typical gap", stat.median / 3600)
                        )
                        .foregroundStyle(NewbornEvent.feed.tint)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                        .interpolationMethod(.catmullRom)
                    }
                }
                .chartXScale(domain: 0...23)
                .chartXAxis { clockAxis }
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let hours = value.as(Double.self) {
                                Text("\(Int(hours))h")
                            }
                        }
                    }
                }
                .frame(height: 200)
            }
        }
    }

    // MARK: - Density

    @ViewBuilder
    private var densitySection: some View {
        if hourly.count >= 4 {
            section("Busiest times", subtitle: "Feeds per hour across a typical day. Peaks are clusters.") {
                Chart(hourly, id: \.hour) { stat in
                    BarMark(
                        x: .value("Hour", stat.hour),
                        y: .value("Feeds per hour", stat.feedsPerHour)
                    )
                    .foregroundStyle(NewbornEvent.feed.tint.opacity(0.7))
                }
                .chartXScale(domain: 0...23)
                .chartXAxis { clockAxis }
                .chartYAxis(.hidden)
                .frame(height: 130)
            }
        }
    }

    // MARK: - Takeaways

    /// Two or three plain sentences. For most people at 3 AM this is the whole feature.
    private var takeaways: [String] {
        hourlyTakeaways + dailyTakeaways
    }

    private var hourlyTakeaways: [String] {
        guard hourly.count >= 4 else { return [] }
        var lines: [String] = []

        if let longest = hourly.max(by: { $0.median < $1.median }) {
            lines.append("Longest typical stretch is \(TimeFormatting.elapsedShort(longest.median)), starting around \(hourLabel(longest.hour)).")
        }
        let shortest = hourly.min(by: { $0.median < $1.median })
        let busiest = hourly.max(by: { $0.feedsPerHour < $1.feedsPerHour })

        if let shortest {
            // "Closest together" (shortest gap) and "busiest" (most feeds per hour)
            // usually describe the same cluster. Saying both with times a couple of
            // hours apart reads as a contradiction, so merge them when they agree.
            let sameWindow = busiest.map {
                FeedInsights.circularDistance(Double($0.hour), Double(shortest.hour)) <= 3
            } ?? false
            if sameWindow, let busiest {
                lines.append("Feeds bunch up between \(hourLabel(min(shortest.hour, busiest.hour))) and \(hourLabel(max(shortest.hour, busiest.hour))), about \(TimeFormatting.elapsedShort(shortest.median)) apart.")
            } else {
                lines.append("Feeds come closest together around \(hourLabel(shortest.hour)), about \(TimeFormatting.elapsedShort(shortest.median)) apart.")
                if let busiest {
                    lines.append("The busiest window is around \(hourLabel(busiest.hour)).")
                }
            }
        }
        return lines
    }

    @ViewBuilder
    private var takeawaysSection: some View {
        let lines = takeaways
        if !lines.isEmpty {
            card {
                Label("What that adds up to", systemImage: "text.quote")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(lines, id: \.self) { line in
                    Text(line).font(.subheadline)
                }
            }
        }
    }

    // MARK: - Shared chrome

    /// Shared x-axis for every by-hour chart, labelled in plain clock terms.
    private var clockAxis: some AxisContent {
        AxisMarks(values: [0, 6, 12, 18, 24]) { value in
            AxisGridLine()
            AxisValueLabel {
                if let hour = value.as(Double.self) {
                    Text(hourLabel(Int(hour)))
                }
            }
        }
    }

    /// Shared with the raster so every chart — and the takeaway sentences — agree with
    /// each other and with the device's 12/24-hour setting.
    private func hourLabel(_ hour: Int) -> String {
        RasterChart.clockLabel(hour: Double(hour))
    }

    @ViewBuilder
    private func section(
        _ title: String,
        subtitle: String,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            content()
        }
    }

    @ViewBuilder
    private func card(@ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
    }
}
