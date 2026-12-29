//
//  SolidMealService.swift
//  Out for Delivery
//
//  Single source of truth for solid-food meal mutations (log / edit / delete), scoped to
//  a baby (Epic 18). Mirrors DiaperService: every mutation routes through the one shared
//  `viewContext`. A meal arms no reminder and ends no sleep, because it is not a feed.
//

import Foundation
import CoreData
import Observation

@MainActor
@Observable
final class SolidMealService {
    static let shared = SolidMealService()

    private let context: NSManagedObjectContext

    private init() {
        self.context = PersistenceController.shared.viewContext
    }

    /// Test-only: run against an isolated context.
    init(context: NSManagedObjectContext) {
        self.context = context
    }

    /// All meals for a baby, oldest first.
    func meals(for babyID: UUID) -> [SolidMeal] {
        let request = SolidMeal.fetchRequest()
        request.predicate = NSPredicate(format: "babyID == %@", babyID as CVarArg)
        request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]
        return (try? context.fetch(request)) ?? []
    }

    /// Every food this baby has been offered, most recent first.
    func foodHistory(for babyID: UUID) -> [FoodHistory] {
        FoodHistory.all(from: meals(for: babyID).map(\.record))
    }

    // MARK: - Mutations

    @discardableResult
    func addMeal(for babyID: UUID, _ draft: EditSolidMealView.Draft) -> SolidMeal {
        let meal = SolidMeal(context: context)
        meal.id = UUID()
        meal.babyID = babyID
        // The Baby is this meal's share root; relate them so it travels when shared.
        meal.baby = baby(with: babyID)
        CurrentUserIdentity.shared.stamp(meal)
        update(meal, draft)
        return meal
    }

    func update(_ meal: SolidMeal, _ draft: EditSolidMealView.Draft) {
        meal.timestamp = draft.timestamp
        meal.foods = draft.foods
        meal.liking = draft.liking
        meal.reactions = draft.reactions
        meal.note = draft.note?.nonEmpty
        try? context.save()
    }

    func delete(_ meal: SolidMeal) {
        context.delete(meal)
        try? context.save()
    }

    private func baby(with id: UUID) -> Baby? {
        let request = Baby.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }
}
