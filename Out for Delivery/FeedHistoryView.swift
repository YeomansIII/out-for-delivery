//
//  FeedHistoryView.swift
//  Out for Delivery
//
//  Full-screen feeding history, opened from "See all history" under the Insights
//  "Day by day" chart. It shows the same totals across the baby's whole history:
//  a bar per day for 2 weeks or a month, and a bar per week (average per logged day)
//  for 3 months or everything, where daily bars would be too thin to read.
//
//  The target band is the baby's current daily target, drawn behind every bar,
//  including older ones. Target changes over time are not kept.
//

import SwiftUI
import CoreData

struct FeedHistoryView: View {
    @ObservedObject var baby: Baby
    @FetchRequest private var feeds: FetchedResults<Feed>

    @State private var range: HistoryRange = .month
    @State private var chosenMetric: DailyMetric?
    @State private var selection: Date?
    /// The leading edge of the visible window while the chart scrolls.
    @State private var scrollPosition: Date

    enum HistoryRange: String, CaseIterable, Identifiable {
        case twoWeeks, month, threeMonths, all

        var id: Self { self }

        var title: String {
            switch self {
            case .twoWeeks: return "2W"
            case .month: return "1M"
            case .threeMonths: return "3M"
            case .all: return "All"
            }
        }

        /// Days visible at once, or nil to fit the whole history.
        var visibleDays: Int? {
            switch self {
            case .twoWeeks: return 14
            case .month: return 31
            case .threeMonths: return 91
            case .all: return nil
            }
        }

        /// Long ranges use a bar per week.
        var isWeekly: Bool { self == .threeMonths || self == .all }
    }

    /// - Parameter metric: the figure to open on, so the history matches the chart
    ///   the caregiver came from.
    init(baby: Baby, metric: DailyMetric?) {
        _baby = ObservedObject(wrappedValue: baby)
        _feeds = FetchRequest(
            sortDescriptors: [NSSortDescriptor(key: "timestamp", ascending: true)],
            predicate: NSPredicate(format: "babyID == %@", baby.id as CVarArg)
        )
        _chosenMetric = State(initialValue: metric)
        _scrollPosition = State(initialValue: Self.leadingEdge(visibleDays: HistoryRange.month.visibleDays))
    }

    private var unit: VolumeUnit { AppState.shared.volumeUnit }

    /// Every day from the first logged feed to today, padded back to fill the visible
    /// window when the history is shorter than it.
    private var days: [DayFeedTotal] {
        let points = feeds.map {
            FeedPoint(date: $0.timestamp, kind: $0.feedKind, volume: $0.volume, minutes: $0.nursingMinutes)
        }
        let logged = DailyFeedTotals.dayCount(since: feeds.first?.timestamp ?? Date())
        return DailyFeedTotals.build(points, days: max(logged, range.visibleDays ?? 0))
    }

    private var bars: [FeedTotalBar] {
        range.isWeekly
            ? DailyFeedTotals.weekly(days).map(FeedTotalBar.init(week:))
            : days.map(FeedTotalBar.init(day:))
    }

    var body: some View {
        let bars = bars
        let metrics = DailyMetric.available(in: bars)
        let metric = chosenMetric.flatMap { metrics.contains($0) ? $0 : nil } ?? metrics[0]
        let target = metric == .amount ? baby.dailyIntakeTarget : nil
        let scrolls = range.visibleDays.map { days.count > $0 } ?? false
        let marks = range == .twoWeeks

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Range", selection: $range) {
                    ForEach(HistoryRange.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                if metrics.count > 1 {
                    Picker("Show", selection: Binding(
                        get: { metric },
                        set: { chosenMetric = $0 }
                    )) {
                        ForEach(metrics) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                Text(FeedTotalsText.subtitle(metric, hasTarget: target != nil,
                                             weekly: range.isWeekly, nursingMarks: marks))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                FeedTotalsChart(
                    bars: bars,
                    metric: metric,
                    target: target,
                    unit: unit,
                    showsNursingMarks: marks,
                    layout: scrolls
                        ? .scrolling(visibleDays: range.visibleDays ?? days.count, position: $scrollPosition)
                        : .fixed,
                    selection: $selection
                )
                .frame(height: 300)

                if scrolls {
                    Text("Swipe the chart sideways to go further back.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                if let bar = bars.bar(containing: selection) ?? bars.last {
                    FeedTotalsCallout(bar: bar, unit: unit)
                        .padding(16)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            // Clears the floating Liquid Glass tab bar.
            .padding(.bottom, 90)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Feeding history")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: range) { _, newRange in
            selection = nil
            scrollPosition = Self.leadingEdge(visibleDays: newRange.visibleDays)
        }
    }

    /// The leading edge that puts today at the right of a `visibleDays` window.
    private static func leadingEdge(visibleDays: Int?) -> Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date()
        return calendar.date(byAdding: .day, value: -(visibleDays ?? 0), to: tomorrow) ?? tomorrow
    }
}
