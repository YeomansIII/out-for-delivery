//
//  FeedInsightsView.swift
//  Out for Delivery
//
//  The Insights tab: what this baby's feeding actually looks like over the last two
//  weeks, and — once there's enough history — when the next feed is likely.
//
//  Reading order is deliberate. The projection answers "what now?", the raster shows
//  the shape of recent days, the by-hour charts explain *why* the projection says what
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

    /// Recomputed when the fetch changes. Cheap (~110 gaps), but the charts redraw
    /// often, so the model is built once per body pass rather than per mark.
    private var insights: FeedInsights {
        FeedInsights(feeds: feeds.map {
            FeedPoint(date: $0.timestamp, kind: $0.feedKind, volume: $0.volume, minutes: $0.nursingMinutes)
        })
    }

    init(baby: Baby) {
        _baby = ObservedObject(wrappedValue: baby)
        _feeds = FetchRequest(
            sortDescriptors: [NSSortDescriptor(key: "timestamp", ascending: true)],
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

    /// One drawable series of the raster. Layers are data-driven so adding sleep or
    /// diapers later is another entry here rather than a rewrite of the chart.
    private struct RasterSeries: Identifiable {
        let id: String
        let label: String
        let tint: Color
        let points: [RasterPoint]
    }

    private struct RasterPoint: Identifiable {
        let id: String
        let day: Date
        /// Clock position within the day, in hours (14.5 = 2:30 PM).
        let hour: Double
        let series: String
    }

    /// Feeds laid out as day × time-of-day, over the same window the model uses.
    /// Currently the only layer.
    private var rasterSeries: [RasterSeries] {
        let calendar = Calendar.current
        let cutoff = Date().addingTimeInterval(-FeedInsights.windowDays * 86_400)
        let points = feeds.filter { $0.timestamp >= cutoff }.map { feed -> RasterPoint in
            let day = calendar.startOfDay(for: feed.timestamp)
            let hour = feed.timestamp.timeIntervalSince(day) / 3600
            return RasterPoint(id: feed.id.uuidString, day: day, hour: hour, series: "Feeds")
        }
        return [RasterSeries(id: "feeds", label: "Feeds", tint: NewbornEvent.feed.tint, points: points)]
    }

    /// Distinct days drawn, used to size the chart so every row has room.
    private var rasterDayCount: Int {
        let calendar = Calendar.current
        return Set(rasterSeries.flatMap { $0.points }.map { calendar.startOfDay(for: $0.day) }).count
    }

    @ViewBuilder
    private var rasterSection: some View {
        let series = rasterSeries
        section("When feeds happen", subtitle: "Each mark is one feed over the last two weeks. Tight groups are cluster feeding.") {
            // The toggle appears once there is more than one layer to choose between.
            if series.count > 1 {
                HStack(spacing: 12) {
                    ForEach(series) { layer in
                        Label(layer.label, systemImage: "circle.fill")
                            .font(.caption)
                            .foregroundStyle(layer.tint)
                    }
                }
            }

            Chart {
                ForEach(series) { layer in
                    ForEach(layer.points) { point in
                        RectangleMark(
                            x: .value("Time of day", point.hour),
                            y: .value("Day", point.day, unit: .day),
                            width: .fixed(5),
                            height: .fixed(10)
                        )
                        .cornerRadius(2.5)
                        .foregroundStyle(layer.tint)
                    }
                }
            }
            .chartXScale(domain: 0...24)
            .chartXAxis { clockAxis }
            // Most recent day on top, matching the timeline's newest-first ordering.
            .chartYScale(domain: .automatic(includesZero: false, reversed: true))
            .chartYAxis {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            // Deliberately NOT vertically scrollable. A scrollable chart nested in a
            // scrolling page swallows the swipe, so the page can't be scrolled with a
            // finger over the chart. Sizing to fit lets the page do all the scrolling.
            .frame(height: rasterHeight)
        }
    }

    /// Tall enough to give every day row room, so no row is clipped.
    private var rasterHeight: CGFloat {
        max(180, CGFloat(rasterDayCount) * 19 + 40)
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

    private func hourLabel(_ hour: Int) -> String {
        switch hour % 24 {
        case 0: return "12 AM"
        case 12: return "noon"
        case let h where h < 12: return "\(h) AM"
        default: return "\(hour % 24 - 12) PM"
        }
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
