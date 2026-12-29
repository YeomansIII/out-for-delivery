//
//  EditSolidMealView.swift
//  Out for Delivery
//
//  Bottom-sheet editor for a solid-food meal (Epic 18): one or more foods, whether the
//  baby liked them, any reaction, the time, and a note. Like EditDiaperView it either
//  creates (the caller inserts only on Save) or edits an existing meal.
//
//  A food is typed, or tapped from the ones this baby has had before. Its allergens are
//  guessed from the name, and the caregiver can correct them.
//

import SwiftUI

struct EditSolidMealView: View {
    /// The values the editor collects; the caller decides whether to insert or update.
    struct Draft {
        var timestamp: Date
        var foods: [SolidFood]
        var liking: MealLiking?
        var reactions: Set<FoodReaction> = []
        var note: String?
    }

    private let navTitle: String
    private let isCreating: Bool
    private let history: [FoodHistory]
    private let onSave: (Draft) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isTyping: Bool

    @State private var timestamp: Date
    @State private var foods: [SolidFood]
    @State private var typed = ""
    @State private var liking: MealLiking?
    @State private var reactions: Set<FoodReaction>
    @State private var note: String

    init(creatingFor baby: Baby, onSave: @escaping (Draft) -> Void) {
        navTitle = "Log Solids"
        isCreating = true
        history = SolidMealService.shared.foodHistory(for: baby.id)
        self.onSave = onSave
        _timestamp = State(initialValue: Date())
        _foods = State(initialValue: [])
        _liking = State(initialValue: nil)
        _reactions = State(initialValue: [])
        _note = State(initialValue: "")
    }

    init(editing meal: SolidMeal, onSave: @escaping (Draft) -> Void) {
        navTitle = "Edit Solids"
        isCreating = false
        history = SolidMealService.shared.foodHistory(for: meal.babyID)
        self.onSave = onSave
        _timestamp = State(initialValue: meal.timestamp)
        _foods = State(initialValue: meal.foods)
        _liking = State(initialValue: meal.liking)
        _reactions = State(initialValue: meal.reactions)
        _note = State(initialValue: meal.note ?? "")
    }

    /// The foods as they would be saved, including text not yet added to the list.
    private var allFoods: [SolidFood] { SolidFood.adding(typed, to: foods, history: history) }

    /// Foods from earlier meals that match what is being typed and are not in this meal.
    private var suggestions: [SolidFood] {
        let text = typed.trimmingCharacters(in: .whitespaces)
        let matches = history.map(\.food).filter { food in
            !foods.contains { $0.id == food.id }
                && (text.isEmpty || food.name.localizedStandardContains(text))
        }
        return Array(matches.prefix(12))
    }

    var body: some View {
        NavigationStack {
            Form {
                foodSection

                Section("Did they like it?") { facePicker }

                Section("Time") {
                    DatePicker("Eaten at", selection: $timestamp, in: ...Date(),
                               displayedComponents: [.date, .hourAndMinute])
                }

                Section {
                    ForEach(FoodReaction.allCases) { reaction in
                        Toggle(reaction.label, isOn: $reactions.contains(reaction))
                    }
                } header: {
                    Text("Reaction")
                } footer: {
                    Text("Reactions can show up later. You can edit this meal to add one. This is a record to share with your pediatrician, not medical advice.")
                }

                Section("Note") {
                    TextField("Optional: texture, how it was made", text: $note, axis: .vertical)
                        .lineLimit(1...3)
                }
            }
            // The keyboard and the Save bar together leave little room for the rest.
            .scrollDismissesKeyboard(.immediately)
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

    // MARK: - Foods

    private var foodSection: some View {
        Section {
            ForEach($foods) { $food in
                foodRow($food)
            }

            HStack {
                TextField(foods.isEmpty ? "Food, such as banana" : "Add another food", text: $typed)
                    .focused($isTyping)
                    .submitLabel(.done)
                    .onSubmit(addTyped)
                    .accessibilityIdentifier("foodField")
                if typed.nonEmpty != nil {
                    Button("Add", action: addTyped)
                        .buttonStyle(.borderless)
                }
            }

            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions) { food in
                            Button(food.name) {
                                foods.append(food)
                                typed = ""
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .tint(NewbornEvent.solids.tint)
                            .accessibilityHint("Adds this food to the meal")
                        }
                    }
                }
            }
        } header: {
            Text("Foods")
        } footer: {
            if !foods.isEmpty {
                Text("Allergens are guessed from the name, so check them against the label or recipe. Tap a food’s allergens to change them.")
            }
        }
    }

    private func foodRow(_ food: Binding<SolidFood>) -> some View {
        let value = food.wrappedValue
        let names = Allergen.allCases.filter(value.allergens.contains).map(\.label).joined(separator: ", ")
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(value.name)
                if !history.contains(where: { $0.id == value.id }) {
                    Text("New food")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Menu {
                ForEach(Allergen.allCases) { allergen in
                    Toggle(allergen.label, isOn: food.allergens.contains(allergen))
                }
            } label: {
                Text(names.isEmpty ? "Set allergens" : names)
                    .font(.subheadline)
                    .multilineTextAlignment(.trailing)
            }
            .menuActionDismissBehavior(.disabled)
            .accessibilityLabel("Allergens in \(value.name)")
            .accessibilityValue(names.isEmpty ? "None set" : names)
            Button("Remove \(value.name)", systemImage: "xmark.circle.fill") {
                foods.removeAll { $0.id == value.id }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
    }

    private func addTyped() {
        guard typed.nonEmpty != nil else { return }
        foods = allFoods
        typed = ""
        isTyping = true
    }

    // MARK: - Faces

    /// Three faces. Tapping the chosen one again clears it.
    private var facePicker: some View {
        HStack(spacing: 12) {
            ForEach(MealLiking.allCases) { value in
                let isSelected = liking == value
                Button {
                    liking = isSelected ? nil : value
                } label: {
                    Text(value.face)
                        .font(.largeTitle)
                        .opacity(liking == nil || isSelected ? 1 : 0.4)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(isSelected ? NewbornEvent.solids.tint.opacity(0.2) : .clear,
                                    in: .rect(cornerRadius: 14))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(NewbornEvent.solids.tint, lineWidth: isSelected ? 2 : 0)
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(value.label)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: liking)
    }

    // MARK: - Save

    private var saveBar: some View {
        VStack(spacing: 8) {
            Button {
                onSave(Draft(timestamp: timestamp, foods: allFoods, liking: liking, reactions: reactions, note: note))
                dismiss()
            } label: {
                Text("Save solids")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(NewbornEvent.solids.tint)
            .controlSize(.large)
            .disabled(allFoods.isEmpty)

            if isCreating, let name = CurrentUserIdentity.shared.currentLoggedByName?.nonEmpty {
                Text("Logging by \(name)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(.bar)
    }
}

private extension Binding {
    /// Whether the set holds `element`, as a toggle.
    func contains<Element: Hashable & Sendable>(_ element: Element) -> Binding<Bool> where Value == Set<Element> {
        Binding<Bool>(
            get: { wrappedValue.contains(element) },
            set: { isOn in
                if isOn { wrappedValue.insert(element) } else { wrappedValue.remove(element) }
            }
        )
    }
}
