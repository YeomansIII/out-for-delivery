//
//  SolidMeal.swift
//  Out for Delivery
//
//  One solid-food meal, scoped to a baby (Epic 18): the foods offered, whether the baby
//  liked them, and any reaction the caregiver saw.
//
//  A meal is not a `Feed`. It never touches the time since the last feed, the feed
//  reminder, the feeding turn, the schedule, or the daily bottle amount, because a few
//  spoonfuls must not push back the next milk feed.
//
//  Like Feed, each meal is a child of its Baby (the `baby` relationship), so it travels
//  with the baby when shared. `babyID` is also kept for the per-baby fetch predicate;
//  both are set on create.
//

import Foundation
import CoreData

@objc(SolidMeal)
final class SolidMeal: NSManagedObject, Identifiable {
    @NSManaged var id: UUID
    @NSManaged var babyID: UUID
    @NSManaged var timestamp: Date
    /// The foods as JSON. Use `foods` for typed access.
    @NSManaged var foodsRaw: String?
    /// Raw `MealLiking` string. nil when not recorded.
    @NSManaged var likingRaw: String?
    /// Comma-separated `FoodReaction` raws. nil when none was recorded.
    @NSManaged var reactionsRaw: String?
    @NSManaged var note: String?

    // MARK: Caregiver attribution (who logged this meal; nil for solo users).
    @NSManaged var loggedByID: String?
    @NSManaged var loggedByName: String?

    /// The baby this meal belongs to (the CKShare root). Set with `babyID` on create.
    @NSManaged var baby: Baby?

    static func fetchRequest() -> NSFetchRequest<SolidMeal> {
        NSFetchRequest<SolidMeal>(entityName: "SolidMeal")
    }

    var foods: [SolidFood] {
        get { SolidFood.decode(foodsRaw) }
        set { foodsRaw = SolidFood.encode(newValue) }
    }

    var liking: MealLiking? {
        get { likingRaw.flatMap(MealLiking.init(rawValue:)) }
        set { likingRaw = newValue?.rawValue }
    }

    var reactions: Set<FoodReaction> {
        get { Set((reactionsRaw ?? "").split(separator: ",").compactMap { FoodReaction(rawValue: String($0)) }) }
        set {
            reactionsRaw = newValue.isEmpty
                ? nil
                : FoodReaction.allCases.filter(newValue.contains).map(\.rawValue).joined(separator: ",")
        }
    }

    /// The foods on one line, e.g. "Banana, Oatmeal".
    var foodNames: String {
        let names = foods.map(\.name).joined(separator: ", ")
        return names.isEmpty ? "Solids" : names
    }

    /// The reactions on one line, e.g. "Rash or hives, Swelling". nil when none was recorded.
    var reactionNames: String? {
        FoodReaction.names(reactions)
    }

    /// One line for the unified timeline, e.g. "Banana, Oatmeal · 🙂 · Rash or hives".
    var timelineSummary: String {
        [foodNames, liking?.face, reactionNames].compactMap(\.self).joined(separator: " · ")
    }

    var record: MealRecord {
        MealRecord(date: timestamp, foods: foods, reactions: reactions)
    }
}
