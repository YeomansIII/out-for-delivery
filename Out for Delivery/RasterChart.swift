//
//  RasterChart.swift
//  Out for Delivery
//
//  The raster: one row per calendar day, clock time along the x axis, a mark wherever
//  something happened. It is the view that makes a newborn's day *shape* visible —
//  the overnight stretch, the evening cluster, the drift of a schedule over weeks.
//
//  Two pieces live here:
//
//  * `RasterLayout` — pure, calendar-only layout. Its real job is splitting ranged
//    events (a sleep) at midnight, because a row *is* a day: a nap from 23:40 to 01:20
//    has to be drawn as two bands, not one impossible backwards one.
//  * `RasterChart` — the SwiftUI/Charts view. It renders a given domain and knows
//    nothing about Core Data or gestures, so both the small inline preview on the
//    Insights tab and the interactive full-screen explorer draw the same chart.
//
//  Purely descriptive, like the rest of the Insights tab. Nothing here alerts.
//

import SwiftUI
import Charts

// MARK: - Data

/// How an event occupies time.
///
/// Feeds without a recorded duration are points; sleeps (and timed nursing) are ranges.
/// `ongoing` is deliberately distinct from `range` — a sleep in progress has no end yet,
/// and the layout clamps it to "now" rather than guessing one.
enum RasterSpan: Equatable {
    case point
    case range(end: Date)
    case ongoing
}

/// A single loggable thing to draw on the raster, independent of Core Data so the
/// chart and its layout stay unit-testable.
struct RasterEvent: Identifiable, Equatable {
    let id: String
    let kind: NewbornEvent
    let start: Date
    let span: RasterSpan
    /// One-line description for the inspect callout, e.g. "Bottle feed · 90 ml".
    let detail: String
}

/// One band drawn on one row. A single `RasterEvent` produces one segment unless it
/// crosses midnight, in which case it produces one per day it touches.
struct RasterSegment: Identifiable, Equatable {
    let id: String
    let eventID: String
    let kind: NewbornEvent
    /// Row position. `0` is the anchor day (today) and each earlier day is one *lower*,
    /// so a plain ascending y axis puts today at the top — no reversed scale needed,
    /// which in turn keeps the pan/zoom arithmetic in the explorer sign-consistent.
    let dayOffset: Double
    /// Clock hour the band starts at on this row, `0..<24`.
    let startHour: Double
    /// Clock hour the band ends at on this row; nil for a point event.
    let endHour: Double?
}

/// A toggleable group of events of one type.
struct RasterLayer: Identifiable {
    let id: String
    let kind: NewbornEvent
    let events: [RasterEvent]
    /// Laid out once at construction rather than per redraw — the explorer rebuilds
    /// the chart body on every frame of a pinch.
    let segments: [RasterSegment]
    /// Segments only carry an event id; tapping resolves back through this rather than
    /// scanning `events`, which would make hit-testing quadratic.
    let eventsByID: [String: RasterEvent]

    var label: String { kind.title + "s" }

    init(kind: NewbornEvent, events: [RasterEvent], anchorDay: Date, now: Date, calendar: Calendar = .current) {
        self.id = kind.title
        self.kind = kind
        self.events = events
        self.segments = events.flatMap {
            RasterLayout.segments(for: $0, anchorDay: anchorDay, now: now, calendar: calendar)
        }
        self.eventsByID = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

/// What an interactive raster reports back to its host.
///
/// Everything is already in chart terms — the host moves domains and never touches a
/// pixel. Zoom anchors are absolute data coordinates resolved *once* when the pinch
/// begins, because the domain itself is changing while the gesture runs; pan arrives as
/// a fraction of the plot for the same reason.
enum RasterInteraction {
    /// Cumulative magnification since the pinch began, about a fixed point.
    case zoom(magnification: Double, anchorHour: Double, anchorDay: Double)
    /// Cumulative drag since it began, as a fraction of plot width / height.
    case pan(fractionX: Double, fractionY: Double)
    /// A gesture finished — the host should release its captured base domains.
    case ended
    case tap(hour: Double, dayOffset: Double)
}

// MARK: - Layout

enum RasterLayout {
    /// An open-ended sleep that was never closed out would otherwise band across every
    /// row back to the day it started. Cap the run so one forgotten entry can't smear
    /// the whole chart; the excess is dropped rather than drawn as a lie.
    static let maxSpanDays = 3

    /// Row position for a day relative to the anchor: 0 for the anchor day, −1 for the
    /// day before it, and so on.
    static func dayOffset(of day: Date, from anchorDay: Date, calendar: Calendar = .current) -> Double {
        let anchor = calendar.startOfDay(for: anchorDay)
        let target = calendar.startOfDay(for: day)
        return Double(calendar.dateComponents([.day], from: anchor, to: target).day ?? 0)
    }

    /// Bands for one event, split at midnight so every band sits inside a single row.
    static func segments(
        for event: RasterEvent,
        anchorDay: Date,
        now: Date,
        calendar: Calendar = .current
    ) -> [RasterSegment] {
        switch event.span {
        case .point:
            let day = calendar.startOfDay(for: event.start)
            return [RasterSegment(
                id: event.id,
                eventID: event.id,
                kind: event.kind,
                dayOffset: dayOffset(of: day, from: anchorDay, calendar: calendar),
                startHour: hour(of: event.start, in: day, calendar: calendar),
                endHour: nil
            )]

        case .range(let end):
            return bands(for: event, end: max(event.start, end), anchorDay: anchorDay, calendar: calendar)

        case .ongoing:
            // Still happening: draw up to now, never past it.
            return bands(for: event, end: max(event.start, now), anchorDay: anchorDay, calendar: calendar)
        }
    }

    private static func bands(
        for event: RasterEvent,
        end: Date,
        anchorDay: Date,
        calendar: Calendar
    ) -> [RasterSegment] {
        var segments: [RasterSegment] = []
        var day = calendar.startOfDay(for: event.start)
        let lastDay = calendar.startOfDay(for: end)
        var index = 0

        while day <= lastDay, index <= maxSpanDays {
            let nextDay = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            let bandStart = max(event.start, day)
            let bandEnd = min(end, nextDay)
            let from = hour(of: bandStart, in: day, calendar: calendar)
            let to = hour(of: bandEnd, in: day, calendar: calendar, allowingEndOfDay: true)

            // A sleep ending exactly at midnight yields a zero-width band on the
            // following row. Drop it rather than draw something invisible.
            if to > from {
                segments.append(RasterSegment(
                    id: "\(event.id)#\(index)",
                    eventID: event.id,
                    kind: event.kind,
                    dayOffset: dayOffset(of: day, from: anchorDay, calendar: calendar),
                    startHour: from,
                    endHour: to
                ))
            }

            day = nextDay
            index += 1
        }
        return segments
    }

    /// Clock position within `day`, in hours.
    ///
    /// Clamped to `0...24` because a DST "fall back" day really is 25 hours long, and
    /// the x axis is a 24-hour clock. A one-hour smear twice a year is the honest
    /// trade against drawing outside the plot.
    private static func hour(
        of date: Date,
        in day: Date,
        calendar: Calendar,
        allowingEndOfDay: Bool = false
    ) -> Double {
        let raw = date.timeIntervalSince(day) / 3600
        return min(max(raw, 0), allowingEndOfDay ? 24 : 23.999)
    }
}

// MARK: - Chart

struct RasterChart: View {
    let layers: [RasterLayer]
    /// Row 0. Normally today, so the newest row is the top one and the "now" line lands
    /// on it.
    let anchorDay: Date
    let now: Date
    /// Visible clock-time window, in hours within `0...24`.
    let xDomain: ClosedRange<Double>
    /// Visible day window, in `dayOffset` units (negative = further back).
    let yDomain: ClosedRange<Double>

    var selectedEventID: String?
    var showsNightShading = true
    var showsNowLine = true
    var showsAxisLabels = true
    var calendar: Calendar = .current
    /// Non-nil makes the chart interactive. Left nil for the inline preview: an
    /// always-attached drag gesture would swallow the enclosing page's scroll, which is
    /// exactly why the interactive raster gets its own full-screen home.
    var onInteraction: ((RasterInteraction) -> Void)?

    /// Resolved from the pinch's start location on the first change and held for the
    /// rest of the gesture, so the anchor doesn't chase the domain it is changing.
    @State private var zoomAnchor: (hour: Double, day: Double)?

    /// Hours treated as night for the background band. Purely a reading aid — it is a
    /// fixed convention, not a claim about this baby.
    private static let nightStart: Double = 19
    private static let nightEnd: Double = 7

    /// Ceiling on how thick a row can get. Vertical zoom is meant to make rows readable,
    /// not to turn two days into two full-screen slabs.
    private static let maximumRowHeight: CGFloat = 46

    var body: some View {
        GeometryReader { geometry in
            // Rows and minimum mark widths are pixel decisions, so they need the actual
            // size. The axis inset is approximate; being a few points off only changes
            // the gap between rows, never where a mark lands.
            let plotHeight = max(1, geometry.size.height - (showsAxisLabels ? 26 : 0))
            let plotWidth = max(1, geometry.size.width - (showsAxisLabels ? 44 : 0))
            // Capped: zooming down to two rows would otherwise give each one half the
            // screen, and a 300-point-tall bar stops reading as a band of time.
            let rowHeight = min(Self.maximumRowHeight, plotHeight / max(1, yDomain.upperBound - yDomain.lowerBound + 1))
            // Smallest band that still reads as a mark. Zooming in past this point is
            // what turns "a feed happened" into "a feed that lasted 18 minutes".
            let minimumHours = (3.5 / plotWidth) * (xDomain.upperBound - xDomain.lowerBound)

            chart(rowHeight: rowHeight, minimumHours: minimumHours)
        }
    }

    @ViewBuilder
    private func chart(rowHeight: CGFloat, minimumHours: Double) -> some View {
        if let onInteraction {
            plot(rowHeight: rowHeight, minimumHours: minimumHours)
                .chartGesture { proxy in interactionGesture(proxy: proxy, send: onInteraction) }
        } else {
            plot(rowHeight: rowHeight, minimumHours: minimumHours)
        }
    }

    private func plot(rowHeight: CGFloat, minimumHours: Double) -> some View {
        Chart {
            if showsNightShading {
                ForEach(nightBands) { band in
                    RectangleMark(
                        xStart: .value("From", band.start),
                        xEnd: .value("To", band.end)
                    )
                    .foregroundStyle(Color.primary.opacity(0.06))
                }
            }

            ForEach(drawables(rowHeight: rowHeight, minimumHours: minimumHours)) { mark in
                RectangleMark(
                    xStart: .value("Start", mark.startHour),
                    xEnd: .value("End", mark.endHour),
                    y: .value("Day", mark.dayOffset),
                    height: .fixed(mark.height)
                )
                .cornerRadius(mark.cornerRadius)
                .foregroundStyle(mark.color)
            }

            if showsNowLine, nowHour >= xDomain.lowerBound, nowHour <= xDomain.upperBound {
                RuleMark(x: .value("Now", nowHour))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .foregroundStyle(Color.secondary.opacity(0.55))
            }
        }
        .chartXScale(domain: xDomain)
        .chartYScale(domain: yDomain.lowerBound - 0.5 ... yDomain.upperBound + 0.5)
        // Marks use fixed pixel heights and are deliberately drawn one row beyond the
        // window so panning doesn't pop them in at the edge. Without clipping, that
        // overflow paints straight over the axis labels and out of the chart entirely.
        .chartPlotStyle { $0.clipped() }
        .chartXAxis {
            if showsAxisLabels {
                AxisMarks(values: xTicks) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let hour = value.as(Double.self) {
                            Text(RasterChart.clockLabel(hour: hour))
                        }
                    }
                }
            }
        }
        .chartYAxis {
            if showsAxisLabels {
                AxisMarks(position: .leading, values: yTicks) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let offset = value.as(Double.self) {
                            Text(dayLabel(offset: offset))
                        }
                    }
                }
            }
        }
    }

    // MARK: Interaction

    /// Pinch, drag and tap, running simultaneously so a two-finger gesture can zoom and
    /// reposition at once — the same feel as a map.
    private func interactionGesture(
        proxy: ChartProxy,
        send: @escaping (RasterInteraction) -> Void
    ) -> some Gesture {
        let plotSize = proxy.plotSize

        let magnify = MagnifyGesture()
            .onChanged { value in
                let anchor: (hour: Double, day: Double)
                if let zoomAnchor {
                    anchor = zoomAnchor
                } else {
                    // Falls back to the middle of the window if the location can't be
                    // resolved, which degrades to centred zoom rather than jumping.
                    let resolved = (
                        hour: proxy.value(atX: value.startLocation.x, as: Double.self)
                            ?? (xDomain.lowerBound + xDomain.upperBound) / 2,
                        day: proxy.value(atY: value.startLocation.y, as: Double.self)
                            ?? (yDomain.lowerBound + yDomain.upperBound) / 2
                    )
                    zoomAnchor = resolved
                    anchor = resolved
                }
                send(.zoom(
                    magnification: Double(value.magnification),
                    anchorHour: anchor.hour,
                    anchorDay: anchor.day
                ))
            }
            .onEnded { _ in
                zoomAnchor = nil
                send(.ended)
            }

        let drag = DragGesture(minimumDistance: 4)
            .onChanged { value in
                send(.pan(
                    fractionX: Double(value.translation.width) / Double(max(1, plotSize.width)),
                    fractionY: Double(value.translation.height) / Double(max(1, plotSize.height))
                ))
            }
            .onEnded { _ in send(.ended) }

        let tap = SpatialTapGesture()
            .onEnded { value in
                guard let hour = proxy.value(atX: value.location.x, as: Double.self),
                      let day = proxy.value(atY: value.location.y, as: Double.self) else { return }
                send(.tap(hour: hour, dayOffset: day))
            }

        return SimultaneousGesture(SimultaneousGesture(magnify, drag), tap)
    }

    // MARK: Marks

    /// A segment with every drawing decision already made.
    ///
    /// Resolving these outside the chart builder is not just tidiness: with the layer
    /// loop, the selection test and the point/range branch all inline, the expression
    /// became too complex for the type checker. It also does the per-frame work once,
    /// which matters because a pinch rebuilds this body every frame.
    private struct Drawable: Identifiable {
        let id: String
        let dayOffset: Double
        let startHour: Double
        let endHour: Double
        let height: CGFloat
        let cornerRadius: CGFloat
        let color: Color
    }

    private func drawables(rowHeight: CGFloat, minimumHours: Double) -> [Drawable] {
        // A feed with no recorded duration is a moment, not a span, so it gets a fixed
        // on-screen width centred on its timestamp. One that *does* have a duration is
        // drawn at its true width — which is the point of being able to zoom in: at a
        // whole day an 18-minute nursing session and an instant are both a dot, and at
        // two hours across they are visibly different things.
        let pointHours = minimumHours * 1.5

        return layers.flatMap { layer -> [Drawable] in
            let isSleep = layer.kind == .sleep
            return layer.segments.compactMap { segment -> Drawable? in
                // Rows outside the window still cost a mark each; dropping them is what
                // keeps a pinch smooth on a long history.
                guard segment.dayOffset >= yDomain.lowerBound - 1,
                      segment.dayOffset <= yDomain.upperBound + 1 else { return nil }

                let isSelected = segment.eventID == selectedEventID
                let height = rowHeight * (isSleep ? 0.52 : 0.8) * (isSelected ? 1.35 : 1)
                let color = isSelected || !isSleep ? layer.kind.tint : layer.kind.tint.opacity(0.42)

                let start: Double
                let end: Double
                if let endHour = segment.endHour {
                    start = segment.startHour
                    end = max(endHour, segment.startHour + minimumHours)
                } else {
                    start = segment.startHour - pointHours / 2
                    end = segment.startHour + pointHours / 2
                }

                return Drawable(
                    id: segment.id,
                    dayOffset: segment.dayOffset,
                    startHour: start,
                    endHour: end,
                    height: height,
                    cornerRadius: min(3, height / 2),
                    color: color
                )
            }
        }
    }

    private struct NightBand: Identifiable {
        let id: String
        let start: Double
        let end: Double
    }

    private var nightBands: [NightBand] {
        [
            NightBand(id: "early", start: 0, end: Self.nightEnd),
            NightBand(id: "late", start: Self.nightStart, end: 24)
        ]
    }

    private var nowHour: Double {
        now.timeIntervalSince(calendar.startOfDay(for: now)) / 3600
    }

    // MARK: Axes

    /// Tick spacing follows the zoom: six-hour marks across a whole day, down to
    /// quarter-hours when you've zoomed into a single cluster.
    private var xTickStride: Double {
        switch xDomain.upperBound - xDomain.lowerBound {
        case ..<1.5: return 0.25
        case ..<3: return 0.5
        case ..<6: return 1
        case ..<12: return 2
        case ..<20: return 3
        default: return 6
        }
    }

    private var xTicks: [Double] {
        let step = xTickStride
        var ticks: [Double] = []
        var value = (xDomain.lowerBound / step).rounded(.up) * step
        while value <= xDomain.upperBound + 1e-9 {
            ticks.append(value)
            value += step
        }
        return ticks
    }

    private var yTicks: [Double] {
        let span = yDomain.upperBound - yDomain.lowerBound
        let step = max(1, Int((span / 9).rounded(.up)))
        return stride(from: Int(yDomain.lowerBound.rounded()), through: Int(yDomain.upperBound.rounded()), by: step)
            .map(Double.init)
    }

    private func dayLabel(offset: Double) -> String {
        guard let date = calendar.date(byAdding: .day, value: Int(offset.rounded()), to: calendar.startOfDay(for: anchorDay)) else {
            return ""
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// Whether this device shows clock times as AM/PM or on a 24-hour clock.
    ///
    /// Asked of the locale rather than assumed: everywhere else in the app times come
    /// from `TimeFormatting.clock`, which is locale-aware, so hardcoding "6 PM" here
    /// would have the axis disagree with the projection card sitting right above it.
    static let usesTwelveHourClock: Bool = {
        let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "h"
        return format.contains("a") || format.contains("h")
    }()

    /// `18` → "6 PM" or "18:00"; `18.5` → "6:30 PM" or "18:30"; `24` wraps to midnight.
    static func clockLabel(hour: Double, twelveHour: Bool = RasterChart.usesTwelveHourClock) -> String {
        let totalMinutes = Int((hour * 60).rounded())
        let hour24 = (totalMinutes / 60) % 24
        let minute = totalMinutes % 60

        guard twelveHour else {
            return String(format: "%02d:%02d", hour24, minute)
        }

        let hour12 = hour24 % 12 == 0 ? 12 : hour24 % 12
        let suffix = hour24 < 12 ? "AM" : "PM"
        if minute == 0 {
            if hour24 == 0 { return "12 AM" }
            if hour24 == 12 { return "noon" }
            return "\(hour12) \(suffix)"
        }
        return String(format: "%d:%02d %@", hour12, minute, suffix)
    }
}
