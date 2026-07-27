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
        guard arguments.contains("-SeedSampleFeeds") || arguments.contains("-ResetSampleData") else { return }

        let context = PersistenceController.shared.viewContext
        if arguments.contains("-ResetSampleData") { reset(in: context) }
        guard arguments.contains("-SeedSampleFeeds") else { return }

        let baby = existingSampleBaby(in: context) ?? makeSampleBaby(in: context)
        guard FeedService.shared.feeds(for: baby.id).isEmpty else { return }

        for point in generateFeeds() {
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
