//
//  EditFeedView.swift
//  Out for Delivery
//
//  Bottom-sheet editor for a feed, rebuilt to the improved "Log feed" design
//  (design frame 02). Two modes via a Bottle / Nursing segmented control:
//
//  - **Bottle** — a large +/- volume stepper with quick presets and an inline
//    ml/oz unit toggle, plus a Formula / Breast milk selector (story 8.7).
//  - **Nursing** — minutes on each side entered with +/- steppers (story 8.2;
//    the live tap-a-side timer in frame 03 is deferred).
//
//  Plus an editable time and an optional note (story 8.11). Works in two modes:
//
//  - **Create** (`init(creating:)`): edits an in-memory draft and reports it on
//    Save; the caller inserts the feed only on confirm, so logging never races the
//    sheet presentation (no insert-driven fetch / CloudKit churn while appearing).
//  - **Edit** (`init(editing:)`): pre-filled from an existing feed.
//
//  Volumes are entered/displayed in the app-wide preferred unit and stored
//  canonically as milliliters. Newborn events are routinely backfilled and
//  corrected, so editing is first-class.
//

import SwiftUI

struct EditFeedView: View {
    /// The values the editor collects; the caller decides whether to insert or update.
    struct Draft {
        var timestamp: Date
        var kind: FeedKind
        var volume: Double?          // canonical milliliters
        var bottle: BottleContent?
        var leftMinutes: Int?
        var rightMinutes: Int?
        var note: String?
        /// Who did the feed, when it should be set or changed. nil keeps the default
        /// attribution (the current user on create, unchanged on edit).
        var caregiver: FeedCaregiver? = nil
    }

    /// The two feed modes the sheet offers. `FeedKind.unspecified` is legacy-only
    /// and isn't selectable here; an unspecified feed opens as a bottle.
    private enum Mode: Hashable {
        case bottle
        case nursing

        var feedKind: FeedKind { self == .bottle ? .bottle : .breast }
    }

    private let navTitle: String
    /// The baby whose per-baby presets and entry defaults this editor honors (Epic 16).
    /// nil falls back to the seeded, unit-derived defaults.
    private let baby: Baby?
    let onSave: (Draft) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var appState = AppState.shared

    @State private var timestamp: Date
    @State private var mode: Mode
    /// Bottle volume in canonical milliliters; 0 means "no amount recorded".
    @State private var volumeML: Double
    @State private var bottle: BottleContent?
    @State private var leftMinutes: Int
    @State private var rightMinutes: Int
    @State private var note: String
    /// The amount as typed, in the current unit. Kept in step with `volumeML` both ways
    /// so the +/- buttons and the presets stay live while the keypad is open.
    @State private var volumeText: String
    @FocusState private var volumeFieldFocused: Bool

    /// The people who can be picked as "Fed by": the baby's feeding rotation, plus a
    /// feed's existing caregiver who has since left the share. Empty when solo.
    private let caregivers: [FeedCaregiver]
    /// The picker shows only for a shared baby (two or more people in the rotation).
    private let showsCaregiverPicker: Bool
    /// The caregiver the sheet opened with. On edit, the feed is re-attributed only
    /// when the selection moves away from this.
    private let initialCaregiverID: String?
    private let isCreating: Bool
    @State private var caregiverID: String?

    private var unit: VolumeUnit { appState.volumeUnit }

    /// Create a new feed of `kind`, defaulting to now. A bottle feed pre-fills the
    /// baby's default volume and content (stories 16.2 / 16.3); nursing ignores them.
    init(creating kind: FeedKind, baby: Baby? = nil, onSave: @escaping (Draft) -> Void) {
        self.navTitle = "Log Feed"
        self.baby = baby
        self.onSave = onSave
        self.isCreating = true
        let members = baby.map(FeedRotation.members(for:)) ?? []
        self.caregivers = members
        self.showsCaregiverPicker = members.count >= 2
        // Default to the person holding the phone.
        let me = members.first(where: FeedRotation.isCurrentUser)?.id ?? members.first?.id
        self.initialCaregiverID = me
        _caregiverID = State(initialValue: me)
        _timestamp = State(initialValue: Date())
        _mode = State(initialValue: kind == .breast ? .nursing : .bottle)
        let initialVolume = baby?.defaultBottleVolumeML ?? 0
        _volumeML = State(initialValue: initialVolume)
        _volumeText = State(initialValue: Self.inputText(initialVolume))
        _bottle = State(initialValue: baby?.defaultBottleContent)
        _leftMinutes = State(initialValue: 0)
        _rightMinutes = State(initialValue: 0)
        _note = State(initialValue: "")
    }

    /// Edit an existing feed. Presets follow the feed's baby unless one is passed.
    init(editing feed: Feed, baby: Baby? = nil, onSave: @escaping (Draft) -> Void) {
        self.navTitle = "Edit Feed"
        self.baby = baby ?? feed.baby
        self.onSave = onSave
        self.isCreating = false
        var members = (baby ?? feed.baby).map(FeedRotation.members(for:)) ?? []
        self.showsCaregiverPicker = members.count >= 2
        let current = FeedRotation.member(for: FeedRotation.Entry(feed: feed), in: members)
        // Keep a caregiver who has left the share selectable, so the picker shows the truth.
        if current == nil, let id = feed.loggedByID {
            members.append(FeedCaregiver(id: id, name: feed.loggedByName?.nonEmpty ?? "Former caregiver"))
        }
        self.caregivers = members
        let selected = current?.id ?? feed.loggedByID
        self.initialCaregiverID = selected
        _caregiverID = State(initialValue: selected)
        _timestamp = State(initialValue: feed.timestamp)
        _mode = State(initialValue: feed.feedKind == .breast ? .nursing : .bottle)
        let initialVolume = feed.volume ?? 0
        _volumeML = State(initialValue: initialVolume)
        _volumeText = State(initialValue: Self.inputText(initialVolume))
        _bottle = State(initialValue: feed.bottle)
        _leftMinutes = State(initialValue: feed.leftMinutes ?? 0)
        _rightMinutes = State(initialValue: feed.rightMinutes ?? 0)
        _note = State(initialValue: feed.note ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Type", selection: $mode) {
                        Text("Bottle").tag(Mode.bottle)
                        Text("Nursing").tag(Mode.nursing)
                    }
                    .pickerStyle(.segmented)
                }
                .listRowBackground(Color.clear)

                if mode == .bottle {
                    Section { volumeControl }
                    Section("Type") { typeSelector }
                } else {
                    Section("Time on each side") {
                        minutesStepper("Left", value: $leftMinutes)
                        minutesStepper("Right", value: $rightMinutes)
                    }
                }

                Section("Time") {
                    DatePicker(
                        "Fed at",
                        selection: $timestamp,
                        in: ...Date(),
                        displayedComponents: [.date, .hourAndMinute]
                    )
                }

                if showsCaregiverPicker {
                    Section {
                        Picker("Fed by", selection: $caregiverID) {
                            if initialCaregiverID == nil {
                                Text("Not recorded").tag(String?.none)
                            }
                            ForEach(caregivers) { caregiver in
                                Text(FeedRotation.isCurrentUser(caregiver) ? "\(caregiver.name) (you)" : caregiver.name)
                                    .tag(Optional(caregiver.id))
                            }
                        }
                    } footer: {
                        Text("Change this when you log a feed for someone else. The next turn to feed follows who fed last.")
                    }
                }

                Section("Note") {
                    TextField("Optional — latch, spit-up, fussiness", text: $note, axis: .vertical)
                        .lineLimit(1...3)
                }
            }
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) { saveBar }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Bottle volume

    private var volumeControl: some View {
        VStack(spacing: 16) {
            HStack(spacing: 28) {
                stepButton(systemName: "minus") {
                    volumeML = max(0, volumeML - stepML)
                }
                .tint(.secondary)

                VStack(spacing: 0) {
                    // The amount doubles as the entry field: tap it for a keypad and
                    // type an exact number, instead of stepping to it. The steppers and
                    // presets write here too, so both ways of entering agree.
                    TextField("0", text: $volumeText)
                        .font(.system(size: 54, weight: .semibold).monospacedDigit())
                        .multilineTextAlignment(.center)
                        // Whole ml, but ounces need a decimal point (e.g. 3.5 oz).
                        .keyboardType(unit == .ounces ? .decimalPad : .numberPad)
                        .focused($volumeFieldFocused)
                        .accessibilityLabel("Amount in \(unit.abbreviation)")
                        .toolbar {
                            ToolbarItemGroup(placement: .keyboard) {
                                Spacer()
                                Button("Done") { volumeFieldFocused = false }
                                    .fontWeight(.semibold)
                            }
                        }
                    Text(unit.abbreviation)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .frame(minWidth: 120)

                stepButton(systemName: "plus") {
                    volumeML += stepML
                }
                .tint(NewbornEvent.feed.tint)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 8) {
                ForEach(presetsML, id: \.self) { preset in
                    presetChip(preset)
                }
                Spacer(minLength: 0)
                unitToggle
            }
        }
        .padding(.vertical, 6)
        // Typed text wins while the caregiver types; an unparsable or empty field means
        // "no amount recorded" (0), matching what Save already stores as nil. Only a
        // real edit writes back, so re-displaying the field (a preset, a unit switch)
        // never rounds the stored millilitres to what the field happens to show.
        .onChange(of: volumeText) { _, text in
            guard volumeFieldFocused else { return }
            volumeML = unit.milliliters(fromInput: text) ?? 0
        }
        // The steppers and presets move `volumeML`; mirror that back into the field,
        // but leave a half-typed entry alone when it already means this amount.
        .onChange(of: volumeML) { _, ml in
            let typed = unit.milliliters(fromInput: volumeText)
            if typed == nil || abs(typed! - ml) > 0.05 {
                volumeText = Self.inputText(ml)
            }
        }
        // Switching ml ↔ oz re-displays the same amount in the new unit.
        .onChange(of: unit) { _, newUnit in
            volumeText = Self.inputText(volumeML, unit: newUnit)
        }
    }

    /// The field text for a stored (ml) amount. Zero shows as an empty field so the
    /// placeholder "0" reads as "nothing recorded yet" rather than a typed zero.
    private static func inputText(_ milliliters: Double, unit: VolumeUnit? = nil) -> String {
        guard milliliters > 0 else { return "" }
        let unit = unit ?? AppState.shared.volumeUnit
        return unit.inputString(fromMilliliters: milliliters)
    }

    private func stepButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.title3.weight(.semibold))
                .frame(width: 50, height: 50)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
    }

    private func presetChip(_ ml: Double) -> some View {
        let isSelected = abs(volumeML - ml) < 0.5
        return Button {
            volumeML = ml
        } label: {
            Text(unit.inputString(fromMilliliters: ml))
                .font(.subheadline.weight(.medium).monospacedDigit())
                .frame(minWidth: 34)
        }
        .buttonStyle(.bordered)
        .tint(isSelected ? NewbornEvent.feed.tint : .secondary)
    }

    private var unitToggle: some View {
        Picker("Unit", selection: $appState.volumeUnit) {
            ForEach(VolumeUnit.allCases, id: \.self) { unit in
                Text(unit.abbreviation).tag(unit)
            }
        }
        .pickerStyle(.segmented)
        .fixedSize()
    }

    /// Step size in canonical ml, sized to the entry unit (5 ml, or ~½ oz).
    private var stepML: Double {
        unit == .ounces ? unit.toMilliliters(0.5) : 5
    }

    /// Quick presets in canonical ml: the baby's custom bottle-volume chips, or the
    /// seeded, unit-derived defaults (stories 16.1 / 16.9).
    private var presetsML: [Double] {
        baby?.bottleVolumePresetsML(unit: unit)
            ?? BabyPreferences.defaultBottleVolumesML(unit: unit)
    }

    // MARK: - Bottle type (formula vs expressed breast milk)

    private var typeSelector: some View {
        HStack(spacing: 10) {
            ForEach(BottleContent.allCases, id: \.self) { content in
                let isSelected = bottle == content
                Button {
                    bottle = isSelected ? nil : content
                } label: {
                    Text(content.label)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(isSelected ? NewbornEvent.feed.tint : .secondary)
                .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
            }
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
    }

    // MARK: - Nursing minutes

    private func minutesStepper(_ label: String, value: Binding<Int>) -> some View {
        Stepper(value: value, in: 0...240) {
            HStack {
                Text(label)
                Spacer()
                Text("\(value.wrappedValue)")
                    .font(.body.monospacedDigit())
                Text("min")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Save

    private var saveBar: some View {
        VStack(spacing: 8) {
            Button {
                onSave(makeDraft())
                dismiss()
            } label: {
                Text("Save feed")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(NewbornEvent.feed.tint)
            .controlSize(.large)

            if let attribution {
                Text(attribution)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(.bar)
    }

    /// Quiet "Logging by NAME" line; nil for solo users (no name resolved), and hidden
    /// when the "Fed by" picker already shows who the feed is for.
    private var attribution: String? {
        guard !showsCaregiverPicker,
              let name = CurrentUserIdentity.shared.currentLoggedByName, !name.isEmpty else { return nil }
        return "Logging by \(name)"
    }

    /// The picked caregiver to write on save: always on create, and on edit only
    /// when the caregiver changed.
    private var draftCaregiver: FeedCaregiver? {
        guard showsCaregiverPicker, isCreating || caregiverID != initialCaregiverID else { return nil }
        return caregivers.first { $0.id == caregiverID }
    }

    private func makeDraft() -> Draft {
        switch mode {
        case .bottle:
            return Draft(
                timestamp: timestamp,
                kind: .bottle,
                volume: volumeML > 0 ? volumeML : nil,
                bottle: bottle,
                leftMinutes: nil,
                rightMinutes: nil,
                note: note,
                caregiver: draftCaregiver
            )
        case .nursing:
            return Draft(
                timestamp: timestamp,
                kind: .breast,
                volume: nil,
                bottle: nil,
                leftMinutes: leftMinutes > 0 ? leftMinutes : nil,
                rightMinutes: rightMinutes > 0 ? rightMinutes : nil,
                note: note,
                caregiver: draftCaregiver
            )
        }
    }
}
