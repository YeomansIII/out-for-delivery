//
//  ScheduleSettings.swift
//  Out for Delivery
//
//  What a baby stores for the daily schedule (Epic 17): the few settings a caregiver
//  can change, and today's own facts (a corrected wake time, a nap that did not happen).
//  Both live on `Baby` as small JSON strings, so they sync with the baby's share.
//

import Foundation
import CoreData

/// The schedule settings a caregiver can change. Everything else in `ScheduleConfig`
/// follows from these.
nonisolated struct ScheduleSettings: Codable, Equatable, Sendable {
    /// nil until a caregiver chooses; the schedule then shows by the baby's age.
    var isOn: Bool?
    var napCount = 3
    var daySleepCapMinutes = 180
    /// The latest usual bedtime, in minutes after midnight.
    var bedtime = ScheduleConfig.clock(19, 30)
    var dreamFeedEnabled = true

    init() {}

    /// Missing values keep their defaults, so a setting added later does not make the
    /// ones saved by an older build unreadable.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ScheduleSettings()
        isOn = try values.decodeIfPresent(Bool.self, forKey: .isOn)
        napCount = try values.decodeIfPresent(Int.self, forKey: .napCount) ?? defaults.napCount
        daySleepCapMinutes = try values.decodeIfPresent(Int.self, forKey: .daySleepCapMinutes) ?? defaults.daySleepCapMinutes
        bedtime = try values.decodeIfPresent(Int.self, forKey: .bedtime) ?? defaults.bedtime
        dreamFeedEnabled = try values.decodeIfPresent(Bool.self, forKey: .dreamFeedEnabled) ?? defaults.dreamFeedEnabled
    }

    /// The full set of numbers the engine plans with.
    var config: ScheduleConfig {
        var config = napCount == 2 ? ScheduleConfig.twoNaps : .sixMonthsThreeNaps
        config.daySleepCapMinutes = daySleepCapMinutes
        config.dreamFeedEnabled = dreamFeedEnabled
        // Every evening limit moves with bedtime, so they keep their spacing.
        let shift = bedtime - config.bedtimeLatest
        config.bedtimeEarliest += shift
        config.bedtimeLatest += shift
        config.bedtimeStretch += shift
        config.skippedNapBedtimeEarliest += shift
        config.skippedNapBedtimeLatest += shift
        config.eveningSleepStarts += shift
        return config
    }
}

/// Facts about one day that the sleep and feed logs do not hold.
nonisolated struct ScheduleDayState: Codable, Equatable, Sendable {
    /// The day these belong to, as `yyyy-MM-dd`. They are ignored on any other day.
    var day: String
    /// When the baby woke for the day, entered by a caregiver.
    var wake: Date?
    var skipsLastNap = false
    /// Times the baby was awake when a nap was assumed.
    var awake: [AwakeSpan] = []

    init(day: String) { self.day = day }

    /// Missing values keep their defaults, as in `ScheduleSettings`.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        day = try values.decode(String.self, forKey: .day)
        wake = try values.decodeIfPresent(Date.self, forKey: .wake)
        skipsLastNap = try values.decodeIfPresent(Bool.self, forKey: .skipsLastNap) ?? false
        awake = try values.decodeIfPresent([AwakeSpan].self, forKey: .awake) ?? []
    }

    static func key(for day: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

// MARK: - Typed accessors on Baby

extension Baby {
    var scheduleSettings: ScheduleSettings {
        get { Self.decode(ScheduleSettings.self, from: scheduleSettingsRaw) ?? ScheduleSettings() }
        set { scheduleSettingsRaw = Self.encode(newValue) }
    }

    /// Whether this baby's schedule shows. Until a caregiver chooses, it shows from
    /// 4 months to 1 year, because the starting numbers do not fit a newborn.
    var showsSchedule: Bool {
        if let isOn = scheduleSettings.isOn { return isOn }
        let days = Calendar.current.dateComponents([.day], from: birthDate, to: Date()).day ?? 0
        return (120...365).contains(days)
    }

    /// The stored facts for `day`, or empty ones when none were saved for it.
    func scheduleDayState(for day: Date) -> ScheduleDayState {
        let key = ScheduleDayState.key(for: day)
        guard let state = Self.decode(ScheduleDayState.self, from: scheduleDayRaw), state.day == key else {
            return ScheduleDayState(day: key)
        }
        return state
    }

    /// Changes `day`'s facts and saves them.
    func updateScheduleDay(_ day: Date, _ change: (inout ScheduleDayState) -> Void) {
        var state = scheduleDayState(for: day)
        change(&state)
        scheduleDayRaw = Self.encode(state)
        try? managedObjectContext?.save()
    }

    private static func encode(_ value: some Encodable) -> String? {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, from raw: String?) -> Value? {
        raw.flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }
}
