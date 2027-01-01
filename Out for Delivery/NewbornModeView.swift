//
//  NewbornModeView.swift
//  Out for Delivery
//
//  Newborn-mode home: an at-a-glance dashboard for the active baby (Epic 11). Shows
//  what comes next, the feed-on-demand countdown, and one tile per activity (ActivityTile)
//  with the time since the last one and a button to log another. A tile pushes to that
//  activity's log, where events are reviewed and edited.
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

    @Environment(\.dynamicTypeSize) private var typeSize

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
            VStack(spacing: 12) {
                scheduleCard
                if nursingInProgress {
                    nursingCard
                }
                if reminderIsArmed {
                    reminderCard
                }
                activityTiles
                intakeCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(.systemGroupedBackground))
        .navigationSubtitle(baby.ageDescription)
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

    // MARK: Activities

    /// One tile for each activity this baby shows (story 16.11), two to a row. An odd one
    /// out takes a whole row. Hiding an activity only affects Home: the Timeline's "Add
    /// past" menu still logs every type.
    private var activityTiles: some View {
        TimelineView(.everyMinute) { context in
            // An event logged seconds ago must not count as the future.
            let now = max(context.date, Date())
            let actions = baby.visibleQuickActions
            let perRow = typeSize.isAccessibilitySize ? 1 : 2
            VStack(spacing: 10) {
                ForEach(Array(stride(from: 0, to: actions.count, by: perRow)), id: \.self) { start in
                    HStack(spacing: 10) {
                        ForEach(actions[start..<min(start + perRow, actions.count)]) { tile($0, now: now) }
                    }
                    // Gives both tiles the height of the taller one.
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func tile(_ action: QuickAction, now: Date) -> some View {
        switch action {
        case .feed:
            ActivityTile(action: action, status: feedStatus(now: now), logSymbol: "plus", logLabel: "Log feed",
                         onLog: { sheet = .feed }) { FeedDetailView(baby: baby) }
        case .nursing:
            ActivityTile(action: action, status: nursingStatus(now: now), logSymbol: "stopwatch.fill",
                         logLabel: "Open nursing timer",
                         onLog: { sheet = .nursing }) { FeedDetailView(baby: baby) }
        case .solids:
            ActivityTile(action: action, status: solidsStatus(now: now), logSymbol: "plus", logLabel: "Log solids",
                         onLog: { sheet = .solids }) { SolidsListView(baby: baby) }
        case .diaper:
            ActivityTile(action: action, status: diaperStatus(now: now), logSymbol: "plus", logLabel: "Log diaper",
                         onLog: { sheet = .diaper }) { DiaperListView(baby: baby) }
        case .pump:
            ActivityTile(action: action, status: pumpStatus(now: now), logSymbol: "plus", logLabel: "Log pump",
                         onLog: { sheet = .pump }) { PumpListView(baby: baby) }
        case .sleep:
            let isAsleep = currentSleep != nil
            ActivityTile(action: action, status: sleepStatus, logSymbol: isAsleep ? "sun.max.fill" : "moon.zzz.fill",
                         logLabel: isAsleep ? "Log awake" : "Log asleep",
                         onLog: toggleSleep) { BabyTimelineView(baby: baby, filter: .sleeps) }
        }
    }

    /// The latest feed of any kind, because both kinds reset the time since the last feed.
    private func feedStatus(now: Date) -> ActivityStatus {
        guard let feed = feeds.first else { return ActivityStatus(value: "—", detail: nextTurn ?? "Not logged") }
        return ActivityStatus(value: ActivityStatus.ago(feed.timestamp, now: now), detail: feedDetail(feed, turn: nextTurn))
    }

    /// The latest nursing feed. Carries the feeding turn only when the Feed tile is hidden.
    private func nursingStatus(now: Date) -> ActivityStatus {
        let turn = baby.visibleQuickActions.contains(.feed) ? nil : nextTurn
        guard let feed = feeds.first(where: { $0.feedKind == .breast }) else {
            return ActivityStatus(value: "—", detail: turn ?? "Not logged")
        }
        return ActivityStatus(value: ActivityStatus.ago(feed.timestamp, now: now), detail: feedDetail(feed, turn: turn))
    }

    /// Whose turn it is to feed, for a shared baby (see FeedRotation), e.g. "Sam's turn next".
    private var nextTurn: String? {
        FeedRotation.nextCaregiver(for: baby, feeds: Array(feeds)).map { "\(FeedRotation.turnLabel(for: $0)) next" }
    }

    /// The amount or length, then whose turn is next, or what was in the bottle.
    private func feedDetail(_ feed: Feed, turn: String?) -> String? {
        let parts: [String?] = switch feed.feedKind {
        case .bottle: [feed.volume.map { unit.formatted(fromMilliliters: $0) } ?? "Bottle", turn ?? feed.bottle?.label.lowercased()]
        case .breast: [feed.nursingMinutes.map { "\($0) min nursing" } ?? "Nursing", turn]
        case .unspecified: [turn]
        }
        let known = parts.compactMap(\.self)
        return known.isEmpty ? nil : known.joined(separator: " · ")
    }

    private func solidsStatus(now: Date) -> ActivityStatus {
        guard let meal = meals.first else { return .notLogged }
        return ActivityStatus(value: ActivityStatus.ago(meal.timestamp, now: now), detail: meal.foodNames)
    }

    /// The last change, with today's wet and dirty counts.
    private func diaperStatus(now: Date) -> ActivityStatus {
        guard let last = diapers.first else { return .notLogged }
        let today = diapers.prefix { Calendar.current.isDate($0.timestamp, inSameDayAs: now) }
        let counts = "\(today.count(where: \.isWet)) wet, \(today.count(where: \.isDirty)) dirty today"
        return ActivityStatus(value: ActivityStatus.ago(last.timestamp, now: now), detail: counts)
    }

    /// The last pump, with today's total.
    private func pumpStatus(now: Date) -> ActivityStatus {
        guard let last = pumps.first else { return .notLogged }
        let today = pumps
            .prefix { Calendar.current.isDate($0.timestamp, inSameDayAs: now) }
            .reduce(0.0) { $0 + ($1.totalVolume ?? 0) }
        return ActivityStatus(value: ActivityStatus.ago(last.timestamp, now: now),
                              detail: "\(unit.formatted(fromMilliliters: today)) today")
    }

    private var sleepStatus: ActivityStatus {
        let schedule = currentSchedule
        func since(_ word: String, _ date: Date, _ detail: String? = nil) -> ActivityStatus {
            ActivityStatus(value: "\(word) \(TimeFormatting.elapsedShort(schedule.now.timeIntervalSince(date)))",
                           detail: detail ?? "since \(TimeFormatting.clock(date))")
        }
        if let open = currentSleep { return since("Asleep", open.startDate) }
        if baby.showsSchedule, let plan = schedule.plan {
            // With the schedule on, sleep nobody logged is assumed to go to plan, so the
            // last logged sleep alone would be wrong here.
            if let nap = schedule.assumedActiveNap {
                return ActivityStatus(value: "Nap \(nap.number)", detail: "Going by the plan")
            }
            if schedule.log.nightStart != nil, schedule.log.nightIsAssumed {
                return ActivityStatus(value: "Asleep", detail: "Going by the plan")
            }
            if schedule.log.nightStart == nil,
               let woke = plan.naps.last(where: { $0.state == .done })?.end ?? schedule.log.wake {
                return since("Awake", woke)
            }
        }
        // An end from days ago means sleep is not being logged, not that the baby is awake.
        guard let woke = sleeps.first?.endDate, schedule.now.timeIntervalSince(woke) < 86_400 else { return .notLogged }
        return since("Awake", woke, baby.showsSchedule ? nil : sleptTodayText(now: schedule.now))
    }

    /// Logged sleep that falls on today, e.g. "3h 5m slept today". nil when there is none.
    private func sleptTodayText(now: Date) -> String? {
        let startOfDay = Calendar.current.startOfDay(for: now)
        let slept = sleeps.reduce(0.0) { total, sleep in
            total + max(0, (sleep.endDate ?? now).timeIntervalSince(max(sleep.startDate, startOfDay)))
        }
        return slept > 0 ? "\(TimeFormatting.elapsedShort(slept)) slept today" : nil
    }

    private func toggleSleep() {
        if currentSleep != nil {
            SleepService.shared.endSleep(for: baby.id)
        } else {
            SleepService.shared.startSleep(for: baby.id)
        }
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
