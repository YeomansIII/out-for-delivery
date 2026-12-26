//
//  FeedRotationTests.swift
//  Out for DeliveryTests
//
//  Covers the pure round-robin rule that picks whose turn it is to feed next
//  (FeedRotation.next). Reading the rotation from a CKShare is validated on-device.
//

import Testing
import Foundation
@testable import Out_for_Delivery

struct FeedRotationTests {

    private let alex = FeedCaregiver(id: "alex-id", name: "Alex")
    private let sam = FeedCaregiver(id: "sam-id", name: "Sam")
    private let kim = FeedCaregiver(id: "kim-id", name: "Kim")

    private func feed(_ caregiver: FeedCaregiver?, minutesAgo: Double, now: Date) -> FeedRotation.Entry {
        FeedRotation.Entry(loggedByID: caregiver?.id, loggedByName: caregiver?.name,
                           timestamp: now.addingTimeInterval(-minutesAgo * 60))
    }

    @Test func twoCaregiversAlternate() {
        let now = Date()
        let feeds = [feed(sam, minutesAgo: 180, now: now), feed(alex, minutesAgo: 10, now: now)]
        #expect(FeedRotation.next(members: [alex, sam], feeds: feeds) == sam)
    }

    @Test func repeatFeedsByOnePersonStillPassTheTurn() {
        let now = Date()
        let feeds = [feed(alex, minutesAgo: 300, now: now), feed(alex, minutesAgo: 120, now: now)]
        #expect(FeedRotation.next(members: [alex, sam], feeds: feeds) == sam)
    }

    @Test func threeCaregiversRoundRobin() {
        let now = Date()
        let feeds = [
            feed(alex, minutesAgo: 400, now: now),
            feed(sam, minutesAgo: 200, now: now),
            feed(kim, minutesAgo: 20, now: now),
        ]
        #expect(FeedRotation.next(members: [alex, sam, kim], feeds: feeds) == alex)
    }

    @Test func memberWhoHasNotFedGoesFirst() {
        let now = Date()
        let feeds = [feed(alex, minutesAgo: 400, now: now), feed(sam, minutesAgo: 20, now: now)]
        #expect(FeedRotation.next(members: [alex, sam, kim], feeds: feeds) == kim)
    }

    @Test func feedsAreMatchedInAnyOrder() {
        let now = Date()
        let feeds = [feed(alex, minutesAgo: 10, now: now), feed(sam, minutesAgo: 180, now: now)]
        #expect(FeedRotation.next(members: [alex, sam], feeds: feeds) == sam)
    }

    @Test func soloBabyHasNoTurn() {
        let now = Date()
        #expect(FeedRotation.next(members: [alex], feeds: [feed(alex, minutesAgo: 10, now: now)]) == nil)
    }

    @Test func noAttributedFeedsHasNoTurn() {
        let now = Date()
        #expect(FeedRotation.next(members: [alex, sam], feeds: []) == nil)
        #expect(FeedRotation.next(members: [alex, sam], feeds: [feed(nil, minutesAgo: 10, now: now)]) == nil)
    }

    @Test func matchesByNameWhenIDIsUnknown() {
        let now = Date()
        let byName = FeedRotation.Entry(loggedByID: "old-id", loggedByName: "Alex",
                                        timestamp: now.addingTimeInterval(-600))
        let earlier = feed(sam, minutesAgo: 120, now: now)
        #expect(FeedRotation.next(members: [alex, sam], feeds: [earlier, byName]) == sam)
    }

    @Test func reassignedFeedChangesTheTurn() {
        let now = Date()
        // Sam logged on Alex's phone, then corrected "Fed by" to Sam.
        let feeds = [feed(sam, minutesAgo: 200, now: now), feed(sam, minutesAgo: 10, now: now)]
        #expect(FeedRotation.next(members: [alex, sam], feeds: feeds) == alex)
    }
}
