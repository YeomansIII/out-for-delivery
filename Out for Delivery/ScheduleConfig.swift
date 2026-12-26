//
//  ScheduleConfig.swift
//  Out for Delivery
//
//  Every age-dependent number the schedule engine uses. Moving a baby from three naps
//  to two is a different config, not different code.
//
//  Clock times are minutes after midnight; lengths are minutes. The starting values are
//  a caregiver's own routine for a 6-month-old. They are not medical guidance.
//

import Foundation

nonisolated struct ScheduleConfig: Codable, Equatable, Sendable {

    /// One nap of the day, and how long the baby is awake before it.
    struct NapRule: Codable, Equatable, Sendable {
        var targetMinutes: Int
        /// How far the nap may stretch after an earlier nap ran short.
        var maxMinutes: Int
        /// The length to plan after a late morning start.
        var lateStartMinutes: Int
        /// The shortest acceptable time awake before this nap. Together with the ideal
        /// it lets a nap move earlier when that is what keeps bedtime on time.
        var minAwakeMinutes: Int
        var idealAwakeMinutes: Int
        /// A short last nap that is skipped when no slot leaves bedtime on time.
        var isOptional = false
    }

    // MARK: Morning

    /// A wake before this is a night waking and never starts the day.
    var nightEnds = clock(5)
    /// A wake between `nightEnds` and this starts the day only if the baby stays up.
    var dayStarts = clock(6)
    /// When the baby is taken to have woken after an early feed and more sleep, on a day
    /// when nothing logged says otherwise.
    var usualWake = clock(7)
    /// Waking this late makes it a late-start day.
    var lateStart = clock(7, 45)
    /// The first nap never starts before this, so an early wake is not reinforced.
    var firstNapEarliest = clock(8)

    // MARK: Naps

    var naps: [NapRule] = [
        NapRule(targetMinutes: 75, maxMinutes: 90, lateStartMinutes: 60, minAwakeMinutes: 90, idealAwakeMinutes: 120),
        NapRule(targetMinutes: 75, maxMinutes: 90, lateStartMinutes: 75, minAwakeMinutes: 120, idealAwakeMinutes: 150),
        NapRule(targetMinutes: 30, maxMinutes: 45, lateStartMinutes: 20, minAwakeMinutes: 120, idealAwakeMinutes: 150,
                isOptional: true),
    ]
    /// A nap this long or shorter counts as short.
    var shortNapMinutes = 45
    var microNapMinutes = 20
    /// A nap shorter than this is not worth planning.
    var shortestNapMinutes = 15
    var daySleepCapMinutes = 180
    /// Two sleeps this close together are one nap the baby stirred in.
    var napMergeGapMinutes = 15

    // MARK: Naps nobody logged

    /// A logged sleep starting sooner than this after a nap that was only assumed means
    /// the assumed nap never happened.
    var assumedNapClearMinutes = 90
    /// A feed this long into an assumed nap ended it. An earlier one means the nap had
    /// not started yet.
    var assumedNapWokenAfterMinutes = 30
    /// How long after a feed, or after a caregiver says the baby is still awake, the
    /// next sleep is assumed to start.
    var settleMinutes = 15

    // MARK: Time awake before bed

    var awakeBeforeBedMinutes = 150
    var awakeBeforeBedAfterMicroNapMinutes = 135
    var awakeBeforeBedAfterSkippedNapMinutes = 180
    /// Bedtime is never closer than this to the last wake, whatever the clock says.
    var awakeBeforeBedAtLeastMinutes = 120
    /// The longest planned stretch awake. A micro-nap may exceed the day-sleep cap
    /// rather than leave a longer one.
    var longestAwakeMinutes = 225

    // MARK: Bedtime

    var bedtimeEarliest = clock(18, 45)
    var bedtimeLatest = clock(19, 30)
    /// The latest bedtime on a late-start day, or after a nap that is running late.
    var bedtimeStretch = clock(19, 45)
    var skippedNapBedtimeEarliest = clock(18, 15)
    var skippedNapBedtimeLatest = clock(18, 45)
    var bedtimeRoutineMinutes = 30
    /// A sleep starting from here on is taken as the night, not a nap.
    var eveningSleepStarts = clock(17, 45)

    // MARK: Feeds

    var feedGapMinutes = 180
    /// A longer gap than this before the bedtime feed adds a small optional feed.
    var longestFeedGapMinutes = 240
    /// A feed this soon before the bedtime feed makes the bedtime feed flexible.
    var topOffGapMinutes = 150
    /// How long a feed under half the usual bottle holds off the next one.
    var smallFeedGapMinutes = 90
    var bedtimeFeedLeadMinutes = 60
    var skippedNapBedtimeFeedLeadMinutes = 45

    // MARK: Dream feed

    var dreamFeedEnabled = true
    var dreamFeedEarliest = clock(21, 30)
    var dreamFeedAfterBedtimeMinutes = 150

    static let sixMonthsThreeNaps = ScheduleConfig()

    /// A starting point for after the third nap is dropped.
    static let twoNaps: ScheduleConfig = {
        let nap = NapRule(targetMinutes: 90, maxMinutes: 110, lateStartMinutes: 90,
                          minAwakeMinutes: 150, idealAwakeMinutes: 180)
        var config = ScheduleConfig()
        config.naps = [nap, nap]
        config.awakeBeforeBedMinutes = 210
        return config
    }()

    /// Minutes after midnight for a clock time. Times are written this way so a value
    /// cannot disagree with the hour it is meant to be.
    static func clock(_ hour: Int, _ minute: Int = 0) -> Int { hour * 60 + minute }
}
