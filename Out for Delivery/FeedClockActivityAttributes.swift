//
//  FeedClockActivityAttributes.swift
//  Out for Delivery
//
//  Shared between the app target and the LiveActivity widget extension target.
//  Describes the passive "time since last feed" Live Activity: a clock that counts
//  up from the latest feed and never alerts (see FeedClockActivityManager).
//

import Foundation
import ActivityKit

// `nonisolated` because the app target defaults to MainActor isolation, and
// ActivityKit uses this conformance off the main actor.
public nonisolated struct FeedClockActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// Shown in the content state (not the attributes) so a rename shows on the
        /// next update.
        public var babyName: String
        /// The latest feed. The widget renders a live count-up from this date.
        public var lastFeedDate: Date
        /// The latest feed's kind, e.g. "Bottle".
        public var lastFeedLabel: String

        public init(babyName: String, lastFeedDate: Date, lastFeedLabel: String) {
            self.babyName = babyName
            self.lastFeedDate = lastFeedDate
            self.lastFeedLabel = lastFeedLabel
        }
    }

    /// The baby this clock tracks (UUID string). One activity per baby.
    public var babyID: String
    /// When the app requested this activity. The system ends an activity after
    /// 8 hours, so the app uses this to start a fresh one before that.
    public var startedAt: Date

    public init(babyID: String, startedAt: Date = Date()) {
        self.babyID = babyID
        self.startedAt = startedAt
    }
}
