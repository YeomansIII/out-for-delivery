//
//  FamilyView.swift
//  Out for Delivery
//
//  Sharing overview: a single place to see what is shared and with whom. Lists the
//  contraction history and each baby with its current share status; tapping a row
//  opens that record's own share controls (RecordShareView), where you invite
//  caregivers, see the roster, and stop or leave the share.
//
//  Sharing is now per-record (each baby is its own share root, contractions share via
//  the per-user labor log), so this screen is just the directory into those controls.
//  This is content-layer UI: a standard List with standard materials.
//

import SwiftUI
import CoreData

struct FamilyView: View {
    @Environment(\.dismiss) private var dismiss

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: true)]
    ) private var allBabies: FetchedResults<Baby>

    /// The record whose share controls are presented, if any.
    @State private var target: ShareTarget?
    /// "Your name" as typed. Saved on Return, Done, or when the sheet closes. Starts
    /// with only a chosen name, so closing the sheet never pins the iCloud name.
    @State private var name = CurrentUserIdentity.shared.customName ?? ""

    private var activeBabies: [Baby] { allBabies.filter { !$0.isArchived } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // Placeholder: the iCloud name in use when no name is chosen.
                    TextField(CurrentUserIdentity.shared.currentLoggedByName ?? "Your name", text: $name)
                        .textContentType(.givenName)
                        .submitLabel(.done)
                        .onSubmit(saveName)
                } header: {
                    Text("Your name")
                } footer: {
                    Text("The people you share with see this name on the entries you log and for whose turn it is to feed.")
                }

                Section {
                    overviewRow(
                        title: "Contraction history",
                        objectID: PersistenceController.shared.laborLog.objectID,
                        systemImage: "stopwatch"
                    )
                } header: {
                    Text("Contractions")
                } footer: {
                    Text("Share your contraction history with a partner so you both follow the same log.")
                }

                if !activeBabies.isEmpty {
                    Section {
                        ForEach(activeBabies) { baby in
                            overviewRow(
                                title: baby.name,
                                objectID: baby.objectID,
                                systemImage: "figure.child"
                            )
                        }
                    } header: {
                        Text("Babies")
                    } footer: {
                        Text("Each baby is shared on its own, so you can share one baby with a caregiver while another stays private.")
                    }
                }
            }
            .navigationTitle("Family & Caregivers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        saveName()
                        dismiss()
                    }
                }
            }
            .sheet(item: $target) { target in
                RecordShareView(target: target)
            }
        }
        .presentationDetents([.medium, .large])
        .onDisappear(perform: saveName)
    }

    /// Saves the typed name. An empty name goes back to the iCloud name.
    private func saveName() {
        CurrentUserIdentity.shared.setDisplayName(name)
    }

    private func overviewRow(title: String, objectID: NSManagedObjectID, systemImage: String) -> some View {
        let isShared = SharingManager.shared.isShared(objectID)
        return Button {
            target = ShareTarget(objectID: objectID, title: title)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                Text(isShared ? "Shared" : "Just you")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isShared ? .green : .secondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(isShared ? "shared" : "not shared")")
        .accessibilityHint("Opens sharing controls")
    }
}
