import SwiftUI

/// Multi-account manager (inspired by MultiStore): switch between multiple .p12 + Profile,
/// App Store Connect API keys, or future Apple ID accounts.
struct AccountsView: View {
    @Bindable var store: AccountStore
    @Binding var keys: SigningKeys?
    let check: DeviceCheck
    let localDev: LocalDevVPN
    let signedApps: SignedAppsStore
    let queue: InstallQueue
    let onShowInstall: () -> Void

    @State private var adding = false
    @State private var newKeys: SigningKeys?
    @State private var renaming: AccountStore.Account?
    @State private var renameText = ""
    @State private var resetNote: String?
    @State private var shareItem: CertificateExporter.ShareItem?
    @State private var exportError: String?
    @State private var toast: String?

    var body: some View {
        Form {
            if !store.accounts.isEmpty {
                Section("Accounts") {
                    ForEach(store.accounts) { account in
                        let locked = account.kind == .appleID && !localDev.isOnline
                        Button {
                            store.setActive(account)
                            keys = account.keys
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: store.activeID == account.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(locked ? Color.secondary.opacity(0.5) : (store.activeID == account.id ? Color.accentColor : Color.secondary))
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.label)
                                        .foregroundStyle(locked ? .secondary : .primary)
                                        .font(.body.weight(.medium))
                                    HStack(spacing: 6) {
                                        if locked {
                                            Text(localDev.isChecking ? "Checking LocalDevVPN…" : "Turn on LocalDevVPN")
                                        } else {
                                            Text(account.kind.rawValue)
                                            if !account.keys.team.isEmpty {
                                                Text(account.keys.team)
                                            }
                                            let count = signedApps.apps(for: account).count
                                            if count > 0 {
                                                Text("\(count) \(count == 1 ? "app" : "apps")")
                                            }
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .disabled(locked)
                        .contextMenu {
                            let accountApps = signedApps.apps(for: account)
                            if !accountApps.isEmpty {
                                Button("Refresh Apps (\(accountApps.count))", systemImage: "arrow.clockwise") {
                                    queue.refresh(accountApps, using: account)
                                    onShowInstall()
                                }
                                Divider()
                            }
                            AccountExportMenuItems(
                                account: account,
                                onExport: { export($0, from: account) },
                                onCopyPassword: { copyPassword($0) }
                            )
                            if CertificateExporter.canExportAny(account.keys) {
                                Divider()
                            }
                            Button("Rename", systemImage: "pencil") {
                                renameText = account.label
                                renaming = account
                            }
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                store.remove(account)
                                keys = store.active?.keys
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
                    if !localDev.isOnline && store.accounts.contains(where: { $0.kind == .appleID }) {
                        Button {
                            Task { await localDev.checkTunnel() }
                        } label: {
                            HStack {
                                Text(localDev.isChecking ? "Checking LocalDevVPN…" : "Check LocalDevVPN")
                                if localDev.isChecking {
                                    Spacer()
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(localDev.isChecking)
                    }
                }
            }

            Section {
                Button("Add Account", systemImage: "plus.circle.fill") {
                    newKeys = nil
                    adding = true
                }
            } footer: {
                Text("Switch between multiple certificates or Apple Developer accounts anytime. Press and hold an account to export its certificate.")
            }

            if let active = store.active {
                Section {
                    LabeledContent("Label", value: active.label)
                    LabeledContent("Type", value: active.kind.rawValue)
                    if active.kind == .appleID {
                        LabeledContent("Anisette", value: active.keys.apple_state_id != nil ? "On-Device (Local)" : "Re-login Required")
                    }
                    if !active.keys.team.isEmpty {
                        LabeledContent("Team", value: active.keys.team)
                    }
                    if !active.keys.udid.isEmpty {
                        LabeledContent("UDID") {
                            Text(active.keys.udid).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    let activeApps = signedApps.apps(for: active)
                    if !activeApps.isEmpty {
                        Button("Refresh Apps (\(activeApps.count))", systemImage: "arrow.clockwise") {
                            queue.refresh(activeApps, using: active)
                            onShowInstall()
                        }
                    }
                    if CertificateExporter.canExportAny(active.keys) {
                        Menu("Export Certificate", systemImage: "square.and.arrow.up") {
                            AccountExportMenuItems(
                                account: active,
                                onExport: { export($0, from: active) },
                                onCopyPassword: { copyPassword($0) }
                            )
                        }
                    }
                    Button("Clear Cached Profiles") {
                        ProfileCache.clear()
                    }
                    if let stateID = active.keys.apple_state_id, !stateID.isEmpty {
                        Button("Reset Local Anisette", role: .destructive) {
                            AppleAuth.deleteState(for: stateID)
                            ProfileCache.clear()
                            resetNote = "Local Anisette reset. Remove and add this Apple ID again to sign in with a fresh device identity."
                        }
                    }
                } header: {
                    Text("Active Account")
                } footer: {
                    if let resetNote {
                        Text(resetNote)
                    }
                }
            }
        }
        .navigationTitle("Accounts")
        .navigationBarTitleDisplayMode(.inline)
        .task { await localDev.checkTunnel() }
        .overlay(alignment: .bottom) {
            if let toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.default, value: toast)
        .task(id: toast) {
            guard toast != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { toast = nil }
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(item: item)
        }
        .alert("Export Failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
        .sheet(isPresented: $adding) {
            NavigationStack {
                KeySetup(keys: $newKeys, check: check, localDev: localDev)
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

    private func export(_ kind: CertificateExporter.Kind, from account: AccountStore.Account) {
        do {
            shareItem = try CertificateExporter.prepare(kind, for: account)
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func copyPassword(_ password: String) {
        UIPasteboard.general.string = password
        toast = "Copied .p12 password"
    }
}
