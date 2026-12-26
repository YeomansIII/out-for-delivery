//
//  BabyPreferences.swift
//  Out for Delivery
//
//  Per-baby quick-select presets and entry defaults (Epic 16). Each baby settles
//  into typical volumes, durations, and content, so the common case should be one
//  tap. These are stored on `Baby` as compact comma-separated strings for CloudKit
//  safety; this file is the typed API the editors and the preferences screen use.
//
//  Presets are convenience only: they speed up entry and never change what a saved
//  record means. With nothing configured, a baby falls back to seeded, unit-derived
//  defaults (story 16.9), so the quick-selects are useful immediately with no setup.
//
//  Volume presets/defaults are canonical milliliters; pump durations are whole
//  minutes. Because presets are stored in canonical ml, switching the app-wide unit
//  simply re-displays the same amounts converted — no migration needed.
//

import Foundation

/// Seed defaults and (de)serialization for the per-baby presets stored on `Baby`.
enum BabyPreferences {
    /// Max quick-select chips kept per group. Matches the three-chip editor layout
    /// and keeps the stored string bounded.
    static let maxPresets = 5

    // MARK: Seeded fallbacks (story 16.9)

    /// Bottle-volume chips to show when a baby has no custom set, derived from the
    /// entry unit's common amounts (mirrors the amounts the editor used pre-Epic-16).
    static func defaultBottleVolumesML(unit: VolumeUnit) -> [Double] {
        let values: [Double] = unit == .ounces ? [2, 3, 4] : [60, 90, 120]
        return values.map { unit.toMilliliters($0) }
    }

    /// Pump-volume chips to show when a baby has no custom set (combined totals).
    static func defaultPumpVolumesML(unit: VolumeUnit) -> [Double] {
        let values: [Double] = unit == .ounces ? [2, 4, 6] : [60, 120, 180]
        return values.map { unit.toMilliliters($0) }
    }

    /// Pump-duration chips (whole minutes) to show when a baby has no custom set.
    static let defaultPumpDurations: [Int] = [15, 20, 25]

    // MARK: Encoding

    static func encode(doubles values: [Double]) -> String {
        values.map { String($0) }.joined(separator: ",")
    }

    static func encode(ints values: [Int]) -> String {
        values.map(String.init).joined(separator: ",")
    }

    /// Decodes a stored double list, dropping malformed or non-positive entries.
    /// Returns nil when the raw string is nil/empty so callers fall back to seeds.
    static func decodeDoubles(_ raw: String?) -> [Double]? {
        guard let raw, !raw.isEmpty else { return nil }
        let values = raw
            .split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            .filter { $0 > 0 }
        return values.isEmpty ? nil : values
    }

    /// Decodes a stored integer list, dropping malformed or non-positive entries.
    static func decodeInts(_ raw: String?) -> [Int]? {
        guard let raw, !raw.isEmpty else { return nil }
        let values = raw
            .split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            .filter { $0 > 0 }
        return values.isEmpty ? nil : values
    }

    /// Encodes the hidden quick actions in canonical order (story 16.11).
    static func encode(actions: Set<QuickAction>) -> String {
        QuickAction.allCases
            .filter(actions.contains)
            .map(\.rawValue)
            .joined(separator: ",")
    }

    /// Decodes a stored quick-action list, dropping raws this build does not know.
    /// An empty result means "hide nothing", which is the default.
    static func decodeActions(_ raw: String?) -> Set<QuickAction> {
        guard let raw, !raw.isEmpty else { return [] }
        return Set(raw
            .split(separator: ",")
            .compactMap { QuickAction(rawValue: $0.trimmingCharacters(in: .whitespaces)) })
    }
}

// MARK: - Daily intake target

/// A caregiver-entered range for how much a baby drinks from bottles in a day, in
/// canonical milliliters (e.g. the 16–24 oz a pediatrician gave). The app never
/// suggests the numbers; it only compares today's logged bottle amounts with them.
struct DailyIntakeTarget: Equatable {
    let minML: Double
    let maxML: Double

    /// Totals within this many ml of a range edge count as on the edge, so an amount
    /// converted from ounces does not miss the range by a rounding error.
    static let toleranceML = 0.5

    /// nil when no target is set (a stored 0) or the range is backwards.
    init?(minML: Double, maxML: Double) {
        guard minML > 0, maxML >= minML else { return nil }
        self.minML = minML
        self.maxML = maxML
    }

    enum Status: Equatable {
        case below(shortML: Double)
        case within
        case above(overML: Double)
    }

    func status(totalML: Double) -> Status {
        if totalML < minML - Self.toleranceML { return .below(shortML: minML - totalML) }
        if totalML > maxML + Self.toleranceML { return .above(overML: totalML - maxML) }
        return .within
    }

    /// The amount at the fill bar's right edge: a little past the top of the range, so
    /// the range never sits flush against the end, or today's total if it is larger.
    func scaleML(totalML: Double) -> Double {
        max(maxML * 1.15, totalML)
    }

    /// The sum of every logged amount on `day`'s calendar day. Nursing feeds carry no
    /// amount, so in practice this is the bottle intake.
    static func totalML(
        _ feeds: [(timestamp: Date, volume: Double?)],
        on day: Date,
        calendar: Calendar = .current
    ) -> Double {
        feeds
            .filter { calendar.isDate($0.timestamp, inSameDayAs: day) }
            .reduce(0) { $0 + ($1.volume ?? 0) }
    }
}

// MARK: - Typed accessors on Baby

extension Baby {
    /// The effective bottle-volume quick-select chips (canonical ml): the baby's
    /// custom set, or the seeded, unit-derived defaults. Story 16.1 / 16.9.
    func bottleVolumePresetsML(unit: VolumeUnit) -> [Double] {
        BabyPreferences.decodeDoubles(bottleVolumePresetsRaw)
            ?? BabyPreferences.defaultBottleVolumesML(unit: unit)
    }

    /// The effective pump-volume quick-select chips (canonical ml). Story 16.5 / 16.9.
    func pumpVolumePresetsML(unit: VolumeUnit) -> [Double] {
        BabyPreferences.decodeDoubles(pumpVolumePresetsRaw)
            ?? BabyPreferences.defaultPumpVolumesML(unit: unit)
    }

    /// The effective pump-duration quick-select chips (whole minutes). Story 16.4 / 16.9.
    func pumpDurationPresets() -> [Int] {
        BabyPreferences.decodeInts(pumpDurationPresetsRaw)
            ?? BabyPreferences.defaultPumpDurations
    }

    /// Whether a custom bottle-volume set has been saved (vs. showing seeds).
    var hasCustomBottleVolumePresets: Bool {
        BabyPreferences.decodeDoubles(bottleVolumePresetsRaw) != nil
    }

    var hasCustomPumpVolumePresets: Bool {
        BabyPreferences.decodeDoubles(pumpVolumePresetsRaw) != nil
    }

    var hasCustomPumpDurationPresets: Bool {
        BabyPreferences.decodeInts(pumpDurationPresetsRaw) != nil
    }

    /// Default bottle volume pre-filled on a new bottle feed (canonical ml), or nil
    /// when none is set (stored as 0). Story 16.2.
    var defaultBottleVolumeML: Double? {
        get { defaultBottleVolume > 0 ? defaultBottleVolume : nil }
        set { defaultBottleVolume = newValue ?? 0 }
    }

    /// Default bottle content pre-selected on a new bottle feed. Story 16.3.
    var defaultBottleContent: BottleContent? {
        get { defaultBottleContentRaw.flatMap(BottleContent.init(rawValue:)) }
        set { defaultBottleContentRaw = newValue?.rawValue }
    }

    /// Default feed kind a new feed opens to (bottle vs breast). Story 16.6.
    var defaultFeedKind: FeedKind? {
        get { defaultFeedKindRaw.flatMap(FeedKind.init(rawValue:)) }
        set { defaultFeedKindRaw = newValue?.rawValue }
    }

    /// Home-screen quick actions the caregiver hid. Empty — the default for every
    /// existing and new baby — means every action shows. Story 16.11.
    var hiddenQuickActions: Set<QuickAction> {
        get { BabyPreferences.decodeActions(hiddenQuickActionsRaw) }
        set {
            hiddenQuickActionsRaw = newValue.isEmpty
                ? nil
                : BabyPreferences.encode(actions: newValue)
        }
    }

    /// The daily bottle-intake range shown as a fill bar on Home, or nil when none is set.
    var dailyIntakeTarget: DailyIntakeTarget? {
        get { DailyIntakeTarget(minML: dailyIntakeTargetMin, maxML: dailyIntakeTargetMax) }
        set {
            dailyIntakeTargetMin = newValue?.minML ?? 0
            dailyIntakeTargetMax = newValue?.maxML ?? 0
        }
    }

    /// The Home-screen quick actions to show, in canonical order.
    var visibleQuickActions: [QuickAction] {
        let hidden = hiddenQuickActions
        return QuickAction.allCases.filter { !hidden.contains($0) }
    }
}
