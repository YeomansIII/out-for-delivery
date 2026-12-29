//
//  SolidFoodsTests.swift
//  Out for DeliveryTests
//
//  Covers the solid-food log (Epic 18): how typed foods are read, which allergens are
//  guessed, and what the food and allergen history counts. A wrong count here would tell
//  a caregiver that an allergen was offered when it was not.
//

import Testing
import Foundation
import CoreData
@testable import Out_for_Delivery

private let start = Date(timeIntervalSince1970: 1_768_478_400)
private func day(_ number: Int) -> Date { start.addingTimeInterval(Double(number) * 86_400) }

@MainActor
@Suite("Solid foods")
struct SolidFoodsTests {

    @Test("Typed text becomes tidy food names")
    func names() {
        #expect(SolidFood.names(from: " banana,  oat   cereal ,, ") == ["Banana", "Oat cereal"])
        #expect(SolidFood.names(from: "  ").isEmpty)
    }

    nonisolated private static let guesses: [String: Set<Allergen>] = [
        "Peanut butter": [.peanut],
        "Scrambled eggs": [.egg],
        "Eggplant": [],
        "Butternut squash": [],
        "Greek yogurt": [.milk],
        "Whole milk": [.milk],
        "Almond milk": [.treeNut],
        "Coconut milk": [],
        "Oatmeal with breast milk": [],
        "Cheese toast": [.milk, .wheat],
        "Salmon": [.fish],
        "Banana": [],
    ]

    @Test("Allergens are guessed from whole words", arguments: guesses.keys.sorted())
    func suggestedAllergens(name: String) {
        #expect(Allergen.suggested(for: name) == Self.guesses[name])
    }

    @Test("A food offered before keeps its corrected allergens, and repeats are ignored")
    func addingUsesHistory() {
        let history = FoodHistory.all(from: [
            MealRecord(date: day(0), foods: [SolidFood(name: "Pancakes", allergens: [.egg, .wheat])]),
        ])
        let foods = SolidFood.adding("pancakes, PANCAKES, egg", to: [], history: history)
        #expect(foods == [SolidFood(name: "Pancakes", allergens: [.egg, .wheat]),
                          SolidFood(name: "Egg", allergens: [.egg])])
    }

    @Test("Food history merges spellings and keeps the first date, count, and reactions")
    func foodHistory() {
        let egg = SolidFood(name: "Egg", allergens: [.egg])
        let foods = FoodHistory.all(from: [
            MealRecord(date: day(2), foods: [SolidFood(name: "egg", allergens: [.egg])]),
            MealRecord(date: day(0), foods: [egg]),
            MealRecord(date: day(1), foods: [egg], reactions: [.rash]),
            MealRecord(date: day(3), foods: [SolidFood(name: "Peas")]),
        ])
        #expect(foods.map(\.food.name) == ["Peas", "egg"])
        #expect(foods[1].firstOffered == day(0))
        #expect(foods[1].lastOffered == day(2))
        #expect(foods[1].timesOffered == 3)
        #expect(foods[1].reactions == [.rash])
        #expect(foods[0].reactions.isEmpty)
    }

    @Test("An allergen counts once per meal, and one never logged says so")
    func allergenHistory() throws {
        let toast = SolidFood(name: "Toast", allergens: [.wheat])
        let pasta = SolidFood(name: "Pasta", allergens: [.wheat])
        let history = AllergenHistory.all(from: [
            MealRecord(date: day(0), foods: [toast, pasta]),
            MealRecord(date: day(2), foods: [toast], reactions: [.vomiting]),
        ])
        #expect(history.map(\.allergen) == Allergen.allCases)
        let wheat = try #require(history.first { $0.allergen == .wheat })
        #expect(wheat.timesOffered == 2)
        #expect(wheat.firstOffered == day(0))
        #expect(wheat.reactions == [.vomiting])
        let fish = try #require(history.first { $0.allergen == .fish })
        #expect(fish.timesOffered == 0)
        #expect(fish.firstOffered == nil)
    }

    @Test("An allergen from a newer version does not lose the food")
    func unknownAllergen() {
        #expect(SolidFood.decode(#"[{"name":"Soup","allergens":["celery","milk"]}]"#)
                == [SolidFood(name: "Soup", allergens: [.milk])])
    }

    @Test("A meal is saved with its details, and never counts as a feed or ends a sleep")
    func mealIsNotAFeed() throws {
        let controller = PersistenceController(inMemory: true)
        let context = controller.viewContext
        let baby = Baby(context: context)
        baby.id = UUID()
        baby.name = "Test"
        baby.createdAt = start
        try context.save()

        let sleeps = SleepService(context: context)
        sleeps.startSleep(for: baby.id, at: day(0))
        let service = SolidMealService(context: context)
        let foods = [SolidFood(name: "Yogurt", allergens: [.milk])]
        let meal = service.addMeal(for: baby.id, .init(timestamp: day(1), foods: foods, liking: .neutral,
                                                       reactions: [.swelling, .rash], note: "  "))
        // Read the values back from the store.
        context.refresh(meal, mergeChanges: false)

        #expect(meal.foods == foods)
        #expect(meal.liking == .neutral)
        #expect(meal.reactions == [.rash, .swelling])
        #expect(meal.note == nil)
        #expect(meal.baby == baby)
        #expect(meal.timelineSummary == "Yogurt · 😐 · Rash or hives, Swelling")
        #expect(try context.count(for: Feed.fetchRequest()) == 0)
        #expect(sleeps.isAsleep(for: baby.id))
    }
}
