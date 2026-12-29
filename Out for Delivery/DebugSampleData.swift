//
//  DebugSampleData.swift
//  Out for Delivery
//
//  DEBUG-only sample data, gated behind a launch argument the same way
//  `-InitializeCloudKitSchema` is (see PersistenceController). Nothing here compiles
//  into a release build, and nothing runs unless the argument is passed explicitly.
//
//  Its reason to exist: the Insights tab only becomes meaningful after roughly two
//  weeks of feeds, so there is otherwise no way to see — or review — the charts and
//  the adaptive reminder without actually waiting two weeks.
//
//  Run with:  -SeedSampleFeeds        seed ~14 days of feeds for the active baby
//             -SeedSampleSchedule X   seed one day for the schedule (see seedSchedule); pair
//                                     it with -ScheduleNow HH:mm to fix the time shown
//             -ResetSampleData        delete the sample baby and its feeds first
//
//  The generated pattern deliberately mirrors real newborn behavior: evening cluster
//  feeding, a long overnight stretch, and steady daytime spacing — so the by-hour
//  charts have something true-to-life to show.
//

#if DEBUG

import Foundation
import CoreData

enum DebugSampleData {
    private static let sampleBabyName = "Sample"

    /// Called once at launch. No-ops unless the launch argument is present.
    @MainActor
    static func seedIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        let scheduleDay = UserDefaults.standard.string(forKey: "SeedSampleSchedule")
        guard arguments.contains("-SeedSampleFeeds") || arguments.contains("-ResetSampleData")
                || scheduleDay != nil else { return }

        let context = PersistenceController.shared.viewContext
        if arguments.contains("-ResetSampleData") { reset(in: context) }
        if let scheduleDay { seedSchedule(scheduleDay, in: context) }
        guard arguments.contains("-SeedSampleFeeds") else { return }

        let baby = existingSampleBaby(in: context) ?? makeSampleBaby(in: context)
        guard FeedService.shared.feeds(for: baby.id).isEmpty else { return }

        let points = generateFeeds()
        for point in points {
            let feed = Feed(context: context)
            feed.id = UUID()
            feed.babyID = baby.id
            feed.baby = baby
            feed.timestamp = point.date
            feed.feedKind = point.kind
            feed.volume = point.volume
            if let minutes = point.minutes {
                feed.leftMinutes = minutes / 2
                feed.rightMinutes = minutes - minutes / 2
            }
        }

        for span in generateSleeps(between: points) {
            let sleep = Sleep(context: context)
            sleep.id = UUID()
            sleep.babyID = baby.id
            sleep.baby = baby
            sleep.startDate = span.start
            sleep.endDate = span.end
        }
        try? context.save()

        AppState.shared.mode = .newborn
        AppState.shared.activeBabyID = baby.id
    }

    // MARK: - Schedule days

    /// Today for a 6-month-old: `shortNap`, `napRunning`, `evening`, or nothing but
    /// feeds, as on a day when nobody logged sleep (`feedsOnly`, `feedsOnlyNight`).
    private static func seedSchedule(_ name: String, in context: NSManagedObjectContext) {
        let ounces = VolumeUnit.ounces
        AppState.shared.volumeUnit = ounces
        let baby = existingSampleBaby(in: context) ?? makeSampleBaby(in: context)
        baby.birthDate = Date().addingTimeInterval(-184 * 86_400)
        baby.defaultBottleVolumeML = ounces.toMilliliters(5)
        baby.dailyIntakeTarget = DailyIntakeTarget(minML: ounces.toMilliliters(24), maxML: ounces.toMilliliters(30))

        let clock = ScheduleClock(day: Date(), calendar: .current)
        func at(_ hour: Int, _ minute: Int = 0) -> Date { clock.date(atMinute: ScheduleConfig.clock(hour, minute)) }

        var sleeps: [(Date, Date?)] = []
        var feeds: [(Date, Double)] = []
        switch name {
        case "shortNap":
            sleeps = [(at(-5), at(6)), (at(8, 15), at(9))]
            feeds = [(at(6, 6), 5.7)]
        case "napRunning":
            sleeps = [(at(-5), at(7)), (at(10), at(11, 15)), (at(13, 50), nil)]
            feeds = [(at(7), 5), (at(11, 15), 4.5)]
        case "evening":
            sleeps = [(at(-5), at(6)), (at(8, 15), at(9)), (at(11, 30), at(13)), (at(15, 30), at(16, 15)), (at(18, 45), nil)]
            feeds = [(at(6, 6), 5.7), (at(9, 39), 3.7), (at(13, 8), 4.7), (at(16, 37), 3.5), (at(18, 15), 2.5)]
        case "feedsOnlyNight":
            feeds = [(at(7, 10), 5), (at(10, 30), 4.5), (at(14, 15), 4), (at(18, 30), 4.5)]
        default:
            feeds = [(at(7, 10), 5), (at(10, 30), 4.5)]
        }
        for (start, end) in sleeps {
            let sleep = Sleep(context: context)
            sleep.id = UUID()
            sleep.babyID = baby.id
            sleep.baby = baby
            sleep.startDate = start
            sleep.endDate = end
        }
        for (time, amount) in feeds {
            let feed = Feed(context: context)
            feed.id = UUID()
            feed.babyID = baby.id
            feed.baby = baby
            feed.timestamp = time
            feed.feedKind = .bottle
            feed.bottle = .formula
            feed.volume = ounces.toMilliliters(amount)
        }
        try? context.save()
        AppState.shared.mode = .newborn
        AppState.shared.activeBabyID = baby.id
    }

    // MARK: - Baby

    private static func existingSampleBaby(in context: NSManagedObjectContext) -> Baby? {
        let request = Baby.fetchRequest()
        request.predicate = NSPredicate(format: "name == %@", sampleBabyName)
        return (try? context.fetch(request))?.first
    }

    private static func makeSampleBaby(in context: NSManagedObjectContext) -> Baby {
        let baby = Baby(context: context)
        baby.id = UUID()
        baby.name = sampleBabyName
        baby.birthDate = Date().addingTimeInterval(-21 * 86_400)
        baby.createdAt = Date()
        try? context.save()
        return baby
    }

    private static func reset(in context: NSManagedObjectContext) {
        guard let baby = existingSampleBaby(in: context) else { return }
        for feed in FeedService.shared.feeds(for: baby.id) { context.delete(feed) }
        for sleep in SleepService.shared.sleeps(for: baby.id) { context.delete(sleep) }
        for meal in SolidMealService.shared.meals(for: baby.id) { context.delete(meal) }
        context.delete(baby)
        try? context.save()
    }

    // MARK: - Pattern

    /// Fourteen days of feeds shaped like a real newborn's day.
    ///
    /// Uses a fixed-seed generator rather than `Double.random` so repeated runs produce
    /// the same history — otherwise a chart that looked wrong could never be reproduced.
    private static func generateFeeds() -> [FeedPoint] {
        var random = SeededGenerator(seed: 20_260_726)
        let calendar = Calendar.current
        let now = Date()

        var points: [FeedPoint] = []
        var cursor = calendar.startOfDay(for: now.addingTimeInterval(-14 * 86_400))
        var index = 0

        while cursor < now {
            let hour = calendar.component(.hour, from: cursor)
            let gapHours: Double
            switch hour {
            case 18..<22:            // evening cluster feeding
                gapHours = .random(in: 1.0...1.6, using: &random)
            case 23..<24, 0..<5:     // overnight stretch
                gapHours = .random(in: 3.4...4.6, using: &random)
            default:                 // steady daytime spacing
                gapHours = .random(in: 2.2...3.1, using: &random)
            }

            index += 1
            // Every third feed is a bottle, so both kinds are represented.
            if index % 3 == 0 {
                points.append(FeedPoint(
                    date: cursor,
                    kind: .bottle,
                    volume: [60, 75, 90, 100].randomElement(using: &random).map(Double.init)
                ))
            } else {
                points.append(FeedPoint(
                    date: cursor,
                    kind: .breast,
                    minutes: Int.random(in: 14...26, using: &random)
                ))
            }
            cursor = cursor.addingTimeInterval(gapHours * 3_600)
        }
        return points
    }

    /// Sleeps derived from the feeds, so the two layers tell one consistent story.
    ///
    /// A newborn settles some time after a feed and wakes near the next one, so each
    /// sleep is fitted into the gap between consecutive feeds rather than generated
    /// independently. That reproduces the thing worth looking at on the raster: long
    /// unbroken overnight bands, short daytime naps, and almost no sleep through the
    /// evening cluster.
    private static func generateSleeps(between feeds: [FeedPoint]) -> [(start: Date, end: Date)] {
        var random = SeededGenerator(seed: 98_765_432)
        let calendar = Calendar.current
        var spans: [(start: Date, end: Date)] = []

        for (feed, next) in zip(feeds, feeds.dropFirst()) {
            let gap = next.date.timeIntervalSince(feed.date)
            let hour = calendar.component(.hour, from: feed.date)

            // Evening cluster: mostly awake and feeding, so skip about half of these.
            if (18..<22).contains(hour), Bool.random(using: &random) { continue }

            let settleMinutes = Double.random(in: 15...40, using: &random)
            let wakeBufferMinutes = Double.random(in: 5...25, using: &random)
            let start = feed.date.addingTimeInterval(settleMinutes * 60)
            let end = next.date.addingTimeInterval(-wakeBufferMinutes * 60)

            // Only worth recording if the baby actually got a stretch out of it.
            if end.timeIntervalSince(start) >= 20 * 60, gap > 40 * 60 {
                spans.append((start, end))
            }
        }
        return spans
    }

    /// Small deterministic PRNG (SplitMix64) so the sample history is reproducible.
    private struct SeededGenerator: RandomNumberGenerator {
        private var state: UInt64
        init(seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}

#endif
