//
//  CurrentUserIdentity.swift
//  Out for Delivery
//
//  Caches the current iCloud identity so the services can stamp "who logged it"
//  (loggedByID / loggedByName) on contractions and feeds without awaiting on the
//  hot path. The stable user record name is fetched once at launch; a friendly
//  display name is resolved from any share the user participates in when one exists,
//  and a name the user chose ("Your name" in Family & Caregivers) wins over it. iCloud
//  often has no name for a share's owner, so the chosen name is how they avoid showing
//  as "Caregiver". Solo users may have no name, which is fine: attribution is
//  informational, never required.
//

import Foundation
import CoreData
import CloudKit
import Observation

/// An event that records who logged it. Contraction and Feed conform so the
/// current identity can stamp them through one path (see CurrentUserIdentity.stamp).
protocol CaregiverAttributable: AnyObject {
    var loggedByID: String? { get set }
    var loggedByName: String? { get set }
}

extension Contraction: CaregiverAttributable {}
extension Feed: CaregiverAttributable {}
extension Diaper: CaregiverAttributable {}
extension Pump: CaregiverAttributable {}
extension Sleep: CaregiverAttributable {}
extension SolidMeal: CaregiverAttributable {}

@MainActor
@Observable
final class CurrentUserIdentity {
    static let shared = CurrentUserIdentity()

    /// Stable CloudKit user record name, stamped onto events as `loggedByID`.
    private(set) var currentLoggedByID: String?
    /// Friendly display name for the current user: the name they chose, else the
    /// name from a share they participate in. nil for solo users who chose none.
    private(set) var currentLoggedByName: String?

    /// The name this person chose ("Your name" in Family & Caregivers). nil until set.
    /// Device-local, but it reaches the other caregivers because it is stamped on the
    /// records this person logs (see `relabelOwnRecords`).
    private(set) var customName: String?
    /// The name resolved from a share, used when no name was chosen.
    private var shareName: String?
    private let customNameKey = "caregiver.displayName.v1"

    private var didWarmUp = false

    private init() {
        customName = UserDefaults.standard.string(forKey: customNameKey)?.nonEmpty
        currentLoggedByName = customName
    }

    /// Fetches the current iCloud identity once and resolves a display name from
    /// any share the user participates in. Safe to call repeatedly; the network
    /// fetch runs only on the first call.
    func warmUp() async {
        guard !didWarmUp else { return }
        didWarmUp = true
        if let recordID = try? await Self.userRecordID(of: SharingManager.cloudKitContainer) {
            currentLoggedByID = recordID.recordName
        }
        refreshName()
        // A name chosen before the identity resolved (e.g. offline) still needs to
        // reach this person's records. A no-op when they already carry it.
        if customName != nil { relabelOwnRecords() }
    }

    /// Stamps the current user's identity onto a freshly created event. Values may
    /// be nil for solo users, which is fine (attribution is informational). Call only
    /// on locally created objects, never on records imported from CloudKit, so a
    /// remote caregiver's attribution is preserved.
    func stamp(_ event: any CaregiverAttributable) {
        event.loggedByID = currentLoggedByID
        event.loggedByName = currentLoggedByName
    }

    /// Re-resolves the display name from any share the user participates in (the
    /// LaborLog or any Baby). Call after a share is created or accepted so newly
    /// logged events can carry a name.
    func refreshName() {
        if let name = SharingManager.shared.currentUserDisplayName() {
            shareName = name
        }
        currentLoggedByName = customName ?? shareName
    }

    // MARK: - Chosen name

    /// Sets the name this person shows to the other caregivers. An empty name goes
    /// back to the iCloud name. Also rewrites the name on this person's past records,
    /// so "Logged by" and the feeding turn show it on every device after sync.
    func setDisplayName(_ name: String) {
        let chosen = name.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        guard chosen != customName else { return }
        customName = chosen
        UserDefaults.standard.set(chosen, forKey: customNameKey)
        refreshName()
        relabelOwnRecords()
        // The Lock Screen shows names in its "next turn" line.
        Task { await FeedReminderManager.shared.rescheduleAllEnabled() }
    }

    /// Writes the current name onto every record this person logged that carries a
    /// different name. Goes through the shared view context, like every other mutation.
    private func relabelOwnRecords() {
        guard let id = currentLoggedByID, let name = currentLoggedByName else { return }
        let context = PersistenceController.shared.viewContext
        for entity in Self.attributedEntities {
            let request = NSFetchRequest<NSManagedObject>(entityName: entity)
            request.predicate = NSPredicate(
                format: "loggedByID == %@ AND (loggedByName == nil OR loggedByName != %@)", id, name)
            for record in (try? context.fetch(request)) ?? [] {
                record.setValue(name, forKey: "loggedByName")
            }
        }
        if context.hasChanges { try? context.save() }
    }

    // MARK: - Names of other caregivers

    /// Every entity that carries `loggedByID` / `loggedByName` (see CaregiverAttributable).
    private static let attributedEntities = ["Feed", "Diaper", "Pump", "Sleep", "SolidMeal", "Contraction"]

    /// The name to show for a share participant: the name you chose for yourself, else
    /// the name a caregiver stamped on their own records (their chosen name), else the
    /// iCloud name.
    func displayName(for participant: CKShare.Participant, in share: CKShare) -> String {
        if participant == share.currentUserParticipant, let name = currentLoggedByName {
            return name
        }
        if let id = participant.userIdentity.userRecordID?.recordName,
           let name = stampedName(forLoggedByID: id) {
            return name
        }
        return RecordShareView.displayName(participant)
    }

    /// The name stamped on any record logged by `id`. After a rename, all of a
    /// person's records carry the same name, so any one of them will do.
    private func stampedName(forLoggedByID id: String) -> String? {
        let context = PersistenceController.shared.viewContext
        for entity in Self.attributedEntities {
            let request = NSFetchRequest<NSManagedObject>(entityName: entity)
            request.predicate = NSPredicate(
                format: "loggedByID == %@ AND loggedByName != nil AND loggedByName != ''", id)
            request.fetchLimit = 1
            if let name = (try? context.fetch(request))?.first?.value(forKey: "loggedByName") as? String {
                return name
            }
        }
        return nil
    }

    /// Bridges the completion-handler `fetchUserRecordID` to async/await.
    private static func userRecordID(of container: CKContainer) async throws -> CKRecord.ID {
        try await withCheckedThrowingContinuation { continuation in
            container.fetchUserRecordID { id, error in
                if let id {
                    continuation.resume(returning: id)
                } else {
                    continuation.resume(throwing: error ?? CKError(.notAuthenticated))
                }
            }
        }
    }
}
