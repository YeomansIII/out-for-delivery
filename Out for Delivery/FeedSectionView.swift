//
//  FeedSectionView.swift
//  Out for Delivery
//
//  The feed-tracking portion of the newborn dashboard for one baby: a live
//  "time since last feed" readout (tap to edit the last feed), Log Bottle / Log
//  Breast actions that open a pre-typed editor (the feed is created on Save), the
//  recent-feeds list (edit / delete), the per-baby feed-on-demand reminder controls,
//  and the passive Lock Screen "time since last feed" clock toggle.
//

import SwiftUI
import CoreData
import UniformTypeIdentifiers

struct FeedSectionView: View {
    @ObservedObject var baby: Baby
    @FetchRequest private var feeds: FetchedResults<Feed>

    @State private var appState = AppState.shared
    @State private var sheet: FeedSheet?

    @State private var showCSVImporter = false
    @State private var importResultMessage = ""
    @State private var showImportResult = false

    /// Device-local, so it is mirrored here rather than bound to the synced Baby.
    @State private var feedClockEnabled: Bool

    /// Which editor sheet is shown. Create mode carries no model (the feed is
    /// inserted only on Save), so presenting it never races an insert-driven
    /// re-render. Edit mode keys on `Feed.id` (our stable UUID), not the managed
    /// object's `objectID`, which can change from temporary to permanent on save
    /// and would otherwise dismiss the sheet.
    private enum FeedSheet: Identifiable {
        case create(FeedKind)
        case edit(Feed)

        var id: String {
            switch self {
            case .create(let kind): return "create-\(kind.rawValue)"
            case .edit(let feed): return "edit-\(feed.id.uuidString)"
            }
        }
    }

    /// Preset reminder intervals offered in the picker.
    private let intervalOptions: [TimeInterval] = [2, 2.5, 3, 3.5, 4].map { $0 * 3600 }

    init(baby: Baby) {
        _baby = ObservedObject(wrappedValue: baby)
        let id = baby.id
        _feedClockEnabled = State(initialValue: FeedClockActivityManager.shared.isEnabled(for: id))
        _feeds = FetchRequest(
            sortDescriptors: [NSSortDescriptor(key: "timestamp", ascending: false)],
            predicate: NSPredicate(format: "babyID == %@", id as CVarArg)
        )
    }

    private var lastFeed: Feed? { feeds.first }

    var body: some View {
        Group {
            statusSection
            logButtonSection
            unitsSection
            reminderSection
            feedClockSection
            if !feeds.isEmpty { recentSection }
            dataSection
        }
        .fileImporter(
            isPresented: $showCSVImporter,
            allowedContentTypes: [.commaSeparatedText]
        ) { result in
            handleImport(result)
        }
        .alert("Import", isPresented: $showImportResult) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importResultMessage)
        }
        .sheet(item: $sheet) { which in
            switch which {
            case .create(let kind):
                EditFeedView(creating: kind, baby: baby) { draft in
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
            case .edit(let feed):
                EditFeedView(editing: feed, baby: baby) { draft in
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
            }
        }
    }

    // MARK: - Export / Import

    private var dataSection: some View {
        Section {
            if let url = feedCSVURL {
                ShareLink(item: url) {
                    Label("Export feeds", systemImage: "square.and.arrow.up")
                }
            }
            Button {
                showCSVImporter = true
            } label: {
                Label("Import feeds", systemImage: "square.and.arrow.down")
            }
        } header: {
            Text("Feed data")
        } footer: {
            Text("Export this baby's feeds, or import a feeds CSV into this baby. Duplicate entries are skipped.")
        }
    }

    private var feedCSVURL: URL? {
        feeds.isEmpty ? nil : CSVExporter.makeFeedCSV(feeds: Array(feeds))
    }

    /// Imports a picked CSV into this baby and shows the result.
    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            do {
                let summary = try CSVImport.importFile(
                    at: url,
                    context: CSVImportContext(activeBabyID: baby.id)
                )
                importResultMessage = summary.message
            } catch {
                importResultMessage = error.localizedDescription
            }
        case .failure(let error):
            importResultMessage = error.localizedDescription
        }
        showImportResult = true
    }

    // MARK: - Status

    private var statusSection: some View {
        Section("Feeding") {
            if let last = lastFeed {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Last feed")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(TimeFormatting.clock(last.timestamp))
                                .font(.title3.weight(.semibold))
                        }
                        Spacer()
                        Text("\(TimeFormatting.elapsedShort(context.date.timeIntervalSince(last.timestamp))) ago")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { sheet = .edit(last) }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Last feed at \(TimeFormatting.clock(last.timestamp))")
                    .accessibilityHint("Double tap to edit")
                    .accessibilityAddTraits(.isButton)
                }
            } else {
                Text("No feeds logged yet.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Log

    private var logButtonSection: some View {
        Section {
            HStack(spacing: 12) {
                logButton("Log Bottle", kind: .bottle)
                logButton("Log Breast", kind: .breast)
            }
            .listRowBackground(Color.clear)
        }
    }

    /// Opens the editor pre-typed to `kind` (defaulting to now). The feed is created
    /// on Save, so the type is pre-picked and entering time / volume / minutes takes
    /// the fewest taps — and nothing is inserted while the sheet is appearing.
    private func logButton(_ title: String, kind: FeedKind) -> some View {
        Button {
            sheet = .create(kind)
        } label: {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .accessibilityHint("Opens a new \(kind.label.lowercased()) feed to log")
    }

    // MARK: - Units

    private var unitsSection: some View {
        @Bindable var appState = appState
        return Section("Bottle volume") {
            Picker("Unit", selection: $appState.volumeUnit) {
                ForEach(VolumeUnit.allCases, id: \.self) { unit in
                    Text(unit.label).tag(unit)
                }
            }
        }
    }

    // MARK: - Reminder settings

    private var reminderSection: some View {
        Section {
            Toggle("Feed-on-demand reminder", isOn: $baby.feedReminderEnabled)
                .onChange(of: baby.feedReminderEnabled) {
                    Task { await FeedReminderManager.shared.reschedule(for: baby) }
                }

            if baby.feedReminderEnabled {
                Picker("Remind after", selection: $baby.feedReminderInterval) {
                    ForEach(intervalOptions, id: \.self) { seconds in
                        Text(intervalLabel(seconds)).tag(seconds)
                    }
                }
                .onChange(of: baby.feedReminderInterval) {
                    Task { await FeedReminderManager.shared.reschedule(for: baby) }
                }

                Toggle("Adapt to baby's pattern", isOn: $baby.feedReminderAdaptive)
                    .onChange(of: baby.feedReminderAdaptive) {
                        Task { await FeedReminderManager.shared.reschedule(for: baby) }
                    }

                if baby.feedReminderAdaptive {
                    Picker("Never wait longer than", selection: $baby.feedReminderMaxInterval) {
                        ForEach(maxIntervalOptions, id: \.self) { seconds in
                            Text(intervalLabel(seconds)).tag(seconds)
                        }
                    }
                    .onChange(of: baby.feedReminderMaxInterval) {
                        Task { await FeedReminderManager.shared.reschedule(for: baby) }
                    }

                    HStack {
                        Text("Using now")
                        Spacer()
                        Text(adaptiveExplanation)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    .font(.footnote)
                }

                if let fire = nextReminderFire {
                    HStack {
                        Text("Next reminder")
                        Spacer()
                        Text(TimeFormatting.clock(fire))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
        } header: {
            Text("Reminder")
        } footer: {
            Text(baby.feedReminderAdaptive
                 ? "The reminder follows how long \(baby.name.isEmpty ? "your baby" : baby.name) usually goes between feeds at this time of day, never waiting longer than the limit above. It falls back to \"Remind after\" until there's enough history. An alarm sounds if no feed is logged in time (even on silent or in a Focus)."
                 : "If no feed is logged within the interval, an alarm sounds (even on silent or in a Focus), like the Clock app's alarm. Logging a feed resets the timer.")
        }
    }

    // MARK: - Lock Screen clock

    private var feedClockSection: some View {
        Section {
            Toggle("Time since last feed", isOn: $feedClockEnabled)
                .onChange(of: feedClockEnabled) {
                    FeedClockActivityManager.shared.setEnabled(feedClockEnabled, for: baby.id)
                }
        } header: {
            Text("Lock Screen")
        } footer: {
            Text(feedClockFooter)
        }
    }

    private var feedClockFooter: String {
        if feedClockEnabled && !FeedClockActivityManager.shared.areActivitiesEnabled {
            return "Live Activities are off for this app. Turn them on in Settings to see the clock."
        }
        return "Shows a live clock of the time since the last feed on the Lock Screen and in the Dynamic Island. It never sounds an alert. This setting applies to this iPhone only. While a reminder counts down, the reminder shows there instead."
    }

    /// What the adaptive interval currently resolves to, and whether it's actually the
    /// learned value or the configured fallback. Keeps the caregiver able to see what
    /// the model is doing rather than having to trust it blind.
    private var adaptiveExplanation: String {
        let effective = FeedService.shared.effectiveReminderInterval(for: baby)
        let label = TimeFormatting.elapsedShort(effective)
        return effective == baby.feedReminderInterval && !hasLearnedInterval
            ? "\(label) · still learning"
            : "\(label) · from this time of day"
    }

    /// Whether the model actually produced the interval in use (as opposed to the
    /// configured value coinciding with it).
    private var hasLearnedInterval: Bool {
        guard let last = lastFeed?.timestamp else { return false }
        let insights = FeedService.shared.insights(for: baby.id)
        guard insights.hasAdaptiveBaseline else { return false }
        return insights.stats(atHour: insights.hourOfDay(last))?.isConfident == true
    }

    /// Ceiling options for the adaptive interval.
    private var maxIntervalOptions: [TimeInterval] {
        [2.5, 3, 3.5, 4, 4.5, 5, 6].map { $0 * 3600 }
    }

    /// The fire time of the currently-armed reminder, derived from synced state so it
    /// stays reactive and hides once a Stop syncs in or the window lapses. Uses the
    /// effective (possibly adaptive) interval so the preview matches what will fire.
    private var nextReminderFire: Date? {
        guard case let .arm(fireDate, _) = FeedMath.reminderDecision(
            enabled: baby.feedReminderEnabled,
            archived: baby.isArchived,
            lastFeed: lastFeed?.timestamp,
            interval: FeedService.shared.effectiveReminderInterval(for: baby),
            acknowledgedAt: baby.feedReminderAcknowledgedAt) else { return nil }
        return fireDate
    }

    private func intervalLabel(_ seconds: TimeInterval) -> String {
        let hours = seconds / 3600
        if hours == hours.rounded() {
            return "\(Int(hours)) hours"
        }
        return String(format: "%.1f hours", hours)
    }

    // MARK: - Recent

    private var recentSection: some View {
        Section("Recent") {
            ForEach(Array(feeds.prefix(10).enumerated()), id: \.element.id) { offset, feed in
                FeedRowView(
                    feed: feed,
                    number: feeds.count - offset,
                    interval: interval(before: feed),
                    onEdit: { sheet = .edit(feed) },
                    onDelete: { FeedService.shared.delete(feed) }
                )
            }
        }
    }

    /// Start-to-start interval from the feed before `feed` (feeds are newest-first).
    private func interval(before feed: Feed) -> TimeInterval? {
        guard let idx = feeds.firstIndex(where: { $0.id == feed.id }), idx + 1 < feeds.count else {
            return nil
        }
        let previous = feeds[idx + 1]
        return feed.timestamp.timeIntervalSince(previous.timestamp)
    }
}
