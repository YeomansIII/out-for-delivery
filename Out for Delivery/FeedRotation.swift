//
//  FeedRotation.swift
//  Out for Delivery
//
//  Whose turn it is to feed next. The rotation is everyone who accepted the baby's
//  share (the owner and each caregiver). The next turn goes to the member whose last
//  feed is the oldest, so with two people it is always the one who did not feed last.
//  A member who has not fed yet goes first. A solo (unshared) baby has no rotation.
//
//  The turn is informational only. It never alerts. A feed counts for the person on
//  its `loggedByID`, which the feed editor lets a caregiver change when someone logs
//  on another person's phone.
//

import Foundation
import CoreData
import CloudKit

/// One person in a baby's feeding rotation, keyed by the same id that is stamped on
/// `Feed.loggedByID`.
nonisolated struct FeedCaregiver: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

/// Pure round-robin rule, kept free of Core Data and CloudKit so it is unit-testable.
nonisolated enum FeedRotation {
    /// A logged feed reduced to who did it and when.
    struct Entry: Sendable {
        let loggedByID: String?
        let loggedByName: String?
        let timestamp: Date
    }

    /// The member whose turn it is: the one whose last feed is the oldest, and a
    /// member who has not fed yet before everyone else (ties keep member order).
    /// nil with fewer than two members, or when no member has logged a feed yet.
    static func next(members: [FeedCaregiver], feeds: [Entry]) -> FeedCaregiver? {
        guard members.count >= 2 else { return nil }
        var lastFed: [String: Date] = [:]
        for feed in feeds {
            guard let member = member(for: feed, in: members) else { continue }
            lastFed[member.id] = max(lastFed[member.id] ?? .distantPast, feed.timestamp)
        }
        guard !lastFed.isEmpty else { return nil }
        return members.enumerated().min { a, b in
            let lhs = lastFed[a.element.id] ?? .distantPast
            let rhs = lastFed[b.element.id] ?? .distantPast
            return lhs != rhs ? lhs < rhs : a.offset < b.offset
        }?.element
    }

    /// The member who did a feed. Matches on id first. Falls back to the stamped name,
    /// because a feed logged before its id was known can carry only a name.
    static func member(for feed: Entry, in members: [FeedCaregiver]) -> FeedCaregiver? {
        if let id = feed.loggedByID, let match = members.first(where: { $0.id == id }) {
            return match
        }
        guard let name = feed.loggedByName, !name.isEmpty else { return nil }
        return members.first { $0.name == name }
    }
}

// MARK: - Share-backed rotation (app only)

@MainActor
extension FeedRotation {
    /// The baby's rotation: every accepted participant of its share, owner first, then
    /// by name. Empty when the baby is not shared. The current user is keyed by
    /// `CurrentUserIdentity` so the id matches what this device stamps on new feeds.
    static func members(for baby: Baby) -> [FeedCaregiver] {
        guard let share = try? SharingManager.shared.existingShare(forObjectID: baby.objectID) else {
            return []
        }
        let me = share.currentUserParticipant
        let accepted = share.participants.filter { $0.acceptanceStatus == .accepted }
        var seen = Set<String>()
        var members: [(caregiver: FeedCaregiver, isOwner: Bool)] = []
        for participant in accepted {
            let recordName = participant.userIdentity.userRecordID?.recordName
            let id: String? = participant == me
                ? (CurrentUserIdentity.shared.currentLoggedByID ?? recordName)
                : recordName
            guard let id, seen.insert(id).inserted else { continue }
            let name = CurrentUserIdentity.shared.displayName(for: participant, in: share)
            let caregiver = FeedCaregiver(id: id, name: name)
            members.append((caregiver, participant.role == .owner))
        }
        members.sort { lhs, rhs in
            if lhs.isOwner != rhs.isOwner { return lhs.isOwner }
            return lhs.caregiver.name < rhs.caregiver.name
        }
        return members.map(\.caregiver)
    }

    /// Whose turn it is to feed the baby next, or nil when there is no rotation.
    /// Pass `feeds` when the caller already holds them (for example, a fetch request).
    static func nextCaregiver(for baby: Baby, feeds: [Feed]? = nil) -> FeedCaregiver? {
        let members = members(for: baby)
        guard members.count >= 2 else { return nil }
        let entries = (feeds ?? FeedService.shared.feeds(for: baby.id)).map(Entry.init(feed:))
        return next(members: members, feeds: entries)
    }

    /// "Your turn" on this person's own device, otherwise "Sam's turn".
    static func turnLabel(for caregiver: FeedCaregiver) -> String {
        isCurrentUser(caregiver) ? "Your turn" : "\(caregiver.name)'s turn"
    }

    static func isCurrentUser(_ caregiver: FeedCaregiver) -> Bool {
        caregiver.id == CurrentUserIdentity.shared.currentLoggedByID
    }
}

extension FeedRotation.Entry {
    init(feed: Feed) {
        self.init(loggedByID: feed.loggedByID, loggedByName: feed.loggedByName, timestamp: feed.timestamp)
    }
}
