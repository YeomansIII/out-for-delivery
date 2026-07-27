//
//  EditSleepView.swift
//  Out for Delivery
//
//  Bottom-sheet editor for a sleep session: when the baby fell asleep, whether they
//  are still asleep, and — once awake — when they woke, plus an optional note. Used to
//  correct a mistyped time from the dashboard toggle and to backfill a past sleep from
//  the timeline's "Add past" menu.
//
//  Like EditDiaperView it works in two modes:
//  - **Create** (`init(creating:)`): edits an in-memory draft and reports it on Save;
//    the caller inserts the sleep only on confirm.
//  - **Edit** (`init(editing:)`): pre-filled from an existing session.
//

import SwiftUI

struct EditSleepView: View {
    /// The values the editor collects; the caller decides whether to insert or update.
    struct Draft {
        var startDate: Date
        /// nil when the baby is still asleep (an in-progress session).
        var endDate: Date?
        var note: String?
    }

    private let navTitle: String
    let onSave: (Draft) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var startDate: Date
    @State private var stillAsleep: Bool
    @State private var endDate: Date
    @State private var note: String

    /// Create a new sleep, defaulting to a completed session ending now.
    init(creating startDate: Date = Date(), onSave: @escaping (Draft) -> Void) {
        self.navTitle = "Log Sleep"
        self.onSave = onSave
        _startDate = State(initialValue: startDate)
        _stillAsleep = State(initialValue: false)
        _endDate = State(initialValue: Date())
        _note = State(initialValue: "")
    }

    /// Edit an existing sleep.
    init(editing sleep: Sleep, onSave: @escaping (Draft) -> Void) {
        self.navTitle = "Edit Sleep"
        self.onSave = onSave
        _startDate = State(initialValue: sleep.startDate)
        _stillAsleep = State(initialValue: sleep.endDate == nil)
        _endDate = State(initialValue: sleep.endDate ?? Date())
        _note = State(initialValue: sleep.note ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Fell asleep") {
                    DatePicker(
                        "Asleep at",
                        selection: $startDate,
                        in: ...Date(),
                        displayedComponents: [.date, .hourAndMinute]
                    )
                }

                Section {
                    Toggle("Still asleep", isOn: $stillAsleep.animation(.snappy))
                    if !stillAsleep {
                        DatePicker(
                            "Awake at",
                            selection: $endDate,
                            in: endRange,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                    }
                }

                Section("Note") {
                    TextField("Optional", text: $note, axis: .vertical)
                        .lineLimit(1...3)
                }
            }
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) { saveBar }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    /// A valid wake-time range: never before the start, never in the future. `max`
    /// keeps the bounds ordered even if the start is (unexpectedly) at or after now.
    private var endRange: ClosedRange<Date> {
        let upper = max(startDate, Date())
        return startDate...upper
    }

    // MARK: - Save

    private var saveBar: some View {
        VStack(spacing: 8) {
            Button {
                onSave(Draft(
                    startDate: startDate,
                    endDate: stillAsleep ? nil : max(endDate, startDate),
                    note: note
                ))
                dismiss()
            } label: {
                Text("Save sleep")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(NewbornEvent.sleep.tint)
            .controlSize(.large)

            if let attribution {
                Text(attribution)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(.bar)
    }

    /// Quiet "Logging by NAME" line; nil for solo users (no name resolved).
    private var attribution: String? {
        guard let name = CurrentUserIdentity.shared.currentLoggedByName, !name.isEmpty else { return nil }
        return "Logging by \(name)"
    }
}
