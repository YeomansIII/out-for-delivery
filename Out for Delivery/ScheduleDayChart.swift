//
//  ScheduleDayChart.swift
//  Out for Delivery
//
//  The day drawn to scale, top to bottom: sleep in one lane, feeds in the other, and
//  the time awake written in the gaps between naps.
//

import SwiftUI

struct ScheduleDayChart: View {
    let schedule: BabySchedule
    let plan: ScheduleProjection
    let onSelectNap: (ScheduleProjection.Nap) -> Void
    let onSelectWake: () -> Void

    @ScaledMetric(relativeTo: .caption) private var pointsPerMinute = 0.74
    @ScaledMetric(relativeTo: .caption) private var gutter = 48.0
    @ScaledMetric(relativeTo: .caption) private var shortestBlock = 25.0
    @ScaledMetric(relativeTo: .caption) private var feedSpacing = 33.0

    private let sleepTint = NewbornEvent.sleep.tint
    private let feedTint = NewbornEvent.feed.tint

    private var clock: ScheduleClock { ScheduleClock(day: schedule.log.day, calendar: .current) }

    private var firstMinute: Int { min(ScheduleConfig.clock(6), schedule.log.wake.map(clock.minute) ?? .max) - 30 }
    private var lastMinute: Int {
        max(ScheduleConfig.clock(22, 30),
            clock.minute(of: plan.dreamFeed?.time ?? plan.bedtime) + 35,
            clock.minute(of: plan.bedtime) + 60)
    }

    private func y(_ minute: Int) -> CGFloat { CGFloat(minute - firstMinute) * pointsPerMinute }
    private func y(_ date: Date) -> CGFloat { y(clock.minute(of: date)) }

    var body: some View {
        GeometryReader { geo in
            let lane = (geo.size.width - gutter) * 0.47
            ZStack(alignment: .topLeading) {
                hours(lane: lane)
                if plan.bedtimeState != .done { nowLine(lane: lane) }
                awakeLabels
                wakeButton
                ForEach(plan.naps, id: \.number) { nap in
                    napBlock(nap, width: lane)
                }
                night(width: geo.size.width - gutter)
                if plan.bedtimeState == .done { nowLine(lane: lane) }
                ForEach(feedMarks) { mark in
                    feedLabel(mark, width: geo.size.width - gutter - lane - 12)
                        .offset(x: gutter + lane + 12, y: mark.y - 7)
                }
            }
        }
        .frame(height: y(lastMinute))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .contain)
    }

    // MARK: Hours

    private func hours(lane: CGFloat) -> some View {
        ForEach(Array(stride(from: ScheduleConfig.clock(6), to: lastMinute, by: 120)), id: \.self) { minute in
            // The current time's own label takes this spot when they are close.
            if abs(minute - clock.minute(of: schedule.now)) > 22 {
                Text(clock.date(atMinute: minute).formatted(.dateTime.hour()))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(height: 14)
                    .offset(y: y(minute) - 7)
            }
            Rectangle()
                .fill(Color(.separator).opacity(0.6))
                .frame(width: lane, height: 0.5)
                .offset(x: gutter, y: y(minute))
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func nowLine(lane: CGFloat) -> some View {
        let minute = clock.minute(of: schedule.now)
        if minute >= firstMinute, minute <= lastMinute {
            Rectangle()
                .fill(.red)
                .frame(width: gutter + lane, height: 2)
                .offset(y: y(minute) - 1)
            Text(schedule.now.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()))
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(.red, in: .rect(cornerRadius: 6))
                .offset(y: y(minute) - 9)
                .accessibilityLabel("Now, \(TimeFormatting.clock(schedule.now))")
        }
    }

    // MARK: Sleep lane

    private func napBlock(_ nap: ScheduleProjection.Nap, width: CGFloat) -> some View {
        let height = max(y(nap.end) - y(nap.start), shortestBlock)
        let hasBegun = nap.state == .done || nap.state == .active
        let isLogged = hasBegun && !nap.isAssumed
        // A running nap shows when it is expected to end, until it runs past that.
        let isRunning = nap.state == .active && isLogged
        let isOverrun = isRunning && nap.end <= schedule.now
        let end = isOverrun ? "now" : shortTime(nap.end)
        let times = "\(shortTime(nap.start))–\(end)"
        let isShort = height < shortestBlock * 1.55
        let layout = isShort ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
        return Button { onSelectNap(nap) } label: {
            layout {
                Text("Nap \(nap.number)").fontWeight(.semibold)
                Text(times).monospacedDigit()
                if height > shortestBlock * 2.4 {
                    Text(TimeFormatting.elapsedShort(TimeInterval(nap.minutes * 60))).monospacedDigit()
                }
            }
            .font(.caption)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(isLogged ? Color.white : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, isShort ? 0 : 5)
            .frame(width: width, height: height, alignment: isShort ? .leading : .topLeading)
            .background {
                let shape = RoundedRectangle(cornerRadius: 10)
                if isLogged {
                    shape.fill(sleepTint)
                } else if hasBegun {
                    shape.fill(Color(.secondarySystemGroupedBackground))
                        .overlay(shape.fill(sleepTint.opacity(0.38)))
                } else {
                    shape.fill(Color(.secondarySystemGroupedBackground))
                        .overlay(shape.fill(sleepTint.opacity(0.14)))
                        .overlay(shape.strokeBorder(sleepTint, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!hasBegun)
        .offset(x: gutter, y: y(nap.start))
        .accessibilityLabel("Nap \(nap.number), \(TimeFormatting.clock(nap.start)) to \(isOverrun ? "now" : TimeFormatting.clock(nap.end))")
        .accessibilityValue(isRunning ? "Asleep now" : isLogged ? "Logged" : hasBegun ? "Assumed" : "Planned")
        .accessibilityHint(hasBegun ? "Edits this nap" : "")
    }

    private func night(width: CGFloat) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14)
        return Text(plan.bedtimeState == .done && !schedule.log.nightIsAssumed
                    ? "Asleep since \(shortTime(plan.bedtime))"
                    : "Bedtime \(shortTime(plan.bedtime))")
            .font(.caption.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(width: width, height: y(lastMinute) - y(plan.bedtime), alignment: .topLeading)
            // The tint sits on a solid fill so the hour lines do not show through it.
            .background(shape.fill(sleepTint.opacity(0.24)))
            .background(shape.fill(Color(.secondarySystemGroupedBackground)))
            .offset(x: gutter, y: y(plan.bedtime))
    }

    /// When the day began. Tapping it corrects the time.
    @ViewBuilder
    private var wakeButton: some View {
        if let wake = schedule.log.wake {
            Button(action: onSelectWake) {
                Text("Woke \(shortTime(wake))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(sleepTint)
                    .padding(.horizontal, 5)
                    .background(Color(.secondarySystemGroupedBackground))
                    .frame(height: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .offset(x: gutter + 5, y: y(wake) - 16)
            .accessibilityLabel("Woke at \(TimeFormatting.clock(wake))")
            .accessibilityHint("Edits the wake time")
        }
    }

    /// How long the baby is awake between sleeps, in the gaps that have room for it.
    private var awakeLabels: some View {
        let starts = [schedule.log.wake].compactMap(\.self) + plan.naps.map(\.end)
        let ends = plan.naps.map(\.start) + [plan.bedtime]
        return ForEach(Array(zip(starts, ends).enumerated()), id: \.offset) { _, gap in
            if y(gap.1) - y(gap.0) > 30 {
                Text("awake \(TimeFormatting.elapsedShort(gap.1.timeIntervalSince(gap.0)))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .frame(height: 14)
                    .background(Color(.secondarySystemGroupedBackground))
                    .offset(x: gutter + 5, y: (y(gap.0) + y(gap.1)) / 2 - 7)
            }
        }
    }

    // MARK: Feed lane

    private struct FeedMark: Identifiable {
        let id: Int
        let title: String
        let detail: String
        let isLogged: Bool
        var y: CGFloat
    }

    /// Feeds with their positions, nudged down where two would overlap.
    private var feedMarks: [FeedMark] {
        var marks: [FeedMark] = []
        func add(_ title: String, _ detail: String, at date: Date, isLogged: Bool) {
            guard clock.minute(of: date) >= firstMinute else { return }
            let spot = max(y(date), (marks.last?.y ?? -.infinity) + feedSpacing)
            marks.append(FeedMark(id: marks.count, title: title, detail: detail, isLogged: isLogged, y: spot))
        }
        var events: [(date: Date, title: String, amount: Double?, isLogged: Bool)] = plan.feeds.map { feed in
            (feed.time, feed.role == .optional ? "If hungry" : BabySchedule.title(of: feed), feed.amountML, feed.state == .done)
        }
        if let dream = plan.dreamFeed {
            events.append((dream.time, "Dream feed", dream.suggestedML, false))
        }
        for event in events.sorted(by: { $0.date < $1.date }) {
            let amount = event.amount.map { " · \(schedule.volume($0))" } ?? ""
            add(event.title, shortTime(event.date) + amount, at: event.date, isLogged: event.isLogged)
        }
        return marks
    }

    private func feedLabel(_ mark: FeedMark, width: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Circle()
                .strokeBorder(feedTint, lineWidth: 2)
                .background(Circle().fill(mark.isLogged ? feedTint : .clear))
                .frame(width: 11, height: 11)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 0) {
                Text(mark.title).fontWeight(.semibold)
                Text(mark.detail).monospacedDigit()
            }
            .font(.caption)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
        .frame(width: max(width, 0), alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(mark.isLogged ? "Logged" : "Planned")
    }

    /// "4:30", without AM or PM, which the hour labels already give.
    private func shortTime(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
    }
}
