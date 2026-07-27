//
//  Sleep.swift
//  Out for Delivery
//
//  A single sleep session for a baby: when they fell asleep (`startDate`) and, once
//  they wake, when they woke (`endDate`). Unlike feeds / diapers / pumps this is a
//  ranged event, not a point in time: while the baby is still asleep `endDate` is nil
//  (`isInProgress`), which is what the dashboard's Sleep/Awake toggle reads from.
//
//  Like the other newborn events, each sleep is a child of its Baby (the `baby`
//  relationship), so it travels with the baby when the baby is shared as a CKShare
//  root. `babyID` is also kept as a loose foreign key so the per-baby fetch predicate
//  stays simple; both are set on create.
//

import Foundation
import CoreData

@objc(Sleep)
final class Sleep: NSManagedObject, Identifiable {
    @NSManaged var id: UUID
    @NSManaged var babyID: UUID
    /// When the baby fell asleep. Also the timeline sort/position key for a sleep.
    @NSManaged var startDate: Date
    /// When the baby woke. nil while the baby is still asleep (an in-progress session).
    @NSManaged var endDate: Date?
    /// Optional free-text note.
    @NSManaged var note: String?

    // MARK: Caregiver attribution (who logged this sleep; nil for solo users).
    @NSManaged var loggedByID: String?
    @NSManaged var loggedByName: String?

    /// The baby this sleep belongs to. The Baby is the CKShare root; sleeps are its
    /// children (cascade delete). Set alongside `babyID` on create.
    @NSManaged var baby: Baby?

    static func fetchRequest() -> NSFetchRequest<Sleep> {
        NSFetchRequest<Sleep>(entityName: "Sleep")
    }

    /// True while the baby is still asleep (no wake time recorded yet).
    var isInProgress: Bool { endDate == nil }

    /// Length of a completed sleep; nil while still in progress.
    var duration: TimeInterval? {
        guard let endDate else { return nil }
        return endDate.timeIntervalSince(startDate)
    }

    /// One-line summary for the unified timeline (e.g. "Slept 1h 20m", "Asleep").
    var timelineSummary: String {
        if let duration {
            return "Slept \(TimeFormatting.elapsedShort(duration))"
        }
        return "Asleep"
    }
}
