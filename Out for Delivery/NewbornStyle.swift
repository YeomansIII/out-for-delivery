//
//  NewbornStyle.swift
//  Out for Delivery
//
//  Shared visual vocabulary for newborn mode: the per-event-type accent colors and
//  SF Symbols used across the dashboard, editors, and lists, plus the diaper-color
//  swatches. Colors are semantic tints layered over system materials so the UI
//  still adapts to light/dark — Liquid Glass and tints are accent only; the medical
//  numbers themselves stay in solid, legible cards (see CLAUDE.md conventions).
//

import SwiftUI

/// The newborn event types this build tracks, each with a consistent accent
/// color and icon so a glance reads the same on the dashboard, editor, and lists.
enum NewbornEvent: CaseIterable {
    case feed
    case solids
    case diaper
    case pump
    case sleep

    var tint: Color {
        switch self {
        case .feed: return .orange
        case .solids: return .brown
        case .diaper: return .green
        case .pump: return .pink
        case .sleep: return .indigo
        }
    }

    var symbolName: String {
        switch self {
        case .feed: return "drop.fill"
        case .solids: return "fork.knife"
        case .diaper: return "humidity.fill"
        case .pump: return "waveform.path.ecg"
        case .sleep: return "moon.zzz.fill"
        }
    }

    var title: String {
        switch self {
        case .feed: return "Feed"
        case .solids: return "Solids"
        case .diaper: return "Diaper"
        case .pump: return "Pump"
        case .sleep: return "Sleep"
        }
    }
}

/// The one-tap actions on the newborn Home screen. A caregiver can hide the ones a
/// baby does not need — no pumping, no nursing, or sleep left untracked — so the Log
/// row carries only what they use (story 16.11). Hiding is display-only: existing
/// records stay, and Timeline → "Add past" still logs every type.
enum QuickAction: String, CaseIterable, Identifiable {
    case feed
    case nursing
    case solids
    case diaper
    case pump
    case sleep

    var id: String { rawValue }

    /// The event type this action logs. Drives the shared tint, and the glyph for
    /// every action except nursing.
    var event: NewbornEvent {
        switch self {
        case .feed, .nursing: return .feed
        case .solids: return .solids
        case .diaper: return .diaper
        case .pump: return .pump
        case .sleep: return .sleep
        }
    }

    var tint: Color { event.tint }

    /// Nursing carries a stopwatch to read as "time it live" rather than "log a bottle".
    var symbolName: String {
        self == .nursing ? "stopwatch.fill" : event.symbolName
    }

    var title: String {
        self == .nursing ? "Nursing" : event.title
    }
}

extension DiaperColor {
    /// The swatch shown in the color picker and on dirty-diaper rows. Mirrors the
    /// stool-color reference shades from the design.
    var swatch: Color {
        switch self {
        case .yellow: return Color(red: 0.85, green: 0.72, blue: 0.35)
        case .green: return Color(red: 0.60, green: 0.63, blue: 0.35)
        case .brown: return Color(red: 0.54, green: 0.42, blue: 0.24)
        case .black: return Color(red: 0.23, green: 0.17, blue: 0.13)
        case .red: return Color(red: 0.71, green: 0.34, blue: 0.29)
        case .unknown: return Color(.systemGray3)
        }
    }
}
