//
//  ActivityTile.swift
//  Out for Delivery
//
//  One activity on the newborn Home screen: when it last happened, a short detail, and a
//  round button that logs it. The tile itself opens the activity's history, so "when was
//  the last one?" and "log another" are in one place.
//

import SwiftUI

/// What a tile says.
struct ActivityStatus: Equatable {
    /// The main line, e.g. "35m ago" or "Awake 50m".
    var value: String
    var detail: String?

    static let notLogged = ActivityStatus(value: "—", detail: "Not logged")

    /// "35m ago", or "Just now" in the first minute.
    static func ago(_ date: Date, now: Date) -> String {
        let elapsed = now.timeIntervalSince(date)
        return elapsed < 60 ? "Just now" : "\(TimeFormatting.elapsedShort(elapsed)) ago"
    }
}

struct ActivityTile<History: View>: View {
    let action: QuickAction
    let status: ActivityStatus
    /// The glyph on the round button. A plus opens an editor; the others act on tap.
    let logSymbol: String
    let logLabel: String
    let onLog: () -> Void
    @ViewBuilder let history: () -> History

    @ScaledMetric(relativeTo: .title3) private var buttonSize = 44.0

    var body: some View {
        NavigationLink(destination: history) {
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(action.title, systemImage: action.symbolName)
                        .labelStyle(TileLabelStyle())
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(action.tint)
                        // Only the status shrinks to fit, so the titles all match.
                        .minimumScaleFactor(1)
                    Text(status.value)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                // Keeps the text clear of the round button.
                .padding(.trailing, buttonSize + 4)
                Text(status.detail ?? " ")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityLabel([action.title, status.value, status.detail].compactMap(\.self).joined(separator: ", "))
        .accessibilityHint("Opens the history")
        // Beside the link rather than inside it, so each has its own tap area.
        .overlay(alignment: .topTrailing) {
            Button(action: onLog) {
                Image(systemName: logSymbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: buttonSize, height: buttonSize)
                    .glassEffect(.regular.tint(action.tint).interactive(), in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .padding(10)
            .accessibilityLabel(logLabel)
        }
    }
}

/// An icon and title set close together, so the longest title fits beside the button.
private struct TileLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}
