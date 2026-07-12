//
//  FeedReminderTests.swift
//  Out for DeliveryTests
//
//  Covers the pure feed-on-demand reminder timing (FeedMath). The scheduling
//  itself (AlarmKit) and SwiftData persistence are validated on-device.
//

import Testing
import Foundation
@testable import Out_for_Delivery

struct FeedReminderTests {

    private let threeHours: TimeInterval = 3 * 60 * 60

    @Test func freshFeedArmsFullInterval() {
        let now = Date()
        let remaining = FeedMath.remainingUntilFire(lastFeed: now, interval: threeHours, now: now)
        #expect(remaining == threeHours)
    }

    @Test func loggingBeforeLapseResetsToFullIntervalFromLatestFeed() {
        let now = Date()
        // A feed logged 30 minutes ago should leave 2h30m on a 3h reminder...
        let earlier = now.addingTimeInterval(-30 * 60)
        #expect(FeedMath.remainingUntilFire(lastFeed: earlier, interval: threeHours, now: now) == threeHours - 30 * 60)

        // ...and a brand-new feed (now) resets it back to the full interval.
        #expect(FeedMath.remainingUntilFire(lastFeed: now, interval: threeHours, now: now) == threeHours)
    }

    @Test func overdueFeedClampsToMinimumRatherThanSkipping() {
        let now = Date()
        let longAgo = now.addingTimeInterval(-5 * 60 * 60) // 5h ago, past a 3h reminder
        let remaining = FeedMath.remainingUntilFire(lastFeed: longAgo, interval: threeHours, now: now, minimum: 1)
        #expect(remaining == 1)
    }

    @Test func noFeedYetCountsFromNow() {
        let now = Date()
        let fire = FeedMath.reminderFireDate(lastFeed: nil, interval: threeHours, now: now)
        #expect(fire == now.addingTimeInterval(threeHours))
    }

    @Test func fireDateIsLastFeedPlusInterval() {
        let last = Date(timeIntervalSince1970: 1_000_000)
        let fire = FeedMath.reminderFireDate(lastFeed: last, interval: threeHours, now: Date())
        #expect(fire == last.addingTimeInterval(threeHours))
    }
}

/// Covers the pure arm/suppress decision shared by the scheduler and the reminder UI.
struct FeedReminderDecisionTests {

    private let threeHours: TimeInterval = 3 * 60 * 60
    private let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func disabledSuppresses() {
        #expect(FeedMath.reminderDecision(
            enabled: false, archived: false, lastFeed: now,
            interval: threeHours, acknowledgedAt: nil, now: now) == .suppress)
    }

    @Test func archivedSuppresses() {
        #expect(FeedMath.reminderDecision(
            enabled: true, archived: true, lastFeed: now,
            interval: threeHours, acknowledgedAt: nil, now: now) == .suppress)
    }

    @Test func freshFeedArmsFullInterval() {
        let d = FeedMath.reminderDecision(
            enabled: true, archived: false, lastFeed: now,
            interval: threeHours, acknowledgedAt: nil, now: now)
        #expect(d == .arm(fireDate: now.addingTimeInterval(threeHours), remaining: threeHours))
    }

    @Test func noFeedYetArmsFromNow() {
        let d = FeedMath.reminderDecision(
            enabled: true, archived: false, lastFeed: nil,
            interval: threeHours, acknowledgedAt: nil, now: now)
        #expect(d == .arm(fireDate: now.addingTimeInterval(threeHours), remaining: threeHours))
    }

    @Test func overdueWindowSuppresses() {
        let longAgo = now.addingTimeInterval(-5 * 60 * 60) // fire time already passed
        #expect(FeedMath.reminderDecision(
            enabled: true, archived: false, lastFeed: longAgo,
            interval: threeHours, acknowledgedAt: nil, now: now) == .suppress)
    }

    @Test func acknowledgedCurrentWindowSuppresses() {
        // Feed 1h ago → fires in 2h. Ack at/after that fire time suppresses it.
        let last = now.addingTimeInterval(-60 * 60)
        let fire = last.addingTimeInterval(threeHours)
        #expect(FeedMath.reminderDecision(
            enabled: true, archived: false, lastFeed: last,
            interval: threeHours, acknowledgedAt: fire, now: now) == .suppress)
        #expect(FeedMath.reminderDecision(
            enabled: true, archived: false, lastFeed: last,
            interval: threeHours, acknowledgedAt: fire.addingTimeInterval(60), now: now) == .suppress)
    }

    @Test func newerFeedAfterAckReArms() {
        // A stale acknowledgment then a feed logged now → new fire time is past the
        // ack, so it arms again.
        let staleAck = now.addingTimeInterval(-10 * 60)
        let d = FeedMath.reminderDecision(
            enabled: true, archived: false, lastFeed: now,
            interval: threeHours, acknowledgedAt: staleAck, now: now)
        #expect(d == .arm(fireDate: now.addingTimeInterval(threeHours), remaining: threeHours))
    }

    @Test func ackBeforeFireDoesNotSuppress() {
        // Feed now → fires now+3h; an ack an hour from now is still before the fire.
        let ack = now.addingTimeInterval(60 * 60)
        if case .arm = FeedMath.reminderDecision(
            enabled: true, archived: false, lastFeed: now,
            interval: threeHours, acknowledgedAt: ack, now: now) {
            // expected
        } else {
            Issue.record("expected .arm")
        }
    }
}
