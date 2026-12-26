//
//  SleepWakeTests.swift
//  Out for DeliveryTests
//
//  Covers `SleepService.wake` — the rule that logging a feed ends an in-progress sleep,
//  because a baby that's feeding isn't asleep.
//
//  Worth testing rather than eyeballing: it *writes* to a persisted record. Getting the
//  wake time wrong doesn't just look odd, it silently corrupts how long the baby is
//  recorded as having slept, which then feeds the totals and the raster.
//
//  Runs against an isolated in-memory store, so nothing here touches real data.
//

import Testing
import Foundation
import CoreData
@testable import Out_for_Delivery

/// Fixed reference point: 2026-01-15 12:00 UTC.
///
/// Anchored rather than using `Date()` so durations compare exactly — `Date()` carries
/// sub-microsecond fractions that survive the subtraction and make an exact equality
/// check fail against a value that prints identically.
private let now = Date(timeIntervalSince1970: 1_768_478_400)

@MainActor
@Suite("Feeding wakes a sleeping baby")
struct SleepWakeTests {

    /// A fresh in-memory stack per test, so tests can't see each other's babies.
    private func makeService() -> (service: SleepService, babyID: UUID) {
        let controller = PersistenceController(inMemory: true)
        let context = controller.viewContext
        let baby = Baby(context: context)
        baby.id = UUID()
        baby.name = "Test"
        baby.createdAt = now
        try? context.save()
        return (SleepService(context: context), baby.id)
    }

    @Test("A feed during a sleep ends it")
    func feedDuringSleepEndsIt() {
        let (service, babyID) = makeService()
        let start = now.addingTimeInterval(-3600)
        service.startSleep(for: babyID, at: start)
        #expect(service.isAsleep(for: babyID))

        service.wake(babyID, at: now)

        #expect(!service.isAsleep(for: babyID))
    }

    @Test("The sleep ends at the feed's own time, not at the moment it was logged")
    func wakeTimeIsTheFeedTime() {
        let (service, babyID) = makeService()
        let start = now.addingTimeInterval(-4 * 3600)
        // The baby woke at the 3 AM feed even if it was typed in at breakfast.
        let feedTime = start.addingTimeInterval(90 * 60)
        service.startSleep(for: babyID, at: start)

        service.wake(babyID, at: feedTime)

        let sleep = service.lastSleep(for: babyID)
        #expect(sleep?.endDate == feedTime)
        // Tolerance, not exact equality: `duration` is a subtraction of two Dates that
        // have round-tripped through the store, so it can land a hair off 5400.
        #expect(abs((sleep?.duration ?? 0) - 90 * 60) < 0.001)
    }

    @Test("Backfilling a feed from before the baby went down leaves the sleep alone")
    func earlierFeedDoesNotEndTheSleep() {
        let (service, babyID) = makeService()
        let start = now.addingTimeInterval(-3600)
        service.startSleep(for: babyID, at: start)

        // Logging a feed that happened *before* this sleep began says nothing about
        // whether the baby is awake now.
        service.wake(babyID, at: start.addingTimeInterval(-1800))

        #expect(service.isAsleep(for: babyID))
    }

    @Test("Waking an already-awake baby does nothing")
    func wakeWhileAwakeIsANoOp() {
        let (service, babyID) = makeService()
        let start = now.addingTimeInterval(-7200)
        service.startSleep(for: babyID, at: start)
        let ended = service.endSleep(for: babyID, at: start.addingTimeInterval(3600))

        #expect(service.wake(babyID, at: now) == nil)
        // The original wake time survives — a later feed must not overwrite it.
        #expect(ended?.endDate == start.addingTimeInterval(3600))
    }

    @Test("A dream feed leaves the baby asleep, and a daytime feed still ends the sleep")
    func nightFeedLeavesTheSleepOpen() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let (service, babyID) = makeService()
        // `now` is noon UTC, so this sleep starts at 7:30 PM the evening before.
        service.startSleep(for: babyID, at: now.addingTimeInterval(-16.5 * 3600))

        service.wakeForFeed(babyID, at: now.addingTimeInterval(-14 * 3600), calendar: utc)
        #expect(service.isAsleep(for: babyID))

        let morningFeed = now.addingTimeInterval(-5 * 3600)
        service.wakeForFeed(babyID, at: morningFeed, calendar: utc)
        #expect(service.lastSleep(for: babyID)?.endDate == morningFeed)
    }

    @Test("A sleep left open for days is closed by the next feed rather than running on")
    func staleOpenSleepIsClosed() {
        let (service, babyID) = makeService()
        service.startSleep(for: babyID, at: now.addingTimeInterval(-3 * 86_400))

        service.wake(babyID, at: now)

        #expect(!service.isAsleep(for: babyID))
    }
}
