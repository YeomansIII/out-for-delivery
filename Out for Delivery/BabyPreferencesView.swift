//
//  BabyPreferencesView.swift
//  Out for Delivery
//
//  Per-baby preferences screen (Epic 16, story 16.8): choose which quick actions the
//  Home screen shows (16.11), and edit the quick-select presets and entry defaults a
//  baby uses when logging bottle feeds and pump sessions. Values are convenience only
//  — they speed up entry and never change what a saved record means. Clearing a preset
//  group reverts it to the seeded, unit-derived defaults.
//
//  Volumes are entered/displayed in the app-wide preferred unit (ml or oz) and stored
//  canonically as milliliters (see BabyPreferences); durations are whole minutes.
//

import SwiftUI
import CoreData

struct BabyPreferencesView: View {
    @ObservedObject var baby: Baby
    @Environment(\.managedObjectContext) private var moc
    @Environment(\.dismiss) private var dismiss
    @State private var appState = AppState.shared

    // Editable working copies; committed to the baby on Save.
    @State private var defaultFeedKind: FeedKind
    @State private var defaultBottleVolumeML: Double
    @State private var defaultBottleContent: BottleContent?
    @State private var bottleVolumesML: [Double]
    @State private var pumpVolumesML: [Double]
    @State private var pumpDurations: [Int]
    @State private var hiddenQuickActions: Set<QuickAction>
    @State private var intakeTargetOn: Bool
    @State private var intakeMinML: Double
    @State private var intakeMaxML: Double
    @State private var showsSchedule: Bool
    @State private var schedule: ScheduleSettings

    private var unit: VolumeUnit { appState.volumeUnit }

    /// Step for the daily-target steppers: ½ oz, or 10 ml.
    private var intakeStepML: Double { unit == .ounces ? unit.toMilliliters(0.5) : 10 }

    /// Upper bound for the daily-target steppers (about 50 oz).
    private static let intakeLimitML: Double = 1500

    /// Volume step in canonical ml, sized to the entry unit (5 ml, or ~½ oz) — matches
    /// the feed / pump editors.
    private var stepML: Double { unit == .ounces ? unit.toMilliliters(0.5) : 5 }

    init(baby: Baby) {
        _baby = ObservedObject(wrappedValue: baby)
        let unit = AppState.shared.volumeUnit
        _defaultFeedKind = State(initialValue: baby.defaultFeedKind ?? .bottle)
        _defaultBottleVolumeML = State(initialValue: baby.defaultBottleVolumeML ?? 0)
        _defaultBottleContent = State(initialValue: baby.defaultBottleContent)
        _bottleVolumesML = State(initialValue: baby.bottleVolumePresetsML(unit: unit))
        _pumpVolumesML = State(initialValue: baby.pumpVolumePresetsML(unit: unit))
        _pumpDurations = State(initialValue: baby.pumpDurationPresets())
        _hiddenQuickActions = State(initialValue: baby.hiddenQuickActions)
        // With no target yet, the steppers start from round numbers in the entry unit
        // (16–24 oz, or 480–720 ml). They are only a starting point to edit.
        let target = baby.dailyIntakeTarget
        _showsSchedule = State(initialValue: baby.showsSchedule)
        _schedule = State(initialValue: baby.scheduleSettings)
        _intakeTargetOn = State(initialValue: target != nil)
        _intakeMinML = State(initialValue: target?.minML ?? (unit == .ounces ? unit.toMilliliters(16) : 480))
        _intakeMaxML = State(initialValue: target?.maxML ?? (unit == .ounces ? unit.toMilliliters(24) : 720))
    }

    var body: some View {
        NavigationStack {
            Form {
                quickActionSection
                scheduleSection
                dailyIntakeSection
                bottleDefaultsSection
                volumePresetSection(
                    "Bottle quick amounts",
                    values: $bottleVolumesML,
                    tint: NewbornEvent.feed.tint,
                    footer: "Tap these amounts to fill a bottle feed in one tap. Clear all to use the defaults for \(unit.abbreviation)."
                )
                volumePresetSection(
                    "Pump quick amounts",
                    values: $pumpVolumesML,
                    tint: NewbornEvent.pump.tint,
                    footer: "Quick amounts for the combined pump total. Clear all to use the defaults for \(unit.abbreviation)."
                )
                durationPresetSection
            }
            .navigationTitle("\(baby.name) Preferences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - Home quick actions (story 16.11)

    /// Chooses which event types the baby's Home screen carries — the quick-log button,
    /// the Recent tile, and the daily total together. A caregiver who never pumps, never
    /// nurses, or does not track sleep can take that type off the screen completely.
    private var quickActionSection: some View {
        Section {
            ForEach(QuickAction.allCases) { action in
                Toggle(isOn: visibilityBinding(action)) {
                    Label {
                        Text(action.title)
                    } icon: {
                        Image(systemName: action.symbolName)
                            .foregroundStyle(action.tint)
                    }
                }
            }
        } header: {
            Text("Show on Home")
        } footer: {
            Text("Choose what \(baby.name)'s Home screen shows. Hiding an action removes its quick-log button, its Recent tile, and its daily total. Logged records stay, and Timeline → Add past can still log every type.")
        }
    }

    /// Binds a toggle to *visibility*, the inverse of the stored hidden set.
    private func visibilityBinding(_ action: QuickAction) -> Binding<Bool> {
        Binding(
            get: { !hiddenQuickActions.contains(action) },
            set: { isVisible in
                if isVisible {
                    hiddenQuickActions.remove(action)
                } else {
                    hiddenQuickActions.insert(action)
                }
            }
        )
    }

    // MARK: - Daily schedule (story 17.7)

    private var scheduleSection: some View {
        Section {
            Toggle("Plan the day", isOn: $showsSchedule)
            if showsSchedule {
                Picker("Naps a day", selection: $schedule.napCount) {
                    Text("3").tag(3)
                    Text("2").tag(2)
                }
                Stepper(value: $schedule.daySleepCapMinutes, in: 90...270, step: 15) {
                    scheduleRow("Day sleep limit",
                                TimeFormatting.elapsedShort(TimeInterval(schedule.daySleepCapMinutes * 60)))
                }
                Stepper(value: $schedule.bedtime, in: ScheduleConfig.clock(18)...ScheduleConfig.clock(21), step: 15) {
                    scheduleRow("Latest bedtime",
                                TimeFormatting.clock(ScheduleClock(day: Date(), calendar: .current).date(atMinute: schedule.bedtime)))
                }
                Toggle("Dream feed", isOn: $schedule.dreamFeedEnabled)
            }
        } header: {
            Text("Daily schedule")
        } footer: {
            Text("Shows likely nap, feed, and bed times from the feeds you log. Naps you don’t log are assumed to go to plan. The starting numbers suit a baby around 6 months old. Adjust them to your routine and your pediatrician’s advice.")
        }
    }

    private func scheduleRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    // MARK: - Daily intake target

    /// The daily bottle-intake range behind the Home fill bar. The caregiver enters
    /// the range their provider gave; the app does not propose one.
    private var dailyIntakeSection: some View {
        Section {
            Toggle("Daily bottle target", isOn: $intakeTargetOn)

            if intakeTargetOn {
                Stepper(value: $intakeMinML, in: intakeStepML...Self.intakeLimitML, step: intakeStepML) {
                    intakeRow("At least", intakeMinML)
                }
                .onChange(of: intakeMinML) { _, newMin in
                    if intakeMaxML < newMin { intakeMaxML = newMin }
                }

                Stepper(value: $intakeMaxML, in: intakeStepML...Self.intakeLimitML, step: intakeStepML) {
                    intakeRow("Up to", intakeMaxML)
                }
                .onChange(of: intakeMaxML) { _, newMax in
                    if intakeMinML > newMax { intakeMinML = newMax }
                }
            }
        } header: {
            Text("Daily feeding target")
        } footer: {
            Text("Shows a fill bar on Home comparing today's bottle feeds with this range. Enter the amounts your pediatrician gave you. Nursing has no measured amount, so it does not count toward the total.")
        }
    }

    private func intakeRow(_ title: String, _ ml: Double) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(unit.formatted(fromMilliliters: ml))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    // MARK: - Bottle defaults (stories 16.2, 16.3, 16.6)

    private var bottleDefaultsSection: some View {
        Section {
            Picker("New feed opens to", selection: $defaultFeedKind) {
                Text("Bottle").tag(FeedKind.bottle)
                Text("Nursing").tag(FeedKind.breast)
            }

            Stepper(value: $defaultBottleVolumeML, in: 0...500, step: stepML) {
                HStack {
                    Text("Default bottle amount")
                    Spacer()
                    Text(defaultBottleVolumeML > 0
                         ? unit.formatted(fromMilliliters: defaultBottleVolumeML)
                         : "None")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Picker("Default contents", selection: $defaultBottleContent) {
                Text("None").tag(Optional<BottleContent>.none)
                ForEach(BottleContent.allCases, id: \.self) { content in
                    Text(content.label).tag(Optional(content))
                }
            }
        } header: {
            Text("New feed defaults")
        } footer: {
            Text("Pre-fills a new bottle feed so the usual case is fewer taps. Nursing ignores the amount and contents.")
        }
    }

    // MARK: - Volume preset editor (stories 16.1, 16.5)

    private func volumePresetSection(
        _ title: String,
        values: Binding<[Double]>,
        tint: Color,
        footer: String
    ) -> some View {
        Section {
            ForEach(values.wrappedValue.indices, id: \.self) { index in
                Stepper(value: values[index], in: stepML...500, step: stepML) {
                    HStack {
                        Image(systemName: "\(index + 1).circle.fill")
                            .foregroundStyle(tint)
                        Text(unit.formatted(fromMilliliters: values.wrappedValue[index]))
                            .monospacedDigit()
                    }
                }
            }
            .onDelete { offsets in
                values.wrappedValue.remove(atOffsets: offsets)
            }

            if values.wrappedValue.count < BabyPreferences.maxPresets {
                Button {
                    values.wrappedValue.append(nextVolume(after: values.wrappedValue))
                } label: {
                    Label("Add amount", systemImage: "plus.circle")
                }
            }
        } header: {
            Text(title)
        } footer: {
            Text(footer)
        }
    }

    /// A sensible next chip value: one step above the current largest (or a starter).
    private func nextVolume(after values: [Double]) -> Double {
        guard let max = values.max() else { return unit == .ounces ? unit.toMilliliters(2) : 60 }
        return max + stepML * 6
    }

    // MARK: - Pump duration preset editor (story 16.4)

    private var durationPresetSection: some View {
        Section {
            ForEach(pumpDurations.indices, id: \.self) { index in
                Stepper(value: $pumpDurations[index], in: 1...240) {
                    HStack {
                        Image(systemName: "\(index + 1).circle.fill")
                            .foregroundStyle(NewbornEvent.pump.tint)
                        Text("\(pumpDurations[index]) min")
                            .monospacedDigit()
                    }
                }
            }
            .onDelete { pumpDurations.remove(atOffsets: $0) }

            if pumpDurations.count < BabyPreferences.maxPresets {
                Button {
                    pumpDurations.append((pumpDurations.max() ?? 10) + 5)
                } label: {
                    Label("Add duration", systemImage: "plus.circle")
                }
            }
        } header: {
            Text("Pump quick durations")
        } footer: {
            Text("Quick durations for a pump session. Clear all to use the defaults.")
        }
    }

    // MARK: - Persist

    private func save() {
        baby.hiddenQuickActions = hiddenQuickActions
        baby.defaultFeedKind = defaultFeedKind
        baby.defaultBottleVolumeML = defaultBottleVolumeML > 0 ? defaultBottleVolumeML : nil
        baby.defaultBottleContent = defaultBottleContent
        // Leave the choice unset until it is made, so the schedule can still follow age.
        if showsSchedule != baby.showsSchedule { schedule.isOn = showsSchedule }
        if schedule != baby.scheduleSettings { baby.scheduleSettings = schedule }
        baby.dailyIntakeTarget = intakeTargetOn
            ? DailyIntakeTarget(minML: intakeMinML, maxML: intakeMaxML)
            : nil

        // Only persist a custom preset set when it differs from the current seed, so a
        // baby the caregiver never customized keeps re-deriving nice round numbers if
        // they later switch units (story 16.9). An empty set also reverts to seeds.
        baby.bottleVolumePresetsRaw = customRaw(
            bottleVolumesML, seed: BabyPreferences.defaultBottleVolumesML(unit: unit))
        baby.pumpVolumePresetsRaw = customRaw(
            pumpVolumesML, seed: BabyPreferences.defaultPumpVolumesML(unit: unit))
        baby.pumpDurationPresetsRaw = customRaw(
            pumpDurations, seed: BabyPreferences.defaultPumpDurations)

        try? moc.save()
        dismiss()
    }

    /// Encodes `values` for storage, or nil to fall back to seeds when the set is empty
    /// or equals the seed (compared with a 0.5-ml tolerance).
    private func customRaw(_ values: [Double], seed: [Double]) -> String? {
        let sorted = values.sorted()
        if sorted.isEmpty { return nil }
        if sorted.count == seed.count,
           zip(sorted, seed.sorted()).allSatisfy({ abs($0 - $1) < 0.5 }) {
            return nil
        }
        return BabyPreferences.encode(doubles: sorted)
    }

    /// Integer variant of `customRaw` for pump durations.
    private func customRaw(_ values: [Int], seed: [Int]) -> String? {
        let sorted = values.sorted()
        if sorted.isEmpty { return nil }
        if sorted == seed.sorted() { return nil }
        return BabyPreferences.encode(ints: sorted)
    }
}
