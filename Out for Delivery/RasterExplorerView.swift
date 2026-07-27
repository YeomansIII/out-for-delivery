//
//  RasterExplorerView.swift
//  Out for Delivery
//
//  The full-screen, interactive raster. Pinch to zoom, drag to pan, tap a mark to see
//  what it was — the same feel as a map, because the mental model is the same: a big
//  field of data you move around in.
//
//  It gets its own screen for a concrete reason. Gestures on a chart embedded in a
//  scrolling page fight that page's scroll: a drag either pans the chart or scrolls the
//  list, and whichever wins, the other feels broken. Here the chart owns every gesture
//  and there is nothing to compete with.
//
//  Zoom and pan only change *what you're looking at* — never what the model concludes.
//  The projection and the adaptive reminder keep using their own recency-weighted
//  window regardless of how far back you scroll here.
//

import SwiftUI

struct RasterExplorerView: View {
    let layers: [RasterLayer]
    /// Row 0 — today, so the newest row is the top one.
    let anchorDay: Date
    let now: Date
    /// Full extent of history, in `dayOffset` units: `-59...0` for two months of logs.
    let dayRange: ClosedRange<Double>
    var calendar: Calendar = .current

    // MARK: Limits

    /// Tightest and widest clock-time windows. Half an hour across a phone is enough to
    /// separate feeds a few minutes apart; a whole day is the natural maximum.
    private static let hourSpanRange: ClosedRange<Double> = 0.5...24
    /// Never fewer than two rows — a single row alone loses the day-to-day comparison
    /// that is the whole point of a raster.
    private static let minimumDaySpan: Double = 1
    /// How many days to show on opening. Enough to read a pattern, few enough that rows
    /// are comfortably thick.
    private static let initialDaySpan: Double = 9

    // MARK: State

    @State private var xDomain: ClosedRange<Double> = 0...24
    @State private var yDomain: ClosedRange<Double> = -9...0
    @State private var hiddenLayerIDs: Set<String> = []
    @State private var selected: RasterEvent?
    @State private var hasInteracted = false
    @State private var gesture = GestureSession()

    /// Everything in flight for the current pinch/drag.
    ///
    /// Zoom and pan can run at once (two fingers moving *and* spreading), so both are
    /// accumulated here and applied together from one captured base. Applying them
    /// independently would mean each overwrote the other's result.
    private struct GestureSession {
        var baseX: ClosedRange<Double>?
        var baseY: ClosedRange<Double>?
        var anchor: (hour: Double, day: Double)?
        var magnification: Double = 1
        var panX: Double = 0
        var panY: Double = 0
        /// Values at the moment the base was captured. Subtracting them means a gesture
        /// that re-captures mid-flight — lifting one finger of a pinch while the other
        /// keeps moving — continues smoothly instead of jumping.
        var magnificationOrigin: Double = 1
        var panOriginX: Double = 0
        var panOriginY: Double = 0

        var isActive: Bool { baseX != nil }

        mutating func end() { self = GestureSession() }
    }

    private var visibleLayers: [RasterLayer] {
        layers.filter { !hiddenLayerIDs.contains($0.id) }
    }

    // MARK: Body

    var body: some View {
        VStack(spacing: 0) {
            RasterChart(
                layers: visibleLayers,
                anchorDay: anchorDay,
                now: now,
                xDomain: xDomain,
                yDomain: yDomain,
                selectedEventID: selected?.id,
                calendar: calendar,
                onInteraction: handle
            )
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .accessibilityIdentifier("RasterChart")

            footer
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Raster")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Reset", systemImage: "arrow.counterclockwise") { reset() }
                    .disabled(isAtDefaultView)
            }
        }
        .onAppear(perform: setInitialDomains)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if layers.count > 1 { layerToggles }
            selectionCard
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 90)   // clears the floating tab bar
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemGroupedBackground))
    }

    private var layerToggles: some View {
        HStack(spacing: 10) {
            ForEach(layers) { layer in
                let isOn = !hiddenLayerIDs.contains(layer.id)
                Button {
                    if isOn { hiddenLayerIDs.insert(layer.id) } else { hiddenLayerIDs.remove(layer.id) }
                    if let selected, selected.kind == layer.kind, isOn { self.selected = nil }
                } label: {
                    Label(layer.label, systemImage: layer.kind.symbolName)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            layer.kind.tint.opacity(isOn ? 0.18 : 0.06),
                            in: .capsule
                        )
                        .foregroundStyle(isOn ? layer.kind.tint : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? [.isSelected] : [])
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var selectionCard: some View {
        if let selected {
            VStack(alignment: .leading, spacing: 4) {
                Label(selectedTimeRange(selected), systemImage: selected.kind.symbolName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected.kind.tint)
                Text(selected.detail)
                    .font(.subheadline)
                if let gap = gapBefore(selected) {
                    Text("\(TimeFormatting.elapsedShort(gap)) since the previous \(selected.kind.title.lowercased())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        } else {
            // Sits below the chart rather than over it — as an overlay it covered the
            // newest row, which is the one most likely to be looked at first.
            Text(hasInteracted ? "Tap a mark for details." : "Pinch to zoom · drag to pan · tap a mark")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(height: 44, alignment: .top)
        }
    }

    private func selectedTimeRange(_ event: RasterEvent) -> String {
        let day = event.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        switch event.span {
        case .point:
            return "\(day) · \(TimeFormatting.clock(event.start))"
        case .range(let end):
            return "\(day) · \(TimeFormatting.clock(event.start))–\(TimeFormatting.clock(end))"
        case .ongoing:
            return "\(day) · \(TimeFormatting.clock(event.start))–now"
        }
    }

    /// Time since the previous event *of the same kind* — the same "since last feed"
    /// reading the timeline gives, for the mark you just tapped.
    private func gapBefore(_ event: RasterEvent) -> TimeInterval? {
        guard let layer = layers.first(where: { $0.kind == event.kind }) else { return nil }
        let previous = layer.events
            .filter { $0.start < event.start }
            .max(by: { $0.start < $1.start })
        return previous.map { event.start.timeIntervalSince($0.start) }
    }

    // MARK: Interaction

    private func handle(_ interaction: RasterInteraction) {
        switch interaction {
        case .zoom(let magnification, let anchorHour, let anchorDay):
            captureBase(magnification: magnification)
            gesture.anchor = (anchorHour, anchorDay)
            gesture.magnification = magnification / max(0.01, gesture.magnificationOrigin)
            applyGesture()

        case .pan(let fractionX, let fractionY):
            captureBase(panX: fractionX, panY: fractionY)
            gesture.panX = fractionX - gesture.panOriginX
            gesture.panY = fractionY - gesture.panOriginY
            applyGesture()

        case .ended:
            gesture.end()

        case .tap(let hour, let dayOffset):
            select(hour: hour, dayOffset: dayOffset)
        }
    }

    private func captureBase(magnification: Double = 1, panX: Double = 0, panY: Double = 0) {
        guard !gesture.isActive else { return }
        gesture.baseX = xDomain
        gesture.baseY = yDomain
        gesture.magnificationOrigin = magnification
        gesture.panOriginX = panX
        gesture.panOriginY = panY
        if !hasInteracted { hasInteracted = true }
    }

    private func applyGesture() {
        guard let baseX = gesture.baseX, let baseY = gesture.baseY else { return }
        var x = baseX
        var y = baseY

        if let anchor = gesture.anchor, gesture.magnification != 1 {
            x = scaled(x, about: anchor.hour, by: gesture.magnification)
            y = scaled(y, about: anchor.day, by: gesture.magnification)
        }
        if gesture.panX != 0 || gesture.panY != 0 {
            // Content follows the finger: dragging right reveals earlier hours,
            // dragging down reveals more recent days (which sit above).
            let dx = -gesture.panX * (x.upperBound - x.lowerBound)
            let dy = gesture.panY * (y.upperBound - y.lowerBound)
            x = (x.lowerBound + dx)...(x.upperBound + dx)
            y = (y.lowerBound + dy)...(y.upperBound + dy)
        }

        xDomain = clampHours(x)
        yDomain = clampDays(y)
    }

    /// Zoom a domain about a fixed point, so whatever is under the fingers stays there.
    private func scaled(_ domain: ClosedRange<Double>, about anchor: Double, by scale: Double) -> ClosedRange<Double> {
        let safeScale = max(0.05, scale)
        let lower = anchor - (anchor - domain.lowerBound) / safeScale
        let upper = anchor + (domain.upperBound - anchor) / safeScale
        return lower <= upper ? lower...upper : domain
    }

    private func clampHours(_ domain: ClosedRange<Double>) -> ClosedRange<Double> {
        let span = min(max(domain.upperBound - domain.lowerBound, Self.hourSpanRange.lowerBound), Self.hourSpanRange.upperBound)
        let centre = (domain.lowerBound + domain.upperBound) / 2
        let lower = min(max(centre - span / 2, 0), 24 - span)
        return lower...(lower + span)
    }

    private func clampDays(_ domain: ClosedRange<Double>) -> ClosedRange<Double> {
        let available = max(Self.minimumDaySpan, dayRange.upperBound - dayRange.lowerBound)
        let span = min(max(domain.upperBound - domain.lowerBound, Self.minimumDaySpan), available)
        let centre = (domain.lowerBound + domain.upperBound) / 2
        let lower = min(max(centre - span / 2, dayRange.lowerBound), dayRange.upperBound - span)
        return lower...(lower + span)
    }

    // MARK: Selection

    private func select(hour: Double, dayOffset: Double) {
        hasInteracted = true
        // Tolerance follows the zoom so the target stays roughly finger-sized on screen
        // however far in or out you are.
        let tolerance = (xDomain.upperBound - xDomain.lowerBound) * 0.05
        var best: (event: RasterEvent, distance: Double)?

        for layer in visibleLayers {
            for segment in layer.segments where abs(segment.dayOffset - dayOffset) < 0.5 {
                let distance: Double
                if let endHour = segment.endHour {
                    if hour < segment.startHour {
                        distance = segment.startHour - hour
                    } else if hour > endHour {
                        distance = hour - endHour
                    } else {
                        distance = 0
                    }
                } else {
                    distance = abs(segment.startHour - hour)
                }
                guard distance <= tolerance else { continue }
                guard best == nil || distance < best!.distance else { continue }
                if let event = layer.eventsByID[segment.eventID] {
                    best = (event, distance)
                }
            }
        }

        withAnimation(.snappy(duration: 0.18)) { selected = best?.event }
    }

    // MARK: View state

    private var defaultDayDomain: ClosedRange<Double> {
        clampDays((dayRange.upperBound - Self.initialDaySpan)...dayRange.upperBound)
    }

    private var isAtDefaultView: Bool {
        let target = defaultDayDomain
        return abs(xDomain.lowerBound) < 0.01 && abs(xDomain.upperBound - 24) < 0.01
            && abs(yDomain.lowerBound - target.lowerBound) < 0.01
            && abs(yDomain.upperBound - target.upperBound) < 0.01
    }

    private func setInitialDomains() {
        // Only on first appearance — coming back from a pushed screen shouldn't throw
        // away where the caregiver had scrolled to.
        guard !hasInteracted else { return }
        xDomain = 0...24
        yDomain = defaultDayDomain
    }

    private func reset() {
        withAnimation(.snappy) {
            xDomain = 0...24
            yDomain = defaultDayDomain
            selected = nil
        }
    }
}
