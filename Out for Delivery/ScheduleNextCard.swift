//
//  ScheduleNextCard.swift
//  Out for Delivery
//
//  The "Next up" card on Home: what comes next, the day at a glance, and why today's
//  plan changed. Tapping it opens the Schedule tab. It informs and never alerts.
//

import SwiftUI

struct ScheduleNextCard: View {
    @ObservedObject var baby: Baby
    let schedule: BabySchedule
    let onOpen: () -> Void
    let onEditWake: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch schedule.phase {
            case .planned(let plan):
                Button(action: onOpen) {
                    VStack(alignment: .leading, spacing: 12) {
                        headline(plan)
                        ScheduleStrip(schedule: schedule, plan: plan)
                        details
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the schedule")
                if let nap = schedule.assumedActiveNap {
                    AssumedNapButtons(baby: baby, schedule: schedule, nap: nap)
                }
            case .asleepForNight(let since):
                row(kind: .sleep, title: "Asleep for the night",
                    detail: "Since \(TimeFormatting.clock(since)). The plan starts when \(schedule.babyName) wakes.")
            case .awaitingFirstFeed:
                row(kind: .sleep, title: "Today’s plan starts with the first feed",
                    detail: "Log it as usual, or set when \(schedule.babyName) woke up.")
                Button("Set wake time", action: onEditWake)
                    .buttonStyle(.bordered)
                    .tint(NewbornEvent.sleep.tint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
    }

    // MARK: Headline

    @ViewBuilder
    private func headline(_ plan: ScheduleProjection) -> some View {
        if let nap = schedule.assumedActiveNap {
            row(kind: .sleep, title: "Nap \(nap.number)", detail: "Going by the plan",
                time: TimeFormatting.clock(nap.end),
                wait: "up in \(TimeFormatting.elapsedShort(nap.end.timeIntervalSince(schedule.now)))")
        } else if let nap = schedule.activeNap {
            row(kind: .sleep,
                title: "Nap \(nap.number), asleep \(TimeFormatting.elapsedShort(schedule.now.timeIntervalSince(nap.start)))",
                detail: plan.wakeBy.map { "The plan has \(schedule.babyName) up around \(TimeFormatting.clock($0))" })
        } else if let next = schedule.upcoming.first {
            row(kind: next.kind, title: next.title, detail: next.detail,
                time: TimeFormatting.clock(next.time),
                wait: next.isDue ? "now" : "in \(TimeFormatting.elapsedShort(next.time.timeIntervalSince(schedule.now)))")
        } else {
            row(kind: .sleep, title: "Nothing left today", detail: "The plan starts again in the morning.")
        }
    }

    private func row(kind: NewbornEvent, title: String, detail: String?, time: String? = nil, wait: String? = nil) -> some View {
        HStack(spacing: 11) {
            Image(systemName: kind.symbolName)
                .font(.subheadline)
                .frame(width: 30, height: 30)
                .background(kind.tint.opacity(0.18), in: .rect(cornerRadius: 9))
                .foregroundStyle(kind.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if let time {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(time).font(.title3.weight(.semibold).monospacedDigit())
                    if let wait {
                        Text(wait).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: What follows

    @ViewBuilder
    private var details: some View {
        if schedule.activeNap != nil, let choice = schedule.napChoice {
            Divider()
            NapChoiceRows(choice: choice)
        } else {
            let later = schedule.upcoming.dropFirst(schedule.activeNap == nil ? 1 : 0).prefix(3)
            if !later.isEmpty {
                Divider()
                VStack(spacing: 7) {
                    ForEach(later) { event in
                        HStack {
                            Text(event.title)
                            Spacer()
                            Text(TimeFormatting.clock(event.time)).monospacedDigit()
                        }
                        .font(.subheadline)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if let reason = schedule.reason {
                Divider()
                Text(reason)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// What the evening looks like if a running nap ends soon, and if it does not.
struct NapChoiceRows: View {
    let choice: NapChoice

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("Up by \(TimeFormatting.clock(choice.keepsLastNapUntil))",
                "Nap 3 still fits, bedtime around \(TimeFormatting.clock(choice.bedtimeWithLastNap))")
            row("Up later", "No Nap 3, bedtime around \(TimeFormatting.clock(choice.bedtimeWithoutLastNap))")
        }
        .font(.footnote.monospacedDigit())
    }

    private func row(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).fontWeight(.semibold).frame(width: 108, alignment: .leading)
            Text(detail).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One-tap corrections while an assumed nap is running. Leaving them alone keeps the plan.
struct AssumedNapButtons: View {
    @ObservedObject var baby: Baby
    let schedule: BabySchedule
    let nap: ScheduleProjection.Nap

    var body: some View {
        HStack(spacing: 10) {
            button("Not asleep yet") { baby.delayAssumedNap(nap, in: schedule) }
            button("Already awake") { baby.endAssumedNap(nap, in: schedule) }
        }
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy) { action() } } label: {
            Text(title).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(NewbornEvent.sleep.tint)
    }
}

// MARK: - Day strip

/// The whole day on one line: solid is logged, half-tone is assumed, pale is planned.
private struct ScheduleStrip: View {
    let schedule: BabySchedule
    let plan: ScheduleProjection

    private let sleepTint = NewbornEvent.sleep.tint
    private let feedTint = NewbornEvent.feed.tint

    var body: some View {
        let clock = ScheduleClock(day: schedule.log.day, calendar: .current)
        VStack(spacing: 4) {
            GeometryReader { geo in
                let x = { (date: Date) -> CGFloat in
                    let minute = Double(clock.minute(of: date) - ScheduleConfig.clock(6))
                    return geo.size.width * min(max(minute / Double(ScheduleConfig.clock(16, 30)), 0), 1)
                }
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemFill))
                    ForEach(plan.naps, id: \.number) { nap in
                        block(from: x(nap.start), to: x(nap.end), strength: nap.state == .done ? strength(nap.isAssumed) : 0.3)
                        if nap.state == .active {
                            block(from: x(nap.start), to: x(schedule.now), strength: strength(nap.isAssumed))
                        }
                    }
                    block(from: x(plan.bedtime), to: geo.size.width,
                          strength: plan.bedtimeState == .done ? strength(schedule.log.nightIsAssumed) : 0.3)
                    ForEach(Array(plan.feeds.enumerated()), id: \.offset) { _, feed in
                        dot(at: x(feed.time), isLogged: feed.state == .done)
                    }
                    if let dream = plan.dreamFeed {
                        dot(at: x(dream.time), isLogged: false)
                    }
                }
                .frame(height: geo.size.height)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.primary)
                        .frame(width: 2, height: geo.size.height + 8)
                        .offset(x: x(schedule.now) - 1)
                }
            }
            .frame(height: 26)
            .padding(.vertical, 4)
            HStack {
                ForEach([6, 14, 22], id: \.self) { hour in
                    if hour > 6 { Spacer() }
                    Text(clock.date(atMinute: ScheduleConfig.clock(hour)).formatted(.dateTime.hour()))
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }

    private func strength(_ isAssumed: Bool) -> Double { isAssumed ? 0.6 : 1 }

    private func block(from start: CGFloat, to end: CGFloat, strength: Double) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(sleepTint.opacity(strength))
            .frame(width: max(end - start, 3))
            .offset(x: start)
    }

    private func dot(at x: CGFloat, isLogged: Bool) -> some View {
        Circle()
            .fill(isLogged ? feedTint : Color(.secondarySystemGroupedBackground))
            .stroke(isLogged ? Color(.secondarySystemGroupedBackground) : feedTint, lineWidth: 2)
            .frame(width: 9, height: 9)
            .offset(x: x - 4.5)
    }
}
