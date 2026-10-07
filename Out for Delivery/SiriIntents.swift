//
//  SiriIntents.swift
//  Out for Delivery
//
//  Siri and Shortcuts actions. These intents live in the app target only, so they
//  run in the app's process and call the same services the UI uses (FeedService,
//  NursingSession, DiaperService, SleepService, PumpService, ContractionService). A
//  record logged by voice is identical to one logged by tap.
//
//  Each baby-scoped intent takes an optional Baby. When the caregiver does not name
//  one, the intent uses the active baby (the one Home shows). Spoken replies keep the
//  numbers exact and literal, like the rest of the app, and only report what was
//  logged — they never tell the caregiver what to do.
//
//  The spoken phrases that trigger these intents are in AppShortcuts.swift.
//

import AppIntents
import Foundation
import CoreData

// MARK: - Baby entity

/// A baby, as Siri and Shortcuts see it. A value snapshot of the Core Data `Baby`, so
/// it can cross into the system without carrying a managed object.
struct BabyEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Baby"
    static let defaultQuery = BabyQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    init(_ baby: Baby) {
        id = baby.id
        name = baby.spokenName
    }
}

struct BabyQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [BabyEntity] {
        IntentBabies.all().filter { identifiers.contains($0.id) }.map(BabyEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [BabyEntity] {
        IntentBabies.all()
            .filter { $0.name.localizedCaseInsensitiveContains(string) }
            .map(BabyEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [BabyEntity] {
        IntentBabies.all().map(BabyEntity.init)
    }

    /// The active baby, so Shortcuts pre-fills the one Home shows.
    @MainActor
    func defaultResult() async -> BabyEntity? {
        IntentBabies.active().map(BabyEntity.init)
    }
}

/// Resolves which baby an intent acts on.
enum IntentBabies {
    /// Non-archived babies, oldest profile first (the order the baby picker uses).
    static func all() -> [Baby] {
        let request = Baby.fetchRequest()
        request.predicate = NSPredicate(format: "isArchived == NO")
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]
        return (try? PersistenceController.shared.viewContext.fetch(request)) ?? []
    }

    /// The active baby, falling back to the first baby (as `NewbornModeView` does).
    static func active() -> Baby? {
        let babies = all()
        return babies.first { $0.id == AppState.shared.activeBabyID } ?? babies.first
    }

    /// The named baby, or the active baby when none is named.
    static func resolve(_ entity: BabyEntity?) throws -> Baby {
        if let entity {
            guard let baby = all().first(where: { $0.id == entity.id }) else {
                throw SiriIntentError.babyNotFound
            }
            return baby
        }
        guard let baby = active() else { throw SiriIntentError.noBaby }
        return baby
    }
}

enum IntentInput {
    /// An amount in canonical milliliters: the one the caregiver gave (in the app's
    /// volume unit), else `fallbackML` (a default the caregiver set), else one Siri
    /// asks for.
    @MainActor
    static func milliliters(
        _ amount: Double?,
        _ parameter: IntentParameter<Double?>,
        unit: VolumeUnit,
        fallbackML: Double? = nil
    ) async throws -> Double {
        let prompt: IntentDialog = "How many \(unit.spokenPlural)?"
        let value: Double
        if let amount {
            value = amount
        } else if let fallbackML {
            return fallbackML
        } else {
            value = try await parameter.requestValue(prompt)
        }
        guard value.isFinite, value >= 0 else { throw parameter.needsValueError(prompt) }
        return unit.toMilliliters(value)
    }
}

enum SiriIntentError: Error, CustomLocalizedStringResourceConvertible {
    case noBaby
    case babyNotFound
    case nursingOtherBaby(String)
    case notNursing

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noBaby: "There is no baby profile yet. Add a baby in the app first."
        case .babyNotFound: "That baby is not in the app."
        case .nursingOtherBaby(let name): "A nursing feed for \(name) is already in progress."
        case .notNursing: "No nursing feed is in progress."
        }
    }
}

// MARK: - Enums Siri can match

extension NursingSide: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Side"
    static let caseDisplayRepresentations: [NursingSide: DisplayRepresentation] = [
        .left: "Left",
        .right: "Right",
    ]
}

extension DiaperKind: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Diaper"
    static let caseDisplayRepresentations: [DiaperKind: DisplayRepresentation] = [
        .wet: DisplayRepresentation(title: "Wet", synonyms: ["pee", "wee"]),
        .dirty: DisplayRepresentation(title: "Dirty", synonyms: ["poopy", "poop", "poo", "soiled"]),
        .both: DisplayRepresentation(title: "Wet and dirty", synonyms: ["both", "mixed"]),
    ]
}

extension FeedKind: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Feed Type"
    static let caseDisplayRepresentations: [FeedKind: DisplayRepresentation] = [
        .bottle: DisplayRepresentation(title: "Bottle", synonyms: ["bottle feed"]),
        .breast: DisplayRepresentation(title: "Nursing", synonyms: ["breast", "breastfeeding", "breast feed"]),
        .unspecified: "Other",
    ]
}

extension BottleContent: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Bottle Contents"
    static let caseDisplayRepresentations: [BottleContent: DisplayRepresentation] = [
        .formula: "Formula",
        .breastMilk: DisplayRepresentation(title: "Breast milk", synonyms: ["expressed milk", "pumped milk"]),
    ]
}

// MARK: - Feeds

/// Starts a feed of the baby's default type — the same type the Home "Feed" button
/// opens to (story 16.6). A bottle or "other" feed is an instant event, so it is
/// logged now, with the baby's default amount and contents (stories 16.2, 16.3).
/// Nursing is timed, so it starts the nursing timer instead. A spoken type, side,
/// amount, or contents overrides the default.
struct StartFeedIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Feed"
    static let description = IntentDescription(
        "Starts a feed of the baby's default type. A bottle feed is logged now with the default amount. Nursing starts the nursing timer."
    )

    @Parameter(title: "Baby")
    var baby: BabyEntity?

    @Parameter(title: "Type", description: "When empty, uses the baby's default feed type.")
    var kind: FeedKind?

    @Parameter(title: "Side", description: "Nursing only. When empty, the app suggests one.")
    var side: NursingSide?

    @Parameter(
        title: "Amount",
        description: "Bottle only, in the volume unit set in the app. When empty, uses the baby's default amount."
    )
    var amount: Double?

    @Parameter(title: "Contents", description: "Bottle only. When empty, uses the baby's default contents.")
    var contents: BottleContent?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let baby = try IntentBabies.resolve(baby)
        // A spoken side only makes sense for nursing.
        let kind: FeedKind = side != nil ? .breast : (kind ?? baby.defaultFeedKind ?? .bottle)

        let text: String
        switch kind {
        case .breast:
            text = try Self.startNursing(baby, side: side)
        case .bottle:
            // The default amount is one the caregiver set. With no default, ask
            // rather than log a number nobody gave.
            let ml = try await IntentInput.milliliters(
                amount, $amount,
                unit: AppState.shared.volumeUnit,
                fallbackML: baby.defaultBottleVolumeML
            )
            let feed = FeedService.shared.addFeed(
                for: baby.id,
                kind: .bottle,
                volume: ml,
                bottle: contents ?? baby.defaultBottleContent
            )
            text = "For \(baby.spokenName), logged \(Spoken.feed(feed))."
        case .unspecified:
            let feed = FeedService.shared.addFeed(for: baby.id, kind: .unspecified)
            text = "For \(baby.spokenName), logged \(Spoken.feed(feed))."
        }
        return .result(dialog: "\(text)")
    }

    /// Starts (or resumes) the nursing timer. This is the same in-memory session the
    /// nursing screen shows, and Home shows a card while it runs.
    @MainActor
    private static func startNursing(_ baby: Baby, side: NursingSide?) throws -> String {
        let session = NursingSession.shared
        let name = baby.spokenName

        if session.startedAt != nil, let owner = session.babyID, owner != baby.id {
            let ownerName = FeedService.shared.baby(with: owner)?.spokenName ?? "another baby"
            throw SiriIntentError.nursingOtherBaby(ownerName)
        }

        // Already counting on the requested side (or no side asked for): leave it be.
        if let active = session.activeSide, side == nil || side == active {
            let total = Spoken.minutesSoFar(session.totalSeconds)
            return "\(name) is already nursing on the \(active.spokenLabel) side, \(total)."
        }

        let start = side ?? defaultSide(for: baby, session: session)
        let verb = session.isRunning ? "Switched" : (session.hasContent ? "Resumed" : "Started")
        session.start(start, for: baby.id)
        return "\(verb) nursing \(name) on the \(start.spokenLabel) side."
    }

    /// A paused session resumes on the side with less time so far. A new session
    /// starts on the side the nursing screen suggests (story 8.3).
    @MainActor
    private static func defaultSide(for baby: Baby, session: NursingSession) -> NursingSide {
        if session.hasContent {
            return session.seconds(for: .right) < session.seconds(for: .left) ? .right : .left
        }
        let lastNursing = FeedService.shared.feeds(for: baby.id).last { $0.feedKind == .breast }
        return NursingSession.suggestedStartSide(lastNursingFeed: lastNursing)
    }
}

/// Moves the running (or paused) nursing session to the other side.
struct SwitchNursingSideIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Nursing Side"
    static let description = IntentDescription("Switches the nursing timer to the other side.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let session = NursingSession.shared
        guard session.hasContent, let babyID = session.babyID else { throw SiriIntentError.notNursing }

        // A paused session has no active side; switch away from the side used most.
        let from = session.activeSide
            ?? (session.seconds(for: .left) >= session.seconds(for: .right) ? .left : .right)
        let to = from.opposite
        let fromSoFar = Spoken.minutes(session.seconds(for: from))
        session.start(to, for: babyID)
        return .result(dialog: "Switched to the \(to.spokenLabel) side. The \(from.spokenLabel) side had \(fromSoFar).")
    }
}

/// Stops the nursing timer and saves the session as one breast feed — the same path
/// as "Stop & save" on the nursing screen.
struct StopFeedIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Nursing Feed"
    static let description = IntentDescription("Stops the nursing timer and saves the feed.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let session = NursingSession.shared
        guard session.hasContent, let babyID = session.babyID else { throw SiriIntentError.notNursing }
        guard let baby = FeedService.shared.baby(with: babyID) else {
            // The session's baby was deleted. Nothing can own the feed.
            session.reset()
            throw SiriIntentError.babyNotFound
        }

        let result = session.commit()
        let feed = FeedService.shared.addFeed(
            for: baby.id,
            timestamp: result.startedAt,
            kind: .breast,
            leftMinutes: result.leftMinutes,
            rightMinutes: result.rightMinutes
        )
        session.reset()

        let sides = Spoken.nursingSides(feed)
        let detail = sides.isEmpty ? "" : ": \(sides)"
        return .result(dialog: "Saved a nursing feed for \(baby.spokenName)\(detail).")
    }
}

// MARK: - Last feed

struct LastFeedIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Last Feed"
    static let description = IntentDescription("Tells you when the baby last fed and what the feed was.")

    @Parameter(title: "Baby")
    var baby: BabyEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let baby = try IntentBabies.resolve(baby)
        let name = baby.spokenName
        var text: String
        if let last = FeedService.shared.lastFeed(for: baby.id) {
            let ago = Spoken.elapsed(Date().timeIntervalSince(last.timestamp))
            text = "\(name)'s last feed was \(ago) ago, at \(TimeFormatting.clock(last.timestamp)). "
                + "It was \(Spoken.feed(last))."
        } else {
            text = "There are no feeds logged for \(name) yet."
        }

        let session = NursingSession.shared
        if session.hasContent, session.babyID == baby.id {
            text += " A nursing feed is in progress, \(Spoken.minutesSoFar(session.totalSeconds))."
        }
        return .result(dialog: "\(text)")
    }
}

// MARK: - Diapers

struct LogDiaperIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Diaper Change"
    static let description = IntentDescription("Logs a diaper change now.")

    @Parameter(title: "Baby")
    var baby: BabyEntity?

    @Parameter(title: "Diaper", requestValueDialog: "Was it wet, dirty, or both?")
    var kind: DiaperKind

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let baby = try IntentBabies.resolve(baby)
        DiaperService.shared.addDiaper(for: baby.id, kind: kind)
        return .result(dialog: "Logged a \(kind.spokenLabel) diaper for \(baby.spokenName).")
    }
}

struct LastDiaperIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Last Diaper Change"
    static let description = IntentDescription(
        "Tells you when the last diaper change was, and today's wet and dirty counts."
    )

    @Parameter(title: "Baby")
    var baby: BabyEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let baby = try IntentBabies.resolve(baby)
        let name = baby.spokenName
        guard let last = DiaperService.shared.lastDiaper(for: baby.id) else {
            return .result(dialog: "There are no diaper changes logged for \(name) yet.")
        }
        let ago = Spoken.elapsed(Date().timeIntervalSince(last.timestamp))
        let today = DiaperService.shared.todayCounts(for: baby.id)
        return .result(dialog: """
            \(name)'s last diaper change was \(ago) ago, at \(TimeFormatting.clock(last.timestamp)). \
            It was \(last.diaperKind.spokenLabel). Today: \(today.wet) wet, \(today.dirty) dirty.
            """)
    }
}

// MARK: - Sleep

struct StartSleepIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Baby Asleep"
    static let description = IntentDescription("Starts a sleep session now.")

    @Parameter(title: "Baby")
    var baby: BabyEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let baby = try IntentBabies.resolve(baby)
        let name = baby.spokenName
        if let open = SleepService.shared.currentSleep(for: baby.id) {
            return .result(dialog: "\(name) has been asleep since \(TimeFormatting.clock(open.startDate)).")
        }
        let sleep = SleepService.shared.startSleep(for: baby.id)
        return .result(dialog: "Logged \(name) as asleep at \(TimeFormatting.clock(sleep.startDate)).")
    }
}

struct EndSleepIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Baby Awake"
    static let description = IntentDescription("Ends the sleep session in progress.")

    @Parameter(title: "Baby")
    var baby: BabyEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let baby = try IntentBabies.resolve(baby)
        let name = baby.spokenName
        guard let sleep = SleepService.shared.endSleep(for: baby.id), let duration = sleep.duration else {
            return .result(dialog: "\(name) is not logged as asleep.")
        }
        return .result(dialog: "Logged \(name) as awake. \(name) slept for \(Spoken.elapsed(duration)).")
    }
}

// MARK: - Pump

struct LogPumpIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Pump Session"
    static let description = IntentDescription(
        "Logs a pump session now. The amount uses the volume unit set in the app."
    )

    @Parameter(title: "Baby")
    var baby: BabyEntity?

    @Parameter(title: "Amount", description: "Total for both sides, in the volume unit set in the app.")
    var amount: Double?

    @Parameter(title: "Minutes")
    var minutes: Int?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let baby = try IntentBabies.resolve(baby)
        let unit = AppState.shared.volumeUnit
        let ml = try await IntentInput.milliliters(amount, $amount, unit: unit)
        let duration = minutes.flatMap { $0 > 0 ? TimeInterval($0 * 60) : nil }

        PumpService.shared.addPump(for: baby.id, combinedVolume: ml, duration: duration)

        var detail = Spoken.volume(ml, unit: unit)
        if let minutes, minutes > 0 { detail += ", \(Spoken.count(minutes, "minute"))" }
        return .result(dialog: "Logged a pump session for \(baby.spokenName): \(detail).")
    }
}

// MARK: - Contractions (labor mode)

/// Starts a contraction when resting, or stops the one in progress. Same action as
/// the Live Activity button, with a spoken reply. A `LiveActivityIntent` so it can
/// start the contraction Live Activity while the app is in the background.
struct ContractionSiriIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Start or Stop Contraction"
    static let description = IntentDescription(
        "Starts timing a contraction, or stops the one in progress."
    )

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let service = ContractionService.shared
        service.toggle()
        if let start = service.snapshot.currentStart {
            return .result(dialog: "Contraction started at \(TimeFormatting.clock(start)).")
        }
        guard let duration = service.snapshot.lastDuration else {
            return .result(dialog: "Contraction stopped.")
        }
        return .result(dialog: "Contraction stopped. It lasted \(Spoken.duration(duration)).")
    }
}

// MARK: - Spoken text

/// Text built for Siri to read aloud. Units are spelled out ("milliliters", not
/// "ml"), and values keep the same precision the app shows.
enum Spoken {
    /// "2 hours, 15 minutes" or "less than a minute". Whole minutes, truncated like
    /// the app's "time since" readouts.
    static func elapsed(_ interval: TimeInterval) -> String {
        let minutes = Int(max(0, interval)) / 60
        guard minutes > 0 else { return "less than a minute" }
        return Duration.seconds(minutes * 60)
            .formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 2))
    }

    /// "52 seconds" or "1 minute, 5 seconds", for a contraction's length.
    static func duration(_ interval: TimeInterval) -> String {
        Duration.seconds(Int(max(0, interval).rounded()))
            .formatted(.units(allowed: [.minutes, .seconds], width: .wide))
    }

    /// Whole minutes, rounded the way a saved nursing feed rounds them.
    static func minutes(_ seconds: TimeInterval) -> String {
        count(Int((max(0, seconds) / 60).rounded()), "minute")
    }

    /// "6 minutes so far" for a session still in progress.
    static func minutesSoFar(_ seconds: TimeInterval) -> String {
        "\(minutes(seconds)) so far"
    }

    static func count(_ value: Int, _ noun: String) -> String {
        "\(value) \(noun)\(value == 1 ? "" : "s")"
    }

    /// "90 milliliters" or "2.5 ounces", at the precision the app displays.
    static func volume(_ milliliters: Double, unit: VolumeUnit) -> String {
        let value = unit.fromMilliliters(milliliters)
        switch unit {
        case .milliliters:
            return count(Int(value.rounded()), "milliliter")
        case .ounces:
            let tenths = (value * 10).rounded() / 10
            if tenths == tenths.rounded() { return count(Int(tenths), "ounce") }
            return String(format: "%.1f ounces", tenths)
        }
    }

    /// "left 10 minutes, right 8 minutes"; empty when no side has minutes.
    static func nursingSides(_ feed: Feed) -> String {
        var sides: [String] = []
        if let left = feed.leftMinutes, left > 0 { sides.append("left \(count(left, "minute"))") }
        if let right = feed.rightMinutes, right > 0 { sides.append("right \(count(right, "minute"))") }
        return sides.joined(separator: ", ")
    }

    /// "a bottle feed, 90 milliliters of formula", "a nursing feed, left 10 minutes",
    /// or "a feed".
    static func feed(_ feed: Feed) -> String {
        switch feed.feedKind {
        case .bottle:
            let amount = feed.volume.map { volume($0, unit: AppState.shared.volumeUnit) }
            let content = feed.bottle?.label.lowercased()
            switch (amount, content) {
            case let (amount?, content?): return "a bottle feed, \(amount) of \(content)"
            case let (amount?, nil): return "a bottle feed, \(amount)"
            case let (nil, content?): return "a bottle feed of \(content)"
            case (nil, nil): return "a bottle feed"
            }
        case .breast:
            let sides = nursingSides(feed)
            return sides.isEmpty ? "a nursing feed" : "a nursing feed, \(sides)"
        case .unspecified:
            return "a feed"
        }
    }
}

extension Baby {
    /// The name Siri says. A blank name reads as "Baby", like the feed clock.
    var spokenName: String { name.isEmpty ? "Baby" : name }
}

private extension NursingSide {
    var spokenLabel: String { label.lowercased() }
}

private extension DiaperKind {
    var spokenLabel: String {
        switch self {
        case .wet: "wet"
        case .dirty: "dirty"
        case .both: "wet and dirty"
        }
    }
}

private extension VolumeUnit {
    var spokenPlural: String { self == .milliliters ? "milliliters" : "ounces" }
}
