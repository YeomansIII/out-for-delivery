//
//  FeedTotalsChart.swift
//  Out for Delivery
//
//  The bar chart of feeding totals shared by the Insights "Day by day" section and
//  the full-screen feeding history. Each bar is one day, or on long ranges one week
//  (its average per logged day). The daily target, when set, is a gray band with
//  dashed edges. It is always the baby's current target, also behind older bars.
//
//  Descriptive only: the chart and its text state amounts, never what to do.
//

import SwiftUI
import Charts

/// Which figure the feeding-totals chart shows.
enum DailyMetric: String, CaseIterable, Identifiable {
    case amount, feeds, nursing

    var id: Self { self }

    var title: String {
        switch self {
        case .amount: return "Amount"
        case .feeds: return "Feeds"
        case .nursing: return "Nursing"
        }
    }

    /// Only the figures that have something in them: no "Amount" for a baby who only
    /// nurses, no "Nursing" for one who only takes bottles. "Feeds" is always offered.
    static func available(in bars: [FeedTotalBar]) -> [DailyMetric] {
        var metrics: [DailyMetric] = []
        if bars.contains(where: { $0.amountML > 0 }) { metrics.append(.amount) }
        metrics.append(.feeds)
        if bars.contains(where: { $0.nursingMinutes > 0 }) { metrics.append(.nursing) }
        return metrics
    }
}

/// One bar: a day's totals, or a week's averages per logged day.
struct FeedTotalBar: Identifiable, Equatable {
    enum Source: Equatable {
        case day(DayFeedTotal)
        case week(WeekFeedTotal)
    }

    let source: Source

    init(day: DayFeedTotal) { source = .day(day) }
    init(week: WeekFeedTotal) { source = .week(week) }

    var id: Date { start }

    var start: Date {
        switch source {
        case .day(let day): return day.day
        case .week(let week): return week.weekStart
        }
    }

    var isWeek: Bool {
        if case .week = source { return true }
        return false
    }

    /// The calendar unit one bar covers.
    var component: Calendar.Component { isWeek ? .weekOfYear : .day }

    var hasFeeds: Bool {
        switch source {
        case .day(let day): return day.hasFeeds
        case .week(let week): return week.hasFeeds
        }
    }

    /// Today, or the current week: the figures are still moving.
    var inProgress: Bool {
        switch source {
        case .day(let day): return day.isToday
        case .week(let week): return week.includesToday
        }
    }

    var amountML: Double { perDay(\.amountML) }
    var feeds: Double { perDay { Double($0.feedCount) } }
    var nursingMinutes: Double { perDay { Double($0.nursingMinutes) } }

    /// Nursing feeds on a single day, for the "+n" mark. Weeks carry none.
    var nursingCount: Int {
        if case .day(let day) = source { return day.nursingCount }
        return 0
    }

    /// The bar's figure in the display unit (amounts converted from ml).
    func value(_ metric: DailyMetric, unit: VolumeUnit) -> Double {
        switch metric {
        case .amount: return unit.fromMilliliters(amountML)
        case .feeds: return feeds
        case .nursing: return nursingMinutes
        }
    }

    /// Whether `date` falls inside this bar's day or week.
    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard let end = calendar.date(byAdding: component, value: 1, to: start) else { return false }
        return date >= start && date < end
    }

    private func perDay(_ value: (DayFeedTotal) -> Double) -> Double {
        switch source {
        case .day(let day): return value(day)
        case .week(let week): return week.averagePerDay(value)
        }
    }
}

extension Array where Element == FeedTotalBar {
    /// The bar holding `date`, or nil.
    func bar(containing date: Date?) -> FeedTotalBar? {
        guard let date else { return nil }
        return first { $0.contains(date) }
    }
}

// MARK: - Chart

struct FeedTotalsChart: View {
    enum Layout {
        /// Every bar visible at once.
        case fixed
        /// Shows `visibleDays` days at a time and scrolls sideways through the rest.
        case scrolling(visibleDays: Int, position: Binding<Date>)
    }

    let bars: [FeedTotalBar]
    let metric: DailyMetric
    /// The daily target to draw, or nil. Only meaningful for `.amount`.
    let target: DailyIntakeTarget?
    let unit: VolumeUnit
    /// Whether to mark nursing feeds as "+n" above amount bars. Off when the bars are
    /// too thin for the label.
    let showsNursingMarks: Bool
    let layout: Layout
    @Binding var selection: Date?

    private let calendar = Calendar.current

    var body: some View {
        switch layout {
        case .fixed:
            chart
        case .scrolling(let visibleDays, let position):
            chart
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: TimeInterval(visibleDays) * 86_400)
                .chartScrollPosition(x: position)
        }
    }

    private var chart: some View {
        let selected = bars.bar(containing: selection)
        let first = bars.first?.start ?? calendar.startOfDay(for: Date())
        let lastBar = bars.last
        let end = lastBar.flatMap { calendar.date(byAdding: $0.component, value: 1, to: $0.start) } ?? first
        // Headroom above the tallest bar (and the target) for the "+n" and edge labels.
        let peak = max(
            bars.map { $0.value(metric, unit: unit) }.max() ?? 0,
            target.map { unit.fromMilliliters($0.maxML) } ?? 0
        )
        let top = peak > 0 ? peak * 1.15 : 1

        return Chart {
            // A neutral band, so it reads against the orange bars rather than blending in.
            if let target {
                RectangleMark(
                    yStart: .value("Target low", unit.fromMilliliters(target.minML)),
                    yEnd: .value("Target high", unit.fromMilliliters(target.maxML))
                )
                .foregroundStyle(Color.primary.opacity(0.10))
                .accessibilityHidden(true)
            }
            // A bar with nothing logged is left out: missing data, not zero intake.
            ForEach(bars.filter(\.hasFeeds)) { bar in
                BarMark(
                    x: .value("Date", bar.start, unit: bar.component),
                    y: .value(metric.title, bar.value(metric, unit: unit))
                )
                .foregroundStyle(NewbornEvent.feed.tint.opacity(opacity(bar, selected: selected)))
                .annotation(position: .top, spacing: 2) {
                    if showsNursingMarks, metric == .amount, bar.nursingCount > 0 {
                        Text("+\(bar.nursingCount)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel(FeedTotalsText.title(bar))
                .accessibilityValue(FeedTotalsText.breakdown(bar, unit: unit))
            }
            // Dashed edges drawn over the bars, so the range stays visible where a
            // bar covers the band. Each is labelled with its amount.
            if let target {
                targetEdge(target.maxML, labelPosition: .top)
                targetEdge(target.minML, labelPosition: .bottom)
            }
        }
        .chartXScale(domain: first...end)
        .chartYScale(domain: 0...top)
        .chartXSelection(value: $selection)
        // A tap picks a bar. Without this, a scrolling chart would only select on a
        // long press, because a drag scrolls it.
        .chartGesture { proxy in
            SpatialTapGesture().onEnded { tap in
                proxy.selectXValue(at: tap.location.x)
            }
        }
        .chartXAxis { xAxis }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(axisLabel(number))
                    }
                }
            }
        }
    }

    /// Day bars get a date every few days; week bars get a label per month.
    private var xAxis: some AxisContent {
        let isWeekly = bars.first?.isWeek ?? false
        let visibleDays: Int = {
            if case .scrolling(let days, _) = layout { return days }
            return bars.count
        }()
        return AxisMarks(values: isWeekly
                         ? .stride(by: .month)
                         : .stride(by: .day, count: visibleDays > 14 ? 7 : 3)) { _ in
            AxisGridLine()
            if isWeekly {
                AxisValueLabel(format: .dateTime.month(.abbreviated))
            } else {
                AxisValueLabel(format: .dateTime.month(.abbreviated).day(), centered: true)
            }
        }
    }

    /// One end of the target range: a dashed line across the chart, with its amount at
    /// the trailing edge (above the line for the top, below it for the bottom).
    private func targetEdge(_ ml: Double, labelPosition: AnnotationPosition) -> some ChartContent {
        RuleMark(y: .value("Target", unit.fromMilliliters(ml)))
            .foregroundStyle(Color.primary.opacity(0.55))
            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            .annotation(position: labelPosition, alignment: .trailing, spacing: 2) {
                Text(unit.formatted(fromMilliliters: ml))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .background(Color(.systemGroupedBackground).opacity(0.85), in: .rect(cornerRadius: 4))
            }
            .accessibilityHidden(true)
    }

    /// An in-progress bar is lighter because its day or week isn't over. While a bar
    /// is selected, the others dim so it stands out.
    private func opacity(_ bar: FeedTotalBar, selected: FeedTotalBar?) -> Double {
        let base = bar.inProgress ? 0.45 : 1
        guard let selected else { return base }
        return bar.id == selected.id ? base : base * 0.35
    }

    private func axisLabel(_ number: Double) -> String {
        let text = number.formatted(.number.precision(.fractionLength(0...1)))
        switch metric {
        case .amount: return "\(text) \(unit.abbreviation)"
        case .feeds: return text
        case .nursing: return "\(text)m"
        }
    }
}

// MARK: - Callout

/// The exact numbers for one bar, shown under the chart.
struct FeedTotalsCallout: View {
    let bar: FeedTotalBar
    let unit: VolumeUnit

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(FeedTotalsText.title(bar))
                .font(.subheadline.weight(.semibold))
            Text(FeedTotalsText.breakdown(bar, unit: unit))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Text

enum FeedTotalsText {
    static func subtitle(_ metric: DailyMetric, hasTarget: Bool, weekly: Bool, nursingMarks: Bool) -> String {
        let per = weekly ? "Average per day, by week" : "Each day"
        let what: String
        switch metric {
        case .amount: what = "\(per): bottle amount\(hasTarget ? ", with the daily target shaded" : "")."
        case .feeds: what = "\(per): number of feeds."
        case .nursing: what = "\(per): minutes spent nursing."
        }
        let marks = nursingMarks && metric == .amount ? " +n counts nursing feeds, which have no amount." : ""
        return "\(what)\(marks) Tap a bar for its numbers."
    }

    static func title(_ bar: FeedTotalBar) -> String {
        switch bar.source {
        case .day(let day):
            if day.isToday { return "Today so far" }
            if Calendar.current.isDateInYesterday(day.day) { return "Yesterday" }
            return day.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        case .week(let week):
            if week.includesToday { return "This week so far" }
            return "Week of \(week.weekStart.formatted(.dateTime.month(.abbreviated).day()))"
        }
    }

    static func breakdown(_ bar: FeedTotalBar, unit: VolumeUnit) -> String {
        switch bar.source {
        case .day(let day): return dayBreakdown(day, unit: unit)
        case .week(let week): return weekBreakdown(week, unit: unit)
        }
    }

    /// e.g. "22.5 oz from 7 bottles · 2 nursing feeds, 35 min".
    private static func dayBreakdown(_ day: DayFeedTotal, unit: VolumeUnit) -> String {
        guard day.hasFeeds else { return "No feeds logged" }
        var parts: [String] = []
        if day.bottleCount > 0 {
            let bottles = "\(day.bottleCount) bottle\(day.bottleCount == 1 ? "" : "s")"
            parts.append(day.amountML > 0
                         ? "\(unit.formatted(fromMilliliters: day.amountML)) from \(bottles)"
                         : bottles)
        } else if day.amountML > 0 {
            parts.append(unit.formatted(fromMilliliters: day.amountML))
        }
        if day.nursingCount > 0 {
            var nursing = "\(day.nursingCount) nursing feed\(day.nursingCount == 1 ? "" : "s")"
            if day.nursingMinutes > 0 { nursing += ", \(day.nursingMinutes) min" }
            parts.append(nursing)
        }
        if parts.isEmpty {
            parts.append("\(day.feedCount) feed\(day.feedCount == 1 ? "" : "s")")
        }
        return parts.joined(separator: " · ")
    }

    /// e.g. "Per day: 21.0 oz · 8.3 feeds · 40 min nursing (5 logged days)".
    private static func weekBreakdown(_ week: WeekFeedTotal, unit: VolumeUnit) -> String {
        guard week.hasFeeds else { return "No feeds logged" }
        let number = { (n: Double) in n.formatted(.number.precision(.fractionLength(0...1))) }
        var parts: [String] = []
        let amount = week.averagePerDay(\.amountML)
        if amount > 0 { parts.append(unit.formatted(fromMilliliters: amount)) }
        parts.append("\(number(week.averagePerDay { Double($0.feedCount) })) feeds")
        let nursing = week.averagePerDay { Double($0.nursingMinutes) }
        if nursing > 0 { parts.append("\(Int(nursing.rounded())) min nursing") }
        let logged = week.averagedDays.count
        return "Per day: \(parts.joined(separator: " · ")) (\(logged) logged day\(logged == 1 ? "" : "s"))"
    }
}
