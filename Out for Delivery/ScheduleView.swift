//
//  ScheduleView.swift
//  Out for Delivery
//
//  The Schedule tab: the whole day drawn to scale, with naps on the left and feeds on
//  the right. Solid is logged, half-tone is assumed, outlined is planned. It informs
//  and never alerts.
//

import SwiftUI
import CoreData

struct ScheduleView: View {
    @ObservedObject var baby: Baby
    @FetchRequest private var sleeps: FetchedResults<Sleep>
    @FetchRequest private var feeds: FetchedResults<Feed>
    @State private var sheet: ScheduleSheet?

    private enum ScheduleSheet: Identifiable {
        case correct(ScheduleEditView.Target, BabySchedule)
        case addNap
        case editSleep(Sleep)
        var id: String {
            switch self {
            case .correct(let target, _): "correct\(target.id)"
            case .addNap: "addNap"
            case .editSleep(let sleep): sleep.id.uuidString
            }
        }
    }

    init(baby: Baby) {
        _baby = ObservedObject(wrappedValue: baby)
        let predicate = NSPredicate(format: "babyID == %@", baby.id as CVarArg)
        _sleeps = FetchRequest(sortDescriptors: [NSSortDescriptor(key: "startDate", ascending: false)], predicate: predicate)
        _feeds = FetchRequest(sortDescriptors: [NSSortDescriptor(key: "timestamp", ascending: false)], predicate: predicate)
    }

    var body: some View {
        Group {
            if baby.showsSchedule {
                TimelineView(.everyMinute) { context in
                    // A sleep logged seconds ago must not count as the future.
                    content(BabySchedule(baby: baby, sleeps: sleeps, feeds: feeds, at: max(context.date, Date())))
                }
            } else {
                offState
            }
        }
        .navigationTitle("Today")
        .background(Color(.systemGroupedBackground))
        .sheet(item: $sheet) { which in
            switch which {
            case .correct(let target, let schedule):
                ScheduleEditView(baby: baby, schedule: schedule, target: target)
            case .addNap:
                EditSleepView { draft in
                    SleepService.shared.addSleep(for: baby.id, startDate: draft.startDate, endDate: draft.endDate, note: draft.note)
                }
            case .editSleep(let sleep):
                EditSleepView(editing: sleep) { draft in
                    SleepService.shared.update(sleep, startDate: draft.startDate, endDate: draft.endDate, note: draft.note)
                }
            }
        }
    }

    private var offState: some View {
        ContentUnavailableView {
            Label("Plan the day", systemImage: "calendar.day.timeline.left")
        } description: {
            Text("See when naps, feeds, and bedtime are likely, based on what you log. The starting numbers suit a baby around 6 months old.")
        } actions: {
            Button("Turn on \(baby.name)’s schedule") {
                baby.scheduleSettings.isOn = true
                try? baby.managedObjectContext?.save()
            }
            .buttonStyle(.borderedProminent)
            .tint(NewbornEvent.sleep.tint)
        }
    }

    private func content(_ schedule: BabySchedule) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                switch schedule.phase {
                case .planned(let plan):
                    if let nap = schedule.assumedActiveNap {
                        card {
                            VStack(alignment: .leading, spacing: 12) {
                                if let choice = schedule.napChoice {
                                    NapChoiceRows(choice: choice)
                                } else if let reason = schedule.reason {
                                    Text(reason).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                                }
                                AssumedNapButtons(baby: baby, schedule: schedule, nap: nap)
                            }
                        }
                    } else if schedule.activeNap != nil, let choice = schedule.napChoice {
                        card { NapChoiceRows(choice: choice) }
                    } else if let reason = schedule.reason {
                        card {
                            Text(reason).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    card {
                        ScheduleDayChart(schedule: schedule, plan: plan,
                                         onSelectNap: { edit($0, in: schedule) },
                                         onSelectWake: { sheet = .correct(.wake, schedule) })
                    }
                    sleepButton
                    card { summary(schedule, plan) }
                case .asleepForNight, .awaitingFirstFeed:
                    ScheduleNextCard(baby: baby, schedule: schedule, onOpen: {},
                                     onEditWake: { sheet = .correct(.wake, schedule) })
                    sleepButton
                }
                Button("Add a nap", systemImage: "plus") { sheet = .addNap }
                    .font(.subheadline)
                    .padding(.vertical, 6)
                Text("Naps you don’t log are assumed to go to plan. Tap one, or the wake time, to correct it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text("Planned times are estimates from what you log and your settings in Preferences. They are not medical advice.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    private var sleepButton: some View {
        SleepToggleButton(babyID: baby.id, openSleep: sleeps.first { $0.isInProgress })
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
    }

    /// Opens an assumed nap to correct it, or the sleep a logged nap came from.
    private func edit(_ nap: ScheduleProjection.Nap, in schedule: BabySchedule) {
        if nap.isAssumed {
            sheet = .correct(.nap(nap), schedule)
            return
        }
        guard let sleep = sleeps.first(where: { abs($0.startDate.timeIntervalSince(nap.start)) < 60 }) else { return }
        sheet = .editSleep(sleep)
    }

    // MARK: Totals

    private func summary(_ schedule: BabySchedule, _ plan: ScheduleProjection) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            let isFinal = plan.naps.allSatisfy { $0.state == .done }
            total("Day sleep", "\(length(plan.daySleepMinutes))\(isFinal ? "" : " planned"), limit \(length(schedule.daySleepCapMinutes))")
            if let target = schedule.intakeTarget {
                total("Bottles", "\(schedule.volume(schedule.intakeTodayML)) so far, target \(schedule.volume(target.minML)) to \(schedule.volume(target.maxML))")
            }
            if schedule.canSkipLastNap {
                Button("Skip Nap 3 today") { setSkipsLastNap(true, schedule) }
            } else if schedule.log.skipsLastNap, schedule.log.nightStart == nil {
                Button("Bring Nap 3 back") { setSkipsLastNap(false, schedule) }
            }
        }
        .font(.subheadline)
    }

    private func total(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).fontWeight(.semibold)
            Spacer()
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func length(_ minutes: Int) -> String { TimeFormatting.elapsedShort(TimeInterval(minutes * 60)) }

    private func setSkipsLastNap(_ skips: Bool, _ schedule: BabySchedule) {
        withAnimation(.snappy) {
            baby.updateScheduleDay(schedule.log.day) { $0.skipsLastNap = skips }
        }
    }
}

// MARK: - Sleep / Awake button

/// The one-tap Sleep/Awake toggle. It reads "Sleep" while awake and "Awake", with a live
/// "asleep for" line, while a sleep is open. One tap logs instantly.
struct SleepToggleButton: View {
    let babyID: UUID
    let openSleep: Sleep?

    var body: some View {
        Button {
            if openSleep != nil {
                SleepService.shared.endSleep(for: babyID)
            } else {
                SleepService.shared.startSleep(for: babyID)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: openSleep != nil ? "sun.max.fill" : "moon.zzz.fill")
                    .font(.title2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(openSleep != nil ? "Awake" : "Sleep")
                        .font(.headline)
                    if let openSleep {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text("Asleep for \(TimeFormatting.elapsedShort(context.date.timeIntervalSince(openSleep.startDate)))")
                                .font(.caption)
                                .opacity(0.9)
                        }
                    }
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
        }
        .buttonStyle(.glassProminent)
        .tint(NewbornEvent.sleep.tint)
        .accessibilityHint(openSleep != nil ? "Logs that the baby woke up" : "Logs that the baby fell asleep")
    }
}
