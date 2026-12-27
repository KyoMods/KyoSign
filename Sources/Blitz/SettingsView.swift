import SwiftUI

/// A short setup checklist, then links and housekeeping.
struct SettingsView: View {
    @Binding var keys: SigningKeys?
    let installer: Installer
    let check: DeviceCheck
    let accountStore: AccountStore
    let localDev: LocalDevVPN
    let anisette: AnisetteStore
    let iconManager: AppIconManager
    @AppStorage(InstallQueue.keepExtensions) private var keepExtensions = false
    @State private var updater = Updater()

    private var signingStatus: String {
        guard let keys else { return "Not Set Up" }
        let count = accountStore.accounts.count
        return count > 1 ? "\(keys.displayName) (\(count))" : keys.displayName
    }

    private var localDevStatus: String {
        if localDev.status == .verified { return "Verified" }
        if localDev.status == .connected && localDev.isPaired { return "Ready" }
        if localDev.isPaired { return "Paired" }
        return "Not Set Up"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Setup") {
                    NavigationLink {
                        CertificatePage(installer: installer, check: check)
                    } label: {
                        step("Install Certificate", done: check.trusted == true,
                             status: check.trusted == nil ? "Checking…" : check.trusted! ? "Trusted" : "Not Trusted")
                    }
                    NavigationLink {
                        AccountsView(store: accountStore, keys: $keys, check: check, anisette: anisette)
                            .onAppear { accountStore.reload() }
                    } label: {
                        step("Signing & Accounts", done: keys != nil, status: signingStatus)
                    }
                    NavigationLink {
                        LocalDevView(vpn: localDev)
                    } label: {
                        step("LocalDevVPN", done: localDev.isPaired, status: localDevStatus)
                    }
                    NavigationLink {
                        AnisetteView(store: anisette)
                    } label: {
                        LabeledContent {
                            Text(URL(string: anisette.serverURL)?.host ?? "Custom")
                        } label: {
                            Label("Anisette Server", systemImage: "server.rack")
                        }
                    }
                }

                Section("Appearance") {
                    NavigationLink {
                        AppIconPickerView(manager: iconManager)
                    } label: {
                        HStack(spacing: 12) {
                            KyoSignIconThumbnail(
                                icon: iconManager.selected,
                                image: iconManager.image(for: iconManager.selected),
                                size: 30
                            )
                            Text("App Icon")
                            Spacer()
                            Text(iconManager.selected.title)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Toggle(isOn: $keepExtensions) {
                        Label("Always Keep Extensions", systemImage: "puzzlepiece.extension")
                    }
                } footer: {
                    Text("Keeps every app's extensions without asking. Each one gets its own App ID on your developer account.")
                }

                Section("Apple Developer") {
                    LinkRow(title: "API Keys", symbol: "key", url: Links.apiKeys)
                    LinkRow(title: "Devices", symbol: "iphone", url: Links.devices)
                    LinkRow(title: "Certificates", symbol: "checkmark.seal", url: Links.certificates)
                }

                Section("Updates") {
                    LabeledContent("Version", value: Updater.currentVersion)
                    switch updater.state {
                    case .idle, .upToDate, .failed:
                        Button("Check for Updates", systemImage: "arrow.triangle.2.circlepath") {
                            Task { await updater.check() }
                        }
                        if case .upToDate = updater.state {
                            Label("You're up to date.", systemImage: "checkmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(.green)
                        } else if case .failed(let reason) = updater.state {
                            Text(reason).font(.footnote).foregroundStyle(.red)
                        }
                    case .checking:
                        HStack {
                            Text("Checking…")
                            Spacer()
                            ProgressView()
                        }
                    case .available(let release):
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Update available: \(release.tag)").font(.headline)
                            if !release.notes.isEmpty {
                                Text(release.notes).font(.footnote).foregroundStyle(.secondary).lineLimit(4)
                            }
                            if let keys {
                                Button("Download & Install Update") {
                                    Task { await updater.installUpdate(release, keys: keys, installer: installer) }
                                }
                                .buttonStyle(.borderedProminent)
                            } else {
                                Text("Set up signing first to self-update.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    case .downloading(let percent):
                        HStack {
                            Text("Downloading… \(percent)%")
                            Spacer()
                            ProgressView()
                        }
                    case .signing(let step):
                        HStack {
                            Text("Signing (\(step.title))…")
                            Spacer()
                            ProgressView()
                        }
                    case .installing:
                        HStack {
                            Text("Installing… Tap Install when iOS asks.")
                            Spacer()
                            ProgressView()
                        }
                    }
                }

                Section {
                    NavigationLink { Acknowledgements() } label: {
                        Label("Acknowledgements", systemImage: "doc.text")
                    }
                }
            }
            .navigationTitle("Settings")
            .checksTrust(check)
        }
    }

    private func step(_ title: String, done: Bool, status: String) -> some View {
        LabeledContent {
            Text(status)
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(done ? Color.green : Color.secondary)
            }
        }
    }
}

private struct CertificatePage: View {
    let installer: Installer
    let check: DeviceCheck
    @State private var certificate: LocalCertificate?
    @State private var showSteps = false

    private var trusted: Bool { check.trusted == true }

    var body: some View {
        Form {
            Section { status }

            if trusted && !showSteps {
                Section {
                    if let certificate {
                        LabeledContent("Name", value: certificate.name)
                        LabeledContent("Renews", value: certificate.expires.formatted(date: .abbreviated, time: .omitted))
                    }
                    Button("Install Again") { withAnimation { showSteps = true } }
                } footer: {
                    Text("Made on this iPhone. Nothing else can be signed with it.")
                }
            } else {
                Section {
                    StepRow(1, "Download the certificate", "Tap Allow when asked.") {
                        Button("Download") { installer.downloadCertificate() }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                    }
                    StepRow(2, "Install it", "Settings → Profile Downloaded → Install.")
                    StepRow(3, "Trust it", "Settings → General → About → Certificate Trust Settings → turn on \(certificate?.name ?? "KyoSign Install CA").")
                } header: {
                    Text("Steps")
                } footer: {
                    Text("This iPhone made the certificate itself. KyoSign checks it each time you come back.")
                }
            }
        }
        .navigationTitle("Certificate")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.default, value: check.trusted)
        .task { certificate = try? LocalCertificate.current(host: Installer.host) }
        .checksTrust(check)
        .onChange(of: check.trusted) { if trusted { showSteps = false } }
    }

    /// A large badge with the current state; tap to check again.
    private var status: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(tint.opacity(0.15)).frame(width: 52, height: 52)
                if check.trusted == nil {
                    ProgressView()
                } else {
                    Image(systemName: trusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(tint)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(check.trusted == nil ? "Checking…" : trusted ? "Trusted" : "Not Trusted")
                    .font(.headline)
                Text(trusted ? "Apps install straight from KyoSign."
                     : check.trusted == nil ? "Testing the certificate on this iPhone."
                     : "Apps can't install until the steps below are done.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { Task { await check.checkTrust() } } label: {
                Image(systemName: "arrow.clockwise")
                    .symbolEffect(.rotate, isActive: check.checking)
            }
            .buttonStyle(.borderless)
            .disabled(check.checking)
            .accessibilityLabel("Check Again")
        }
        .padding(.vertical, 6)
    }

    private var tint: Color {
        check.trusted == nil ? .secondary : trusted ? .green : .orange
    }
}

private struct SigningPage: View {
    @Binding var keys: SigningKeys?
    let check: DeviceCheck

    @State private var confirmRemove = false
    @State private var cleared = false

    var body: some View {
        Form {
            if let keys {
                Section {
                    if let name = keys.name, !name.isEmpty {
                        LabeledContent("Name", value: name)
                    }
                    LabeledContent("Mode", value: keys.isImported ? "Imported .p12" : "App Store Connect API")
                    if !keys.team.isEmpty {
                        LabeledContent("Team", value: keys.team)
                    }
                    if !keys.udid.isEmpty {
                        LabeledContent("UDID") {
                            Text(keys.udid).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                Section("Troubleshooting") {
                    Button(cleared ? "Profiles Cleared" : "Clear Cached Profiles") {
                        ProfileCache.clear()
                        cleared = true
                    }
                    .disabled(cleared)
                    Button("Remove Keys", role: .destructive) { confirmRemove = true }
                        .confirmationDialog("Remove signing keys from this iPhone?", isPresented: $confirmRemove,
                                            titleVisibility: .visible) {
                            Button("Remove Keys", role: .destructive) {
                                SigningKeys.stored.delete()
                                ProfileCache.clear()
                                self.keys = nil
                            }
                        } message: {
                            Text("Removes your API key. The certificate and its private key stay on this iPhone, so setting up again reuses them.")
                        }
                }
            } else {
                KeySetup(keys: $keys, check: check, anisette: AnisetteStore())
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Signing")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
    }
}

private struct Acknowledgements: View {
    private let text = Bundle.main.url(forResource: "Licenses.txt", withExtension: nil)
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        ScrollView {
            // One lazy row per paragraph: the Apache licence is long.
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(text.components(separatedBy: "\n\n").enumerated()), id: \.offset) {
                    Text($0.element).font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}
