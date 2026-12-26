//
//  FeedClockLiveActivity.swift
//  LiveActivity
//
//  Renders the passive "time since last feed" clock on the Lock Screen, in the
//  Dynamic Island, and in StandBy. It only counts up from the latest feed; it has
//  no countdown and never alerts.
//

import ActivityKit
import WidgetKit
import SwiftUI

struct FeedClockLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FeedClockActivityAttributes.self) { context in
            // Lock Screen / banner
            HStack(spacing: 10) {
                Image(systemName: "drop.fill")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Since \(context.state.babyName)'s last feed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(context.state.lastFeedDate, style: .timer)
                        .font(.system(.headline, design: .rounded).monospacedDigit())
                    lastFeedLine(state: context.state)
                    nextTurnLine(state: context.state)
                }
                Spacer(minLength: 0)
            }
            .padding()
            .activityBackgroundTint(.black.opacity(0.2))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "drop.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.tint)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Since \(context.state.babyName)'s last feed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(context.state.lastFeedDate, style: .timer)
                            .font(.system(.headline, design: .rounded).monospacedDigit())
                        lastFeedLine(state: context.state)
                        nextTurnLine(state: context.state)
                    }
                }
            } compactLeading: {
                Image(systemName: "drop.fill")
                    .symbolRenderingMode(.hierarchical)
            } compactTrailing: {
                Text(context.state.lastFeedDate, style: .timer)
                    .monospacedDigit()
                    .frame(maxWidth: 64)
            } minimal: {
                Image(systemName: "drop.fill")
                    .symbolRenderingMode(.hierarchical)
            }
            .keylineTint(.accentColor)
        }
    }

    /// The latest feed's kind and clock time, e.g. "Bottle at 2:14 PM".
    private func lastFeedLine(state: FeedClockActivityAttributes.ContentState) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "clock")
            Text("\(state.lastFeedLabel) at \(state.lastFeedDate, style: .time)")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    /// Whose turn it is to feed next, e.g. "Sam's turn next". Nothing for a solo baby.
    @ViewBuilder
    private func nextTurnLine(state: FeedClockActivityAttributes.ContentState) -> some View {
        if let turn = state.nextTurn {
            HStack(spacing: 3) {
                Image(systemName: "person.2.fill")
                Text("\(turn) next")
            }
            .font(.caption2.weight(.semibold))
        }
    }
}
