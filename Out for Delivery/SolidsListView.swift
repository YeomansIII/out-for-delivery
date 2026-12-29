//
//  SolidsListView.swift
//  Out for Delivery
//
//  The solid-food log for one baby (Epic 18): every meal, and the foods and common
//  allergens offered so far. Pushed from the "Last solids" tile on Home.
//

import SwiftUI
import CoreData

struct SolidsListView: View {
    @ObservedObject var baby: Baby
    @FetchRequest private var meals: FetchedResults<SolidMeal>

    @State private var page = Page.meals
    @State private var sheet: MealSheet?

    private enum Page: String, CaseIterable {
        case meals = "Meals"
        case foods = "Foods"
        case allergens = "Allergens"
    }

    private enum MealSheet: Identifiable {
        case create
        case edit(SolidMeal)

        var id: String {
            switch self {
            case .create: "create"
            case .edit(let meal): "edit-\(meal.id.uuidString)"
            }
        }
    }

    init(baby: Baby) {
        _baby = ObservedObject(wrappedValue: baby)
        _meals = FetchRequest(
            sortDescriptors: [NSSortDescriptor(key: "timestamp", ascending: false)],
            predicate: NSPredicate(format: "babyID == %@", baby.id as CVarArg)
        )
    }

    var body: some View {
        List {
            if !meals.isEmpty {
                Picker("Show", selection: $page) {
                    ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                switch page {
                case .meals: mealSection
                case .foods: foodSection
                case .allergens: allergenSection
                }
            }
        }
        .navigationTitle("Solids")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Log solids", systemImage: "plus") { sheet = .create }
            }
        }
        .overlay {
            if meals.isEmpty {
                ContentUnavailableView(
                    "No solids logged",
                    systemImage: NewbornEvent.solids.symbolName,
                    description: Text("Tap + to log a meal.")
                )
            }
        }
        .sheet(item: $sheet) { which in
            switch which {
            case .create:
                EditSolidMealView(creatingFor: baby) { SolidMealService.shared.addMeal(for: baby.id, $0) }
            case .edit(let meal):
                EditSolidMealView(editing: meal) { SolidMealService.shared.update(meal, $0) }
            }
        }
    }

    // MARK: Meals

    private var mealSection: some View {
        Section {
            ForEach(meals) { meal in
                Button { sheet = .edit(meal) } label: { mealRow(meal) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Edits this meal")
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            SolidMealService.shared.delete(meal)
                        }
                    }
            }
        }
    }

    private func mealRow(_ meal: SolidMeal) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(meal.foodNames)
                if let reactions = meal.reactionNames { reactionLabel(reactions) }
                if let note = meal.note {
                    Text(note).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(meal.timestamp.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                LoggedByLabel(name: meal.loggedByName)
            }
            Spacer(minLength: 0)
            if let liking = meal.liking {
                Text(liking.face)
                    .font(.title2)
                    .accessibilityLabel(liking.label)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    // MARK: Foods and allergens

    private var foodSection: some View {
        let foods = FoodHistory.all(from: meals.map(\.record))
        return Section {
            ForEach(foods) { entry in
                historyRow(entry.food.name, first: entry.firstOffered, times: entry.timesOffered,
                           reactions: entry.reactions)
            }
        } header: {
            Text(foods.count == 1 ? "1 food" : "\(foods.count) foods")
        } footer: {
            Text("A reaction is listed for every food in that meal. It does not mean the food caused it.")
        }
    }

    private var allergenSection: some View {
        Section {
            ForEach(AllergenHistory.all(from: meals.map(\.record))) { entry in
                historyRow(entry.allergen.label, first: entry.firstOffered, times: entry.timesOffered,
                           reactions: entry.reactions)
            }
        } header: {
            Text("Common allergens")
        } footer: {
            Text("Counts every meal you logged, based on the allergens set for each food. A reaction is listed for every allergen in that meal. It does not mean the allergen caused it.")
        }
    }

    private func historyRow(_ title: String, first: Date?, times: Int, reactions: Set<FoodReaction>) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let first {
                    Text("First offered \(first.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let names = FoodReaction.names(reactions) { reactionLabel(names) }
            }
            Spacer()
            Text(times == 0 ? "Not logged" : times == 1 ? "1 time" : "\(times) times")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func reactionLabel(_ names: String) -> some View {
        Label(names, systemImage: "exclamationmark.circle")
            .font(.caption)
            .foregroundStyle(.red)
    }
}
