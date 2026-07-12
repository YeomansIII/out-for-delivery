//
//  FeedAlarmStore.swift
//  Out for Delivery
//
//  Device-local record of which AlarmKit alarm is armed for each baby and for what
//  fire time. This is deliberately NOT synced: an AlarmKit id is only valid on the
//  device that scheduled it. The old design stored it on the CloudKit-synced Baby
//  (`feedAlarmID`), so a peer would import this device's id and then cancel it as an
//  "orphan" against its own alarm daemon. Keeping it device-local fixes that.
//
//  Mirrors the UserDefaults dictionary-snapshot pattern used by NursingSession and
//  AppState.
//

import Foundation

@MainActor
final class FeedAlarmStore {
    static let shared = FeedAlarmStore()

    private let store: UserDefaults
    private let idKey: String
    private let fireKey: String

    // In-memory mirror so reads don't re-parse the plist on every call.
    private var ids: [UUID: UUID]
    private var fireDates: [UUID: Date]

    private init() {
        self.store = .standard
        self.idKey = "feedAlarm.ids.v1"
        self.fireKey = "feedAlarm.fireDates.v1"
        (ids, fireDates) = Self.load(store: store, idKey: idKey, fireKey: fireKey)
    }

    /// Test seam: a scratch store and distinct keys.
    init(store: UserDefaults,
         idKey: String = "feedAlarm.ids.test",
         fireKey: String = "feedAlarm.fireDates.test") {
        self.store = store
        self.idKey = idKey
        self.fireKey = fireKey
        (ids, fireDates) = Self.load(store: store, idKey: idKey, fireKey: fireKey)
    }

    // MARK: - Reads

    func alarmID(for babyID: UUID) -> UUID? { ids[babyID] }
    func fireDate(for babyID: UUID) -> Date? { fireDates[babyID] }

    /// Every alarm id this device still tracks — the valid set for reconcileOrphans.
    var allAlarmIDs: Set<UUID> { Set(ids.values) }

    /// True when nothing is tracked yet (used to gate the one-time migration backfill).
    var isEmpty: Bool { ids.isEmpty }

    // MARK: - Writes

    func setArmed(babyID: UUID, alarmID: UUID, fireDate: Date) {
        ids[babyID] = alarmID
        fireDates[babyID] = fireDate
        persist()
    }

    func clear(babyID: UUID) {
        ids[babyID] = nil
        fireDates[babyID] = nil
        persist()
    }

    // MARK: - Persistence

    private func persist() {
        store.set(Dictionary(uniqueKeysWithValues:
            ids.map { ($0.key.uuidString, $0.value.uuidString) }), forKey: idKey)
        store.set(Dictionary(uniqueKeysWithValues:
            fireDates.map { ($0.key.uuidString, $0.value) }), forKey: fireKey)
    }

    private static func load(store: UserDefaults, idKey: String, fireKey: String)
        -> (ids: [UUID: UUID], fireDates: [UUID: Date]) {
        var ids: [UUID: UUID] = [:]
        for (k, v) in (store.dictionary(forKey: idKey) as? [String: String]) ?? [:] {
            if let babyID = UUID(uuidString: k), let alarmID = UUID(uuidString: v) {
                ids[babyID] = alarmID
            }
        }
        var fireDates: [UUID: Date] = [:]
        for (k, v) in (store.dictionary(forKey: fireKey)) ?? [:] {
            if let babyID = UUID(uuidString: k), let date = v as? Date {
                fireDates[babyID] = date
            }
        }
        return (ids, fireDates)
    }
}
