//
//  NewbornModeView.swift
//  Out for Delivery
//
//  Newborn-mode home: an at-a-glance dashboard for the active baby (Epic 11). Shows
//  the feed-on-demand countdown, the most recent feed / solids / diaper / pump and how long
//  ago each was, today's totals, and one-tap quick-log actions. Recent tiles push to
//  the per-type logs (feeds, solids, diapers, pumps) where events are reviewed and edited.
//
//  Visual language follows the design baseline but uses native iOS 26 SwiftUI:
//  semantic tints over system materials, solid/legible cards for the medical numbers
//  (monospaced digits), and Liquid Glass reserved for the primary quick-log actions.
//

import SwiftUI
import CoreData

/// The newborn-mode tabs surfaced in the Liquid Glass bottom bar (design frames
/// 01/07). Growth returns with Epic 12; Family stays in the More menu for now.
private enum NewbornTab: Hashable {
    case home, schedule, timeline, insights
}

struct NewbornModeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var appState = AppState.shared
    @State private var selectedTab: NewbornTab = .home
    @State private var showingPreferences = false
    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: true)]
    ) private var allBabies: FetchedResults<Baby>

    private var babies: [Baby] { allBabies.filter { !$0.isArchived } }
    private var activeBaby: Baby? {
        babies.first(where: { $0.id == appState.activeBabyID }) ?? babies.first
    }

    var body: some View {
        content
            .sheet(isPresented: $showingPreferences) {
                if let baby = activeBaby {
                    BabyPreferencesView(baby: baby)
                }
            }
            // Re-arm every enabled baby's feed reminder the instant the app becomes
            // active. Background CloudKit pushes are throttled and can arrive late or
            // be dropped, so this reconciles a peer's feed / interval change against
            // the freshly-merged store the moment a caregiver looks at the app, rather
            // than waiting for the next remote-change notification. The reschedule is a
            // cheap no-op (churn guard) when nothing changed.
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task { await FeedReminderManager.shared.rescheduleAllEnabled() }
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let baby = activeBaby {
            // Native iOS 26 TabView renders the floating Liquid Glass bottom bar. Each
            // tab owns its NavigationStack so pushes (recent tiles → per-type logs) keep
            // independent back stacks. `.id(baby.id)` rebuilds the per-baby fetches when
            // the active baby changes, the way FeedSectionView scopes its fetch by id.
            TabView(selection: $selectedTab) {
                Tab("Home", systemImage: "house", value: NewbornTab.home) {
                    NavigationStack {
                        BabyDashboardView(baby: baby) { selectedTab = .schedule }
                            .navigationTitle(baby.name)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { toolbarContent }
                    }
                }
                Tab("Schedule", systemImage: "calendar.day.timeline.left", value: NewbornTab.schedule) {
                    NavigationStack {
                        ScheduleView(baby: baby)
                            .toolbar { toolbarContent }
                    }
                }
                Tab("Timeline", systemImage: "list.bullet", value: NewbornTab.timeline) {
                    NavigationStack {
                        BabyTimelineView(baby: baby)
                            .toolbar { toolbarContent }
                    }
                }
                Tab("Insights", systemImage: "chart.dots.scatter", value: NewbornTab.insights) {
                    NavigationStack {
                        FeedInsightsView(baby: baby)
                            .toolbar { toolbarContent }
                    }
                }
            }
            .id(baby.id)
        } else {
            NavigationStack {
                ContentUnavailableView(
                    "No baby selected",
                    systemImage: "figure.child",
                    description: Text("Add a baby to start tracking.")
                )
                .navigationTitle("Baby")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbarContent }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            @Bindable var appState = appState
            Menu {
                if babies.count > 1 {
                    Picker("Active Baby", selection: $appState.activeBabyID) {
                        ForEach(babies) { baby in
                            Text(baby.name).tag(Optional(baby.id))
                        }
                    }
                    Divider()
                }
                if activeBaby != nil {
                    Button {
                        showingPreferences = true
                    } label: {
                        Label("Baby Preferences", systemImage: "slider.horizontal.3")
                    }
                    Divider()
                }
                ModeMenuButtons()
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
    }
}

// MARK: - Dashboard for one baby

private struct BabyDashboardView: View {
    @ObservedObject var baby: Baby
    @FetchRequest private var feeds: FetchedResults<Feed>
    @FetchRequest private var diapers: FetchedResults<Diaper>
    @FetchRequest private var pumps: FetchedResults<Pump>
    @FetchRequest private var sleeps: FetchedResults<Sleep>
    @FetchRequest private var meals: FetchedResults<SolidMeal>

    private let openSchedule: () -> Void

    @State private var sheet: LogSheet?
    @State private var nursing = NursingSession.shared

    private enum LogSheet: Identifiable {
        case feed, nursing, solids, diaper, pump, wakeTime
        var id: Self { self }
    }

    init(baby: Baby, openSchedule: @escaping () -> Void) {
        self.openSchedule = openSchedule
        _baby = ObservedObject(wrappedValue: baby)
        let id = baby.id
        let newestFirst = [NSSortDescriptor(key: "timestamp", ascending: false)]
        let predicate = NSPredicate(format: "babyID == %@", id as CVarArg)
        _feeds = FetchRequest(sortDescriptors: newestFirst, predicate: predicate)
        _diapers = FetchRequest(sortDescriptors: newestFirst, predicate: predicate)
        _pumps = FetchRequest(sortDescriptors: newestFirst, predicate: predicate)
        _meals = FetchRequest(sortDescriptors: newestFirst, predicate: predicate)
        // Sleep has no `timestamp`; it is a ranged event sorted by when it began.
        _sleeps = FetchRequest(
            sortDescriptors: [NSSortDescriptor(key: "startDate", ascending: false)],
            predicate: predicate
        )
    }

    /// The baby's in-progress sleep (asleep now), if any. Drives the Sleep/Awake
    /// toggle and stays reactive off the `sleeps` fetch.
    private var currentSleep: Sleep? {
        sleeps.first { $0.isInProgress }
    }

    private var unit: VolumeUnit { AppState.shared.volumeUnit }

    /// Whether the nursing timer is running (or paused) for this baby. Siri can start
    /// it while the app is closed, so Home shows it instead of leaving it hidden
    /// behind the Nursing button.
    private var nursingInProgress: Bool {
        nursing.hasContent && nursing.babyID == baby.id
    }

    /// Whether a reminder is currently armed, derived from synced state so it stays
    /// reactive off `@ObservedObject baby` + the feeds `@FetchRequest`. Also hides the
    /// card once a peer's Stop syncs in (acknowledged) or the window lapses.
    private var reminderIsArmed: Bool {
        if case .arm = FeedMath.reminderDecision(
            enabled: baby.feedReminderEnabled,
            archived: baby.isArchived,
            lastFeed: feeds.first?.timestamp,
            interval: baby.feedReminderInterval,
            acknowledgedAt: baby.feedReminderAcknowledgedAt) {
            return true
        }
        return false
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                header
                scheduleCard
                if nursingInProgress {
                    nursingCard
                }
                if reminderIsArmed {
                    reminderCard
                }
                feedTurnCard
                recentSection
                intakeCard
                totalsCard
                quickLogSection
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .sheet(item: $sheet) { which in
            switch which {
            case .feed:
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
            case .nursing:
                NursingTimerView(baby: baby)
            case .wakeTime:
                ScheduleEditView(baby: baby, schedule: currentSchedule, target: .wake)
            case .solids:
                EditSolidMealView(creatingFor: baby) { SolidMealService.shared.addMeal(for: baby.id, $0) }
            case .diaper:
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
            case .pump:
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
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Text(initial)
                .font(.title3.weight(.semibold).monospaced())
                .frame(width: 46, height: 46)
                .background(NewbornEvent.feed.tint.opacity(0.18), in: .circle)
                .foregroundStyle(NewbornEvent.feed.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(baby.name)
                    .font(.largeTitle.weight(.bold))
                Text(baby.ageDescription)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var initial: String {
        String(baby.name.first.map(String.init) ?? "?").uppercased()
    }

    // MARK: Schedule

    /// What comes next in the baby's day. Informational only: it never alerts.
    @ViewBuilder
    private var scheduleCard: some View {
        if baby.showsSchedule {
            TimelineView(.everyMinute) { _ in
                ScheduleNextCard(baby: baby, schedule: currentSchedule, onOpen: openSchedule,
                                 onEditWake: { sheet = .wakeTime })
            }
        }
    }

    private var currentSchedule: BabySchedule {
        BabySchedule(baby: baby, sleeps: sleeps, feeds: feeds, at: Date())
    }

    // MARK: Nursing in progress

    /// Tapping opens the nursing timer, where the caregiver switches sides or saves.
    private var nursingCard: some View {
        Button {
            sheet = .nursing
        } label: {
            HStack(spacing: 12) {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Nursing in progress")
                            .font(.subheadline.weight(.semibold))
                        Text(nursing.activeSide.map { "\($0.label) side" } ?? "Paused")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "stopwatch.fill")
                        .foregroundStyle(NewbornEvent.feed.tint)
                }
                Spacer()
                Group {
                    if let start = nursing.liveTotalStart {
                        Text(timerInterval: start...Date.distantFuture, countsDown: false)
                    } else {
                        Text(TimeFormatting.mmss(nursing.totalSeconds))
                    }
                }
                .font(.title2.weight(.semibold).monospacedDigit())
                .multilineTextAlignment(.trailing)
                .fixedSize()
                .foregroundStyle(NewbornEvent.feed.tint)
            }
            .foregroundStyle(.primary)
            .padding(16)
            .background(NewbornEvent.feed.tint.opacity(0.10), in: .rect(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the nursing timer")
    }

    // MARK: Feed reminder countdown

    private var reminderCard: some View {
        let fire = FeedMath.reminderFireDate(lastFeed: feeds.first?.timestamp, interval: baby.feedReminderInterval)
        return NavigationLink {
            FeedDetailView(baby: baby)
        } label: {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, fire.timeIntervalSince(context.date))
                let elapsed = baby.feedReminderInterval - remaining
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Next feed reminder")
                                    .font(.subheadline.weight(.semibold))
                                Text("Alerts at \(TimeFormatting.clock(fire))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "bell.fill")
                                .foregroundStyle(NewbornEvent.feed.tint)
                        }
                        Spacer()
                        Text(countdown(remaining))
                            .font(.title2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(NewbornEvent.feed.tint)
                    }
                    ProgressView(value: min(max(elapsed, 0), baby.feedReminderInterval),
                                 total: baby.feedReminderInterval)
                        .tint(NewbornEvent.feed.tint)
                }
                .foregroundStyle(.primary)
                .padding(16)
                .background(NewbornEvent.feed.tint.opacity(0.10), in: .rect(cornerRadius: 22))
            }
        }
        .buttonStyle(.plain)
    }

    /// `h:mm:ss` while more than an hour out, otherwise `m:ss` — the at-a-glance
    /// countdown to the next reminder.
    private func countdown(_ interval: TimeInterval) -> String {
        let total = Int(interval.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    // MARK: Feeding turn

    /// Whose turn it is to feed next, for a shared baby (see FeedRotation). Shows only
    /// while feeds are a visible quick action. Informational only: it never alerts.
    @ViewBuilder
    private var feedTurnCard: some View {
        let visible = baby.visibleQuickActions
        if visible.contains(.feed) || visible.contains(.nursing),
           let next = FeedRotation.nextCaregiver(for: baby, feeds: Array(feeds)) {
            HStack(spacing: 12) {
                Image(systemName: "person.2.fill")
                    .font(.subheadline)
                    .frame(width: 30, height: 30)
                    .background(NewbornEvent.feed.tint.opacity(0.18), in: .rect(cornerRadius: 9))
                    .foregroundStyle(NewbornEvent.feed.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(FeedRotation.turnLabel(for: next)) to feed next")
                        .font(.subheadline.weight(.semibold))
                    if let lastFedBy {
                        Text("\(lastFedBy) fed last")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
            .accessibilityElement(children: .combine)
        }
    }

    /// Who did the latest feed, as "You" or their name. nil when it is not recorded.
    private var lastFedBy: String? {
        guard let feed = feeds.first else { return nil }
        if let id = feed.loggedByID, id == CurrentUserIdentity.shared.currentLoggedByID { return "You" }
        return feed.loggedByName?.nonEmpty
    }

    // MARK: Recent tiles

    /// A tile shows only while its type is still a visible quick action (story 16.11),
    /// so hiding what you don't track clears it from Recent too. Feeds keep their tile
    /// while *either* Feed or Nursing shows, because both log the same record.
    @ViewBuilder
    private var recentSection: some View {
        let visible = baby.visibleQuickActions
        let showFeed = visible.contains(.feed) || visible.contains(.nursing)
        let showSolids = visible.contains(.solids)
        let showDiaper = visible.contains(.diaper)
        let showPump = visible.contains(.pump)
        let count = [showFeed, showSolids, showDiaper, showPump].count { $0 }
        if count > 0 {
            VStack(alignment: .leading, spacing: 9) {
                sectionLabel("Recent")
                // Four tiles are too narrow for one row, so they go two by two.
                let columns = Array(repeating: GridItem(.flexible(), spacing: 9), count: count == 4 ? 2 : count)
                LazyVGrid(columns: columns, spacing: 9) {
                    if showFeed {
                        NavigationLink { FeedDetailView(baby: baby) } label: {
                            RecentTile(event: .feed, title: "Last feed",
                                       timestamp: feeds.first?.timestamp, detail: feedDetail)
                        }
                        .buttonStyle(.plain)
                    }

                    if showSolids {
                        NavigationLink { SolidsListView(baby: baby) } label: {
                            RecentTile(event: .solids, title: "Last solids",
                                       timestamp: meals.first?.timestamp, detail: meals.first?.foodNames)
                        }
                        .buttonStyle(.plain)
                    }

                    if showDiaper {
                        NavigationLink { DiaperListView(baby: baby) } label: {
                            RecentTile(event: .diaper, title: "Last change",
                                       timestamp: diapers.first?.timestamp, detail: diaperDetail)
                        }
                        .buttonStyle(.plain)
                    }

                    if showPump {
                        NavigationLink { PumpListView(baby: baby) } label: {
                            RecentTile(event: .pump, title: "Last pump",
                                       timestamp: pumps.first?.timestamp, detail: pumpDetail)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var feedDetail: String? {
        guard let feed = feeds.first else { return nil }
        switch feed.feedKind {
        case .bottle:
            let amount = feed.volume.map { unit.formatted(fromMilliliters: $0) }
            switch (amount, feed.bottle?.label.lowercased()) {
            case let (amount?, content?): return "\(amount) · \(content)"
            case let (amount?, nil): return amount
            case let (nil, content?): return content
            case (nil, nil): return "Bottle"
            }
        case .breast:
            if let minutes = feed.nursingMinutes { return "\(minutes) min" }
            return "Nursing"
        case .unspecified:
            return nil
        }
    }

    private var diaperDetail: String? {
        diapers.first?.diaperKind.label.lowercased()
    }

    private var pumpDetail: String? {
        pumps.first?.totalVolume.map { unit.formatted(fromMilliliters: $0) }
    }

    // MARK: Daily intake

    /// Today's bottle intake against the baby's daily target range, as a fill bar.
    /// Shows only once a target is set (Preferences → Daily feeding target) and while
    /// Feed is a visible quick action. Informational only: it never alerts.
    @ViewBuilder
    private var intakeCard: some View {
        if baby.visibleQuickActions.contains(.feed), let target = baby.dailyIntakeTarget {
            let total = DailyIntakeTarget.totalML(
                feeds.map { (timestamp: $0.timestamp, volume: $0.volume) }, on: Date())
            let status = target.status(totalML: total)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Label {
                        Text("Bottle intake today")
                            .font(.subheadline.weight(.semibold))
                    } icon: {
                        Image(systemName: "drop.fill")
                            .foregroundStyle(NewbornEvent.feed.tint)
                    }
                    Spacer()
                    Text(unit.formatted(fromMilliliters: total))
                        .font(.title3.weight(.semibold).monospacedDigit())
                }
                IntakeBar(totalML: total, target: target, tint: NewbornEvent.feed.tint)
                    .frame(height: 14)
                HStack {
                    Text("Target \(intakeRangeText(target))")
                    Spacer()
                    Text(intakeStatusText(status))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Bottle intake today")
            .accessibilityValue("\(unit.formatted(fromMilliliters: total)), target \(intakeRangeText(target)), \(intakeStatusText(status))")
        }
    }

    /// e.g. "16.0–24.0 oz", or a single amount when both ends are equal.
    private func intakeRangeText(_ target: DailyIntakeTarget) -> String {
        if abs(target.maxML - target.minML) < DailyIntakeTarget.toleranceML {
            return unit.formatted(fromMilliliters: target.minML)
        }
        return "\(unit.inputString(fromMilliliters: target.minML))–\(unit.formatted(fromMilliliters: target.maxML))"
    }

    private func intakeStatusText(_ status: DailyIntakeTarget.Status) -> String {
        switch status {
        case .below(let short): return "\(unit.formatted(fromMilliliters: short)) below range"
        case .within: return "Within range"
        case .above(let over): return "\(unit.formatted(fromMilliliters: over)) above range"
        }
    }

    // MARK: Daily totals

    /// One figure in the totals strip.
    private struct TotalCell: Identifiable {
        let id: String
        let value: String
        let label: String
    }

    /// Today's totals, limited to the types still visible on this baby's Home screen
    /// (story 16.11) so a hidden action leaves no leftover column. Feeds count while
    /// *either* Feed or Nursing shows, because both log the same record.
    private var todaysTotals: [TotalCell] {
        let visible = baby.visibleQuickActions
        let calendar = Calendar.current
        let now = Date()
        var cells: [TotalCell] = []

        if visible.contains(.feed) || visible.contains(.nursing) {
            let feedsToday = feeds.filter { calendar.isDate($0.timestamp, inSameDayAs: now) }.count
            cells.append(TotalCell(id: "feeds", value: "\(feedsToday)", label: "feeds"))
        }

        if visible.contains(.solids) {
            // Many days have no solids, so the column appears with the first meal.
            let mealsToday = meals.filter { calendar.isDate($0.timestamp, inSameDayAs: now) }.count
            if mealsToday > 0 {
                cells.append(TotalCell(id: "solids", value: "\(mealsToday)", label: "solids"))
            }
        }

        if visible.contains(.diaper) {
            let todayDiapers = diapers.filter { calendar.isDate($0.timestamp, inSameDayAs: now) }
            cells.append(TotalCell(id: "wet", value: "\(todayDiapers.filter(\.isWet).count)", label: "wet"))
            cells.append(TotalCell(id: "dirty", value: "\(todayDiapers.filter(\.isDirty).count)", label: "dirty"))
        }

        if visible.contains(.pump) {
            let pumped = pumps
                .filter { calendar.isDate($0.timestamp, inSameDayAs: now) }
                .reduce(0.0) { $0 + ($1.totalVolume ?? 0) }
            cells.append(TotalCell(id: "pumped",
                                   value: unit.inputString(fromMilliliters: pumped),
                                   label: "\(unit.abbreviation) pumped"))
        }

        if visible.contains(.sleep) {
            // Time asleep today: an in-progress sleep counts up to now; a sleep spanning
            // midnight contributes only the portion falling on today.
            let startOfDay = calendar.startOfDay(for: now)
            let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? now
            let sleptToday = sleeps.reduce(0.0) { total, sleep in
                let segStart = max(sleep.startDate, startOfDay)
                let segEnd = min(sleep.endDate ?? now, endOfDay)
                return total + max(0, segEnd.timeIntervalSince(segStart))
            }
            // With the schedule on, unlogged naps are assumed, so "0m" would be wrong.
            if sleptToday > 0 || !baby.showsSchedule {
                cells.append(TotalCell(id: "slept",
                                       value: sleptToday > 0 ? TimeFormatting.elapsedShort(sleptToday) : "0m",
                                       label: "slept"))
            }
        }

        return cells
    }

    @ViewBuilder
    private var totalsCard: some View {
        let cells = todaysTotals
        if !cells.isEmpty {
            HStack(spacing: 0) {
                ForEach(Array(cells.enumerated()), id: \.element.id) { index, cell in
                    if index > 0 { totalsDivider }
                    totalCell(cell.value, cell.label)
                }
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
        }
    }

    private func totalCell(_ value: String, _ label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 2)
    }

    private var totalsDivider: some View {
        Rectangle()
            .fill(Color(.separator))
            .frame(width: 1, height: 28)
    }

    // MARK: Quick log

    /// The quick-log row, carrying only the actions this baby shows (story 16.11).
    /// Hiding every action drops the section entirely; the Timeline's "Add past" menu
    /// still logs any type.
    @ViewBuilder
    private var quickLogSection: some View {
        let visible = baby.visibleQuickActions
        // Sleep is a stateful full-width toggle rather than a "log an event" button, so
        // it keeps its own row below the others.
        let buttons = visible.filter { $0 != .sleep }
        if !visible.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                sectionLabel("Log")
                GlassEffectContainer(spacing: 10) {
                    VStack(spacing: 10) {
                        // Five buttons are too narrow for one row.
                        let firstRow = buttons.count > 4 ? 3 : buttons.count
                        quickLogRow(buttons.prefix(firstRow))
                        quickLogRow(buttons.dropFirst(firstRow))
                        if visible.contains(.sleep) {
                            SleepToggleButton(babyID: baby.id, openSleep: currentSleep)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func quickLogRow(_ actions: ArraySlice<QuickAction>) -> some View {
        if !actions.isEmpty {
            HStack(spacing: 10) {
                ForEach(actions) { quickLogButton($0) }
            }
        }
    }

    /// One quick-log button. Nursing opens the live timer (story 8.1); the rest open a
    /// create editor for their type.
    private func quickLogButton(_ action: QuickAction) -> some View {
        Button {
            sheet = logSheet(for: action)
        } label: {
            VStack(spacing: 8) {
                Image(systemName: action.symbolName)
                    .font(.title2)
                Text(action.title)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }
        .buttonStyle(.glassProminent)
        .tint(action.tint)
        .accessibilityHint(action == .nursing
                           ? "Opens the live nursing timer"
                           : "Opens a new \(action.title.lowercased()) to log")
    }

    /// The sheet a quick action presents. Sleep has none — it is the stateful toggle.
    private func logSheet(for action: QuickAction) -> LogSheet? {
        switch action {
        case .feed: return .feed
        case .nursing: return .nursing
        case .solids: return .solids
        case .diaper: return .diaper
        case .pump: return .pump
        case .sleep: return nil
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.leading, 2)
    }
}

// MARK: - Intake fill bar

/// A horizontal bar that fills with today's intake. The target range is a tinted band
/// with a tick at each end, and the bar runs a little past the top of the range so a
/// total above it still shows as extra fill.
private struct IntakeBar: View {
    let totalML: Double
    let target: DailyIntakeTarget
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let scale = target.scaleML(totalML: totalML)
            let x = { (ml: Double) -> CGFloat in width * CGFloat(min(max(ml / scale, 0), 1)) }
            let bandStart = x(target.minML)
            let bandEnd = x(target.maxML)

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Color(.tertiarySystemFill))
                Rectangle()
                    .fill(tint.opacity(0.25))
                    .frame(width: max(bandEnd - bandStart, 2))
                    .offset(x: bandStart)
                Capsule()
                    .fill(tint)
                    .frame(width: totalML > 0 ? max(x(totalML), height) : 0)
                ForEach([bandStart, bandEnd], id: \.self) { edge in
                    Rectangle()
                        .fill(Color.primary.opacity(0.35))
                        .frame(width: 2)
                        .offset(x: min(edge, width - 2))
                }
            }
            .clipShape(.capsule)
        }
        .animation(.easeOut(duration: 0.3), value: totalML)
    }
}

// MARK: - Recent tile

private struct RecentTile: View {
    let event: NewbornEvent
    let title: String
    let timestamp: Date?
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: event.symbolName)
                .font(.subheadline)
                .frame(width: 30, height: 30)
                .background(event.tint.opacity(0.18), in: .rect(cornerRadius: 9))
                .foregroundStyle(event.tint)

            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if let timestamp {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(TimeFormatting.elapsedShort(context.date.timeIntervalSince(timestamp)))
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
            } else {
                Text("—")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }

            Text(detail ?? "Not logged")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }
}
