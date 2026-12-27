import SwiftUI

/// Multi-account manager (inspired by MultiStore): switch between multiple .p12 + Profile,
/// App Store Connect API keys, or future Apple ID accounts.
struct AccountsView: View {
    @Bindable var store: AccountStore
    @Binding var keys: SigningKeys?
    let check: DeviceCheck
    let anisette: AnisetteStore

    @State private var adding = false
    @State private var newKeys: SigningKeys?
    @State private var renaming: AccountStore.Account?
    @State private var renameText = ""

    var body: some View {
        Form {
            if !store.accounts.isEmpty {
                Section("Accounts") {
                    ForEach(store.accounts) { account in
                        Button {
                            store.setActive(account)
                            keys = account.keys
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: store.activeID == account.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(store.activeID == account.id ? Color.accentColor : Color.secondary)
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.label).foregroundStyle(.primary).font(.body.weight(.medium))
                                    HStack(spacing: 6) {
                                        Text(account.kind.rawValue)
                                        if !account.keys.team.isEmpty {
                                            Text("· \(account.keys.team)")
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Delete", role: .destructive) {
                                store.remove(account)
                                keys = store.active?.keys
                            }
                            Button("Rename") {
                                renameText = account.label
                                renaming = account
                            }
                            .tint(.indigo)
                        }
                    }
                }
            }

            Section {
                Button("Add Account", systemImage: "plus.circle.fill") {
                    newKeys = nil
                    adding = true
                }
            } footer: {
                Text("Switch between multiple certificates or Apple Developer accounts anytime, just like MultiStore.")
            }

            if let active = store.active {
                Section("Active Account") {
                    LabeledContent("Label", value: active.label)
                    LabeledContent("Type", value: active.kind.rawValue)
                    if !active.keys.team.isEmpty {
                        LabeledContent("Team", value: active.keys.team)
                    }
                    if !active.keys.udid.isEmpty {
                        LabeledContent("UDID") {
                            Text(active.keys.udid).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    Button("Clear Cached Profiles") {
                        ProfileCache.clear()
                    }
                }
            }
        }
        .navigationTitle("Accounts")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) {
            NavigationStack {
                Form {
                    KeySetup(keys: $newKeys, check: check, anisette: anisette)
                }
                .scrollDismissesKeyboard(.interactively)
                .navigationTitle("Add Account")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { adding = false }
                    }
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                    }
                }
            }
            .onChange(of: newKeys == nil) {
                if let created = newKeys {
                    store.add(keys: created, label: created.displayName)
                    keys = created
                    adding = false
                }
            }
        }
        .alert("Rename Account", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") {
                if let renaming { store.rename(renaming, to: renameText) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }
}
