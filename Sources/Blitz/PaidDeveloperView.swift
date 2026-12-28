import SwiftUI

/// Dedicated Settings screen for paid Apple Developer Program features and portal links.
struct PaidDeveloperView: View {
    let accountStore: AccountStore
    let signedApps: SignedAppsStore
    let queue: InstallQueue
    let onShowInstall: () -> Void

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    IncreasedMemoryView(
                        accountStore: accountStore,
                        signedApps: signedApps,
                        queue: queue,
                        onShowInstall: onShowInstall
                    )
                } label: {
                    Label("Increased Memory Limit", systemImage: "memorychip")
                }
            }

            Section {
                LinkRow(title: "API Keys", symbol: "key", url: Links.apiKeys)
                LinkRow(title: "Devices", symbol: "iphone", url: Links.devices)
                LinkRow(title: "Certificates", symbol: "checkmark.seal", url: Links.certificates)
            } footer: {
                Text("Requires a paid Apple Developer Program membership.")
            }
        }
        .navigationTitle("Developer Portal")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct IncreasedMemoryView: View {
    let accountStore: AccountStore
    let signedApps: SignedAppsStore
    let queue: InstallQueue
    let onShowInstall: () -> Void

    @State private var memoryTarget: MemoryTarget?

    private struct MemoryTarget: Identifiable {
        let id = UUID()
        let app: SignedAppsStore.InstalledApp
        let account: AccountStore.Account
    }

    private var apiAccounts: [AccountStore.Account] {
        accountStore.accounts.filter { $0.kind == .appStoreConnectAPI }
    }

    private var eligibleApps: [(app: SignedAppsStore.InstalledApp, account: AccountStore.Account)] {
        signedApps.apps.compactMap { app in
            guard let account = apiAccounts.first(where: { $0.id == app.accountID })
                ?? apiAccounts.first(where: { !$0.keys.team.isEmpty && $0.keys.team == app.teamID })
            else { return nil }
            return (app, account)
        }
    }

    var body: some View {
        Form {
            Section {
                if eligibleApps.isEmpty {
                    ContentUnavailableView {
                        Label("No Eligible Apps", systemImage: "memorychip")
                    } description: {
                        Text(apiAccounts.isEmpty
                             ? "Add an App Store Connect API Key account first"
                             : "Install an app with your API Key account to raise its memory limit")
                    }
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(eligibleApps, id: \.app.id) { item in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.app.name)
                                    .font(.body)
                                    .lineLimit(1)
                                Text(item.account.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if item.app.moreMemory == true {
                                Text("On")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                Button("Enable") {
                                    memoryTarget = MemoryTarget(app: item.app, account: item.account)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            } footer: {
                Text("For emulators and memory-heavy apps. Apple only allows enabling this on the developer portal.")
            }
        }
        .navigationTitle("Increased Memory Limit")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $memoryTarget) { target in
            MemorySheet(app: target.app, account: target.account) {
                memoryTarget = nil
                ProfileCache.remove(target.app.bundleID)
                queue.refresh([target.app], using: target.account)
                onShowInstall()
            }
        }
    }
}
