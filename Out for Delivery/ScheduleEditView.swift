//
//  ScheduleEditView.swift
//  Out for Delivery
//
//  Corrects one thing the schedule got wrong: a nap that did not go to plan, or the wake
//  time. Everything else stays assumed. A corrected nap is saved as an ordinary sleep
//  record, so it also shows in the Timeline.
//

import SwiftUI

struct ScheduleEditView: View {
    enum Target: Identifiable {
        case wake
        case nap(ScheduleProjection.Nap)

        var id: Int {
            switch self {
            case .wake: 0
            case .nap(let nap): nap.number
            }
        }
    }

    enum Problem: Equatable {
        case endsBeforeStart, inTheFuture, beforeWake, overlaps

        var message: String {
            switch self {
            case .endsBeforeStart: "A nap has to end after it starts."
            case .inTheFuture: "That time is still in the future."
            case .beforeWake: "The nap starts before the wake time."
            case .overlaps: "That overlaps another logged nap."
            }
        }
    }

    @ObservedObject var baby: Baby
    let schedule: BabySchedule
    let target: Target
    @Environment(\.dismiss) private var dismiss

    /// The wake time, or when the nap began.
    @State private var start: Date
    @State private var end: Date
    @State private var isStillAsleep: Bool

    init(baby: Baby, schedule: BabySchedule, target: Target) {
        _baby = ObservedObject(wrappedValue: baby)
        self.schedule = schedule
        self.target = target
        let now = schedule.now
        switch target {
        case .wake:
            let usual = ScheduleClock(day: schedule.log.day, calendar: .current)
                .date(atMinute: baby.scheduleSettings.config.usualWake)
            _start = State(initialValue: schedule.log.wake ?? min(usual, now))
            _end = State(initialValue: now)
            _isStillAsleep = State(initialValue: false)
        case .nap(let nap):
            _start = State(initialValue: nap.start)
            _end = State(initialValue: min(nap.end, now))
            _isStillAsleep = State(initialValue: nap.state == .active)
        }
    }

    private var range: ClosedRange<Date> { schedule.log.day...max(schedule.now, schedule.log.day) }

    var body: some View {
        NavigationStack {
            Form {
                switch target {
                case .wake: wakeFields
                case .nap(let nap): napFields(nap)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .fontWeight(.semibold)
                        .disabled(problem != nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var wakeFields: some View {
        Section {
            DatePicker("Woke up at", selection: $start, in: range, displayedComponents: .hourAndMinute)
        } footer: {
            Text("Usually taken from the first morning feed. Changing it moves any nap you haven’t logged.")
        }
        .navigationTitle("Morning Wake")
    }

    @ViewBuilder
    private func napFields(_ nap: ScheduleProjection.Nap) -> some View {
        Section {
            DatePicker("Fell asleep", selection: $start, in: range, displayedComponents: .hourAndMinute)
            if nap.state == .active {
                Toggle("Still asleep", isOn: $isStillAsleep.animation(.snappy))
            }
            if !isStillAsleep {
                DatePicker("Woke", selection: $end, in: range, displayedComponents: .hourAndMinute)
            }
        } footer: {
            if let problem {
                Text(problem.message).foregroundStyle(.red)
            } else {
                Text("The rest of the day adjusts to match.")
            }
        }
        .navigationTitle("Nap \(nap.number)")

        Section {
            Button("This nap didn’t happen", role: .destructive) {
                baby.removeAssumedNap(nap, from: schedule)
                dismiss()
            }
        }
    }

    private var problem: Problem? {
        guard case .nap = target else { return nil }
        return Self.problem(start: start, end: isStillAsleep ? nil : end, wake: schedule.log.wake,
                            logged: schedule.log.naps.filter { !$0.isAssumed }, now: schedule.now)
    }

    /// The first thing wrong with the entered times, or nil when they can be saved. `end`
    /// is nil while the baby is still asleep.
    static func problem(start: Date, end: Date?, wake: Date?, logged: [SleepSpan], now: Date) -> Problem? {
        if start > now || end.map({ $0 > now }) == true { return .inTheFuture }
        if let end, end <= start { return .endsBeforeStart }
        if let wake, start < wake { return .beforeWake }
        let overlaps = logged.contains { $0.start < end ?? .distantFuture && $0.end ?? .distantFuture > start }
        return overlaps ? .overlaps : nil
    }

    private func save() {
        switch target {
        case .wake:
            baby.updateScheduleDay(schedule.log.day) { $0.wake = start }
        case .nap(let nap):
            baby.logAssumedNap(nap, start: start, end: isStillAsleep ? nil : end, in: schedule)
        }
        dismiss()
    }
}

// MARK: - Corrections

extension Baby {
    /// Saves what really happened in place of an assumed nap.
    func logAssumedNap(_ nap: ScheduleProjection.Nap, start: Date, end: Date?, in schedule: BabySchedule) {
        SleepService.shared.addSleep(for: id, startDate: start, endDate: end)
        // Without this a nap moved much later would leave the assumed one in its old place.
        if start > nap.start {
            updateScheduleDay(schedule.log.day) { $0.awake.append(AwakeSpan(start: nap.start, end: start)) }
        }
    }

    /// The baby has not fallen asleep yet, so the nap moves a little later.
    func delayAssumedNap(_ nap: ScheduleProjection.Nap, in schedule: BabySchedule) {
        let later = ScheduleClock(day: schedule.log.day, calendar: .current)
            .settled(after: schedule.now, config: scheduleSettings.config)
        updateScheduleDay(schedule.log.day) { $0.awake.append(AwakeSpan(start: nap.start, end: later)) }
    }

    /// The baby woke before the plan expected.
    func endAssumedNap(_ nap: ScheduleProjection.Nap, in schedule: BabySchedule) {
        // Barely begun: the baby never really slept.
        guard schedule.now.timeIntervalSince(nap.start) >= 5 * 60 else { return delayAssumedNap(nap, in: schedule) }
        logAssumedNap(nap, start: nap.start, end: schedule.now, in: schedule)
    }

    /// The baby did not sleep at all in the nap's time.
    func removeAssumedNap(_ nap: ScheduleProjection.Nap, from schedule: BabySchedule) {
        let naps = scheduleSettings.config.naps
        if nap.number <= naps.count, naps[nap.number - 1].isOptional {
            updateScheduleDay(schedule.log.day) { $0.skipsLastNap = true }
        } else if let next = schedule.log.naps.first(where: { $0.start > nap.start }) {
            // Later naps already happened. Keep them where they are.
            updateScheduleDay(schedule.log.day) { $0.awake.append(AwakeSpan(start: nap.start, end: next.start)) }
        } else if schedule.log.nightStart != nil {
            updateScheduleDay(schedule.log.day) { $0.awake.append(AwakeSpan(start: nap.start, end: nap.end)) }
        } else {
            delayAssumedNap(nap, in: schedule)
        }
    }
}
