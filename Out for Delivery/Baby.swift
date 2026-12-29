//
//  Baby.swift
//  Out for Delivery
//
//  A baby profile. Anchors all newborn-care data and (once one exists) lets the
//  app switch between contraction-timer and newborn-tracking modes.
//

import Foundation
import CoreData

@objc(Baby)
final class Baby: NSManagedObject, Identifiable {
    // CloudKit-backed Core Data forbids unique constraints; uniqueness of `id` is
    // enforced by app logic. Non-optional properties carry model defaults so they
    // are never nil at read time.
    @NSManaged var id: UUID
    @NSManaged var name: String
    @NSManaged var birthDate: Date
    @NSManaged var isArchived: Bool
    /// When the profile was created — a stable sort key independent of birthDate.
    @NSManaged var createdAt: Date

    // MARK: Feed-on-demand reminder (per-baby)

    /// When true, logging a feed arms an AlarmKit countdown; if it lapses with no
    /// new feed, an alarm-style alert fires (overrides silent mode / Focus).
    @NSManaged var feedReminderEnabled: Bool
    /// Interval from the latest feed to the reminder. Defaults to 3 hours.
    @NSManaged var feedReminderInterval: TimeInterval
    /// Deprecated: the AlarmKit alarm id used to live here, but an alarm id is only
    /// valid on the device that scheduled it, so syncing it across devices caused a
    /// peer to cancel the wrong alarm. The id now lives device-locally in
    /// `FeedAlarmStore`. This attribute is retained (unused) to avoid a CloudKit
    /// schema migration.
    @NSManaged var feedAlarmID: UUID?

    /// When the reminder was last stopped/acknowledged, on any device. Synced, so a
    /// caregiver tapping Stop suppresses the reminder on every device for the current
    /// feed window; a newer feed pushes the next fire time past this and re-arms.
    @NSManaged var feedReminderAcknowledgedAt: Date?

    /// Opt-in: derive the reminder interval from this baby's own time-of-day feeding
    /// pattern (see FeedInsights) instead of using `feedReminderInterval` flat. Off by
    /// default — the caregiver chooses to hand the timing over.
    @NSManaged var feedReminderAdaptive: Bool
    /// Hard ceiling on the adaptive interval: however long the learned pattern says the
    /// baby goes, the reminder never waits longer than this. Only consulted when
    /// `feedReminderAdaptive` is on. Defaults to 4 hours.
    @NSManaged var feedReminderMaxInterval: TimeInterval

    // MARK: Per-baby presets & entry defaults (Epic 16)
    //
    // Quick-select presets are stored as compact comma-separated strings for
    // CloudKit safety (nil/empty means "use the seeded, unit-derived defaults").
    // Volumes are canonical milliliters; a `defaultBottleVolume` of 0 means "no
    // default". Typed access is in BabyPreferences.swift. All of these travel with
    // the baby's CKShare like the reminder settings above.

    /// Bottle-volume quick-select chips (canonical ml), comma-separated. Story 16.1.
    @NSManaged var bottleVolumePresetsRaw: String?
    /// Pump-volume quick-select chips (canonical ml), comma-separated. Story 16.5.
    @NSManaged var pumpVolumePresetsRaw: String?
    /// Pump-duration quick-select chips (whole minutes), comma-separated. Story 16.4.
    @NSManaged var pumpDurationPresetsRaw: String?
    /// Default bottle volume pre-filled on a new bottle feed (canonical ml; 0 = none). Story 16.2.
    @NSManaged var defaultBottleVolume: Double
    /// Default bottle content (`BottleContent` raw) pre-selected on a new bottle feed. Story 16.3.
    @NSManaged var defaultBottleContentRaw: String?
    /// Default feed kind (`FeedKind` raw) a new feed opens to. Story 16.6.
    @NSManaged var defaultFeedKindRaw: String?
    /// Home-screen quick actions the caregiver hid (`QuickAction` raws), comma-separated.
    /// nil/empty means every action shows. Story 16.11.
    @NSManaged var hiddenQuickActionsRaw: String?
    /// Low end of the daily bottle-intake target (canonical ml; 0 = no target).
    /// Typed access is `Baby.dailyIntakeTarget` in BabyPreferences.swift.
    @NSManaged var dailyIntakeTargetMin: Double
    /// High end of the daily bottle-intake target (canonical ml; 0 = no target).
    @NSManaged var dailyIntakeTargetMax: Double
    /// Daily-schedule settings (`ScheduleSettings` as JSON; nil = defaults). Epic 17.
    @NSManaged var scheduleSettingsRaw: String?
    /// Today's facts for the schedule (`ScheduleDayState` as JSON). Epic 17.
    @NSManaged var scheduleDayRaw: String?

    /// This baby's feeds. The Baby is its own CKShare root, so its feeds travel
    /// with it as children (cascade delete) when the baby is shared.
    @NSManaged var feeds: NSSet?

    /// This baby's diaper changes. Children of the baby's share root (cascade delete).
    @NSManaged var diapers: NSSet?

    /// This baby's pump sessions. Children of the baby's share root (cascade delete).
    @NSManaged var pumps: NSSet?

    /// This baby's sleep sessions. Children of the baby's share root (cascade delete).
    @NSManaged var sleeps: NSSet?

    /// This baby's solid-food meals. Children of the baby's share root (cascade delete).
    @NSManaged var solidMeals: NSSet?

    static func fetchRequest() -> NSFetchRequest<Baby> {
        NSFetchRequest<Baby>(entityName: "Baby")
    }

    /// A short, human description of the baby's age, e.g. "Born today", "3 days old", "2 weeks old".
    var ageDescription: String {
        let now = Date()
        guard birthDate <= now else { return "Arriving soon" }

        let calendar = Calendar.current
        let startBirth = calendar.startOfDay(for: birthDate)
        let startNow = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: startBirth, to: startNow).day ?? 0

        switch days {
        case 0: return "Born today"
        case 1: return "1 day old"
        case 2...13: return "\(days) days old"
        default:
            let weeks = days / 7
            let remainingDays = days % 7
            if remainingDays == 0 {
                return weeks == 1 ? "1 week old" : "\(weeks) weeks old"
            }
            return weeks == 1 ? "1 week, \(remainingDays)d old" : "\(weeks) weeks, \(remainingDays)d old"
        }
    }
}
