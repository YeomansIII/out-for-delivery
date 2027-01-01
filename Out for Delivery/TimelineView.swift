//
//  TimelineView.swift
//  Out for Delivery
//
//  The unified, cross-type timeline for one baby (Epic 11.3–11.5, 11.7; design
//  frame 07). Merges feeds, solids, diapers, pumps, and sleep into one day-grouped, newest-first
//  list with type-filter chips, per-entry caregiver attribution, tap-to-edit, and
//  swipe-to-delete. An "Add past" menu logs a past event of any type. Reached from
//  the newborn-mode bottom tab bar.
//
//  Visual language follows the design baseline with native iOS 26 SwiftUI: solid,
//  legible rows for the medical numbers (monospaced digits) and Liquid Glass on the
//  filter chips, matching the dashboard's log buttons.
//

import SwiftUI
import CoreData

struct BabyTimelineView: View {
    @ObservedObject var baby: Baby
    @FetchRequest private var feeds: FetchedResults<Feed>
    @FetchRequest private var diapers: FetchedResults<Diaper>
    @FetchRequest private var pumps: FetchedResults<Pump>
    @FetchRequest private var sleeps: FetchedResults<Sleep>
    @FetchRequest private var meals: FetchedResults<SolidMeal>

    @State private var filter: TimelineFilter
    @State private var sheet: TimelineSheet?

    init(baby: Baby, filter: TimelineFilter = .all) {
        _filter = State(initialValue: filter)
        _baby = ObservedObject(wrappedValue: baby)
        let id = baby.id
        let newestFirst = [NSSortDescriptor(key: "timestamp", ascending: false)]
        let predicate = NSPredicate(format: "babyID == %@", id as CVarArg)
        _feeds = FetchRequest(sortDescriptors: newestFirst, predicate: predicate)
        _diapers = FetchRequest(sortDescriptors: newestFirst, predicate: predicate)
        _pumps = FetchRequest(sortDescriptors: newestFirst, predicate: predicate)
        _meals = FetchRequest(sortDescriptors: newestFirst, predicate: predicate)
        // Sleep positions on the timeline by when it began (it has no `timestamp`).
        _sleeps = FetchRequest(
            sortDescriptors: [NSSortDescriptor(key: "startDate", ascending: false)],
            predicate: predicate
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            listOrEmpty
        }
        .navigationTitle("Timeline")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { sheet = .createFeed } label: {
                        Label("Feed", systemImage: NewbornEvent.feed.symbolName)
                    }
                    Button { sheet = .createSolids } label: {
                        Label("Solids", systemImage: NewbornEvent.solids.symbolName)
                    }
                    Button { sheet = .createDiaper } label: {
                        Label("Diaper", systemImage: NewbornEvent.diaper.symbolName)
                    }
                    Button { sheet = .createPump } label: {
                        Label("Pump", systemImage: NewbornEvent.pump.symbolName)
                    }
                    Button { sheet = .createSleep } label: {
                        Label("Sleep", systemImage: NewbornEvent.sleep.symbolName)
                    }
                } label: {
                    Label("Add past", systemImage: "plus")
                }
            }
        }
        .sheet(item: $sheet) { which in
            sheetContent(which)
        }
    }

    // MARK: - Filter chips

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(TimelineFilter.allCases) { chip($0) }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private func chip(_ option: TimelineFilter) -> some View {
        let selected = filter == option
        let button = Button {
            withAnimation(.snappy) { filter = option }
        } label: {
            Text(option.title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 2)
        }
        if selected {
            button.buttonStyle(.glassProminent).tint(option.tint ?? .accentColor)
        } else {
            button.buttonStyle(.glass)
        }
    }

    // MARK: - List

    @ViewBuilder
    private var listOrEmpty: some View {
        if dayGroups.isEmpty {
            emptyView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
        } else {
            List {
                ForEach(dayGroups, id: \.day) { group in
                    Section(dayHeader(group.day)) {
                        ForEach(group.items) { item in
                            TimelineRowView(
                                item: item,
                                sincePrevious: gaps[item.id],
                                onEdit: { sheet = editSheet(for: item) },
                                onDelete: { delete(item) }
                            )
                        }
                    }
                }
            }
        }
    }

    private var emptyView: some View {
        let title: String
        switch filter {
        case .all: title = "No events logged"
        case .feeds: title = "No feeds logged"
        case .solids: title = "No solids logged"
        case .diapers: title = "No diapers logged"
        case .pumps: title = "No pumps logged"
        case .sleeps: title = "No sleep logged"
        }
        return ContentUnavailableView(
            title,
            systemImage: "clock.arrow.circlepath",
            description: Text("Logged events appear here. Tap + to add a past event.")
        )
    }

    // MARK: - Merge / filter / group

    /// All visible events for the active filter, newest first. The fetches are
    /// each pre-sorted; a merged sort keeps the interleaving simple and the volumes small.
    private var items: [TimelineItem] {
        var result: [TimelineItem] = []
        if filter.includes(.feed) { result += feeds.map(TimelineItem.feed) }
        if filter.includes(.solids) { result += meals.map(TimelineItem.solids) }
        if filter.includes(.diaper) { result += diapers.map(TimelineItem.diaper) }
        if filter.includes(.pump) { result += pumps.map(TimelineItem.pump) }
        if filter.includes(.sleep) { result += sleeps.map(TimelineItem.sleep) }
        return result.sorted { $0.timestamp > $1.timestamp }
    }

    /// For each item, the interval since the previous (older) event of the *same* type.
    /// Keyed by `item.id`; an item that is the oldest of its type has no entry. Computed
    /// over the full visible set so a gap spans day boundaries. Because both timestamps
    /// are in the past the value is fixed, so rows render it statically (no live ticking).
    private var gaps: [String: TimeInterval] {
        var result: [String: TimeInterval] = [:]
        var previousByEvent: [NewbornEvent: Date] = [:]
        // Walk oldest → newest so each item sees the prior same-type timestamp.
        for item in items.reversed() {
            if let previous = previousByEvent[item.event] {
                result[item.id] = item.timestamp.timeIntervalSince(previous)
            }
            previousByEvent[item.event] = item.timestamp
        }
        return result
    }

    /// `items` grouped by calendar day, preserving newest-first order. An ordered
    /// array (not a Dictionary) keeps the day sections stable.
    private var dayGroups: [(day: Date, items: [TimelineItem])] {
        let calendar = Calendar.current
        var order: [Date] = []
        var byDay: [Date: [TimelineItem]] = [:]
        for item in items {
            let day = calendar.startOfDay(for: item.timestamp)
            if byDay[day] == nil {
                order.append(day)
                byDay[day] = []
            }
            byDay[day]?.append(item)
        }
        return order.map { (day: $0, items: byDay[$0] ?? []) }
    }

    private func dayHeader(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(date: .abbreviated, time: .omitted)
    }

    // MARK: - Edit / delete routing

    private func editSheet(for item: TimelineItem) -> TimelineSheet {
        switch item {
        case .feed(let feed): return .editFeed(feed)
        case .solids(let meal): return .editSolids(meal)
        case .diaper(let diaper): return .editDiaper(diaper)
        case .pump(let pump): return .editPump(pump)
        case .sleep(let sleep): return .editSleep(sleep)
        }
    }

    private func delete(_ item: TimelineItem) {
        switch item {
        case .feed(let feed): FeedService.shared.delete(feed)
        case .solids(let meal): SolidMealService.shared.delete(meal)
        case .diaper(let diaper): DiaperService.shared.delete(diaper)
        case .pump(let pump): PumpService.shared.delete(pump)
        case .sleep(let sleep): SleepService.shared.delete(sleep)
        }
    }

    // MARK: - Editors (reuse the same editors + services as the per-type logs)

    @ViewBuilder
    private func sheetContent(_ which: TimelineSheet) -> some View {
        switch which {
        case .createFeed:
            EditFeedView(creating: baby.defaultFeedKind ?? .bottle, baby: baby) { draft in
                FeedService.shared.addFeed(
                    for: baby.id,
                    timestamp: draft.timestamp,
                    kind: draft.kind,
                    volume: draft.volume,
                    bottle: draft.bottle,
                    leftMinutes: draft.leftMinutes,
                    rightMinutes: draft.rightMinutes,
                    note: draft.note,
                    caregiver: draft.caregiver
                )
            }
        case .editFeed(let feed):
            EditFeedView(editing: feed) { draft in
                FeedService.shared.update(
                    feed,
                    timestamp: draft.timestamp,
                    kind: draft.kind,
                    volume: draft.volume,
                    bottle: draft.bottle,
                    leftMinutes: draft.leftMinutes,
                    rightMinutes: draft.rightMinutes,
                    note: draft.note,
                    caregiver: draft.caregiver
                )
            }
        case .createSolids:
            EditSolidMealView(creatingFor: baby) { SolidMealService.shared.addMeal(for: baby.id, $0) }
        case .editSolids(let meal):
            EditSolidMealView(editing: meal) { SolidMealService.shared.update(meal, $0) }
        case .createDiaper:
            EditDiaperView(creating: .wet) { draft in
                DiaperService.shared.addDiaper(
                    for: baby.id,
                    timestamp: draft.timestamp,
                    kind: draft.kind,
                    color: draft.color,
                    consistency: draft.consistency,
                    note: draft.note
                )
            }
        case .editDiaper(let diaper):
            EditDiaperView(editing: diaper) { draft in
                DiaperService.shared.update(
                    diaper,
                    timestamp: draft.timestamp,
                    kind: draft.kind,
                    color: draft.color,
                    consistency: draft.consistency,
                    note: draft.note
                )
            }
        case .createPump:
            EditPumpView(baby: baby) { draft in
                PumpService.shared.addPump(
                    for: baby.id,
                    timestamp: draft.timestamp,
                    leftVolume: draft.leftVolume,
                    rightVolume: draft.rightVolume,
                    combinedVolume: draft.combinedVolume,
                    duration: draft.duration,
                    note: draft.note
                )
            }
        case .editPump(let pump):
            EditPumpView(editing: pump) { draft in
                PumpService.shared.update(
                    pump,
                    timestamp: draft.timestamp,
                    leftVolume: draft.leftVolume,
                    rightVolume: draft.rightVolume,
                    combinedVolume: draft.combinedVolume,
                    duration: draft.duration,
                    note: draft.note
                )
            }
        case .createSleep:
            EditSleepView(creating: Date()) { draft in
                SleepService.shared.addSleep(
                    for: baby.id,
                    startDate: draft.startDate,
                    endDate: draft.endDate,
                    note: draft.note
                )
            }
        case .editSleep(let sleep):
            EditSleepView(editing: sleep) { draft in
                SleepService.shared.update(
                    sleep,
                    startDate: draft.startDate,
                    endDate: draft.endDate,
                    note: draft.note
                )
            }
        }
    }
}

// MARK: - Filter

/// The timeline's type filter. `All` is the default; each other case maps to one
/// `NewbornEvent` and is tinted with that event's color.
enum TimelineFilter: CaseIterable, Identifiable {
    case all, feeds, solids, diapers, pumps, sleeps

    var id: Self { self }

    var title: String {
        switch self {
        case .all: return "All"
        case .feeds: return "Feeds"
        case .solids: return "Solids"
        case .diapers: return "Diapers"
        case .pumps: return "Pumps"
        case .sleeps: return "Sleep"
        }
    }

    var event: NewbornEvent? {
        switch self {
        case .all: return nil
        case .feeds: return .feed
        case .solids: return .solids
        case .diapers: return .diaper
        case .pumps: return .pump
        case .sleeps: return .sleep
        }
    }

    var tint: Color? { event?.tint }

    /// Whether an event of this type is shown under the current filter.
    func includes(_ candidate: NewbornEvent) -> Bool {
        event == nil || event == candidate
    }
}

// MARK: - Unified item

/// A single timeline entry wrapping one managed object. It carries the
/// live object (the editors and services need it) and computes display values lazily,
/// so edits stay in sync with the shared view context. Not Sendable (wraps an
/// NSManagedObject) — built and read only on the main actor.
enum TimelineItem: Identifiable {
    case feed(Feed)
    case solids(SolidMeal)
    case diaper(Diaper)
    case pump(Pump)
    case sleep(Sleep)

    /// Type-prefixed and keyed on the model's stable UUID (never the objectID, which
    /// swaps temporary→permanent on save).
    var id: String {
        switch self {
        case .feed(let feed): return "feed-\(feed.id.uuidString)"
        case .solids(let meal): return "solids-\(meal.id.uuidString)"
        case .diaper(let diaper): return "diaper-\(diaper.id.uuidString)"
        case .pump(let pump): return "pump-\(pump.id.uuidString)"
        case .sleep(let sleep): return "sleep-\(sleep.id.uuidString)"
        }
    }

    /// A sleep positions by when it began (it has no single `timestamp`).
    var timestamp: Date {
        switch self {
        case .feed(let feed): return feed.timestamp
        case .solids(let meal): return meal.timestamp
        case .diaper(let diaper): return diaper.timestamp
        case .pump(let pump): return pump.timestamp
        case .sleep(let sleep): return sleep.startDate
        }
    }

    var event: NewbornEvent {
        switch self {
        case .feed: return .feed
        case .solids: return .solids
        case .diaper: return .diaper
        case .pump: return .pump
        case .sleep: return .sleep
        }
    }

    var loggedByName: String? {
        switch self {
        case .feed(let feed): return feed.loggedByName
        case .solids(let meal): return meal.loggedByName
        case .diaper(let diaper): return diaper.loggedByName
        case .pump(let pump): return pump.loggedByName
        case .sleep(let sleep): return sleep.loggedByName
        }
    }

    @MainActor var summary: String {
        switch self {
        case .feed(let feed): return feed.timelineSummary
        case .solids(let meal): return meal.timelineSummary
        case .diaper(let diaper): return diaper.timelineSummary
        case .pump(let pump): return pump.timelineSummary
        case .sleep(let sleep): return sleep.timelineSummary
        }
    }
}

// MARK: - Sheet

private enum TimelineSheet: Identifiable {
    case createFeed, createSolids, createDiaper, createPump, createSleep
    case editFeed(Feed), editSolids(SolidMeal), editDiaper(Diaper), editPump(Pump), editSleep(Sleep)

    var id: String {
        switch self {
        case .createFeed: return "create-feed"
        case .createSolids: return "create-solids"
        case .createDiaper: return "create-diaper"
        case .createPump: return "create-pump"
        case .createSleep: return "create-sleep"
        case .editFeed(let feed): return "edit-feed-\(feed.id.uuidString)"
        case .editSolids(let meal): return "edit-solids-\(meal.id.uuidString)"
        case .editDiaper(let diaper): return "edit-diaper-\(diaper.id.uuidString)"
        case .editPump(let pump): return "edit-pump-\(pump.id.uuidString)"
        case .editSleep(let sleep): return "edit-sleep-\(sleep.id.uuidString)"
        }
    }
}

// MARK: - Row

/// One timeline entry: type-tinted icon, summary + "logged by" attribution, and a
/// right column with the clock time over the gap since the previous event of the same
/// type (e.g. "2h 30m since last feed"). Tap to edit, swipe to delete.
struct TimelineRowView: View {
    let item: TimelineItem
    /// Interval since the previous same-type event, or `nil` when this is the oldest of its type.
    let sincePrevious: TimeInterval?
    let onEdit: () -> Void
    let onDelete: () -> Void

    /// e.g. "2h 30m since last feed"; "first feed" for the oldest event of its type.
    private var gapText: String {
        let noun = item.event.title.lowercased()
        guard let sincePrevious else { return "first \(noun)" }
        return "\(TimeFormatting.elapsedShort(sincePrevious)) since last \(noun)"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.event.symbolName)
                .font(.subheadline)
                .frame(width: 32, height: 32)
                .background(item.event.tint.opacity(0.18), in: .rect(cornerRadius: 9))
                .foregroundStyle(item.event.tint)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.summary)
                    .font(.body)
                LoggedByLabel(name: item.loggedByName)
            }

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 2) {
                Text(TimeFormatting.clock(item.timestamp))
                    .font(.subheadline.monospacedDigit())
                Text(gapText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { onEdit() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.summary) at \(TimeFormatting.clock(item.timestamp)), \(gapText)")
        .accessibilityHint("Double tap to edit")
        .accessibilityAddTraits(.isButton)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}
