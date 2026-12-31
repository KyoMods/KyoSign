import SwiftUI

/// A short setup checklist, then links and housekeeping.
struct SettingsView: View {
    @Binding var keys: SigningKeys?
    let installer: Installer
    let check: DeviceCheck
    let accountStore: AccountStore
    let localDev: LocalDevVPN
    let iconManager: AppIconManager
    let signedApps: SignedAppsStore
    let queue: InstallQueue
    let onShowInstall: () -> Void
    @Environment(\.openURL) private var openURL
    @AppStorage(InstallQueue.keepExtensions) private var keepExtensions = false
    @State private var updater = Updater()
    @State private var shareItem: CertificateExporter.ShareItem?
    @State private var exportError: String?
    @State private var toast: String?

    static let appVersion = "v1"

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
                Section {
                    NavigationLink {
                        AboutView(iconManager: iconManager)
                    } label: {
                        Label {
                            Text("About KyoSign")
                        } icon: {
                            KyoSignIconThumbnail(
                                icon: iconManager.selected,
                                image: iconManager.image(for: iconManager.selected),
                                size: 24
                            )
                        }
                    }
                    Button {
                        openURL(AboutView.issuesURL)
                    } label: {
                        Label("Report an Issue", systemImage: "safari")
                    }
                    Button {
                        openURL(AboutView.githubURL)
                    } label: {
                        Label("GitHub Repository", systemImage: "safari")
                    }
                } footer: {
                    Text("If any issues occur within KyoSign, report them on GitHub with details.")
                }

                Section {
                    NavigationLink {
                        AppearanceView()
                    } label: {
                        Label("Appearance", systemImage: "paintbrush")
                    }
                    NavigationLink {
                        AppIconPickerView(manager: iconManager)
                    } label: {
                        LabeledContent {
                            Text(iconManager.selected.title)
                        } label: {
                            Label("App Icon", systemImage: "app.badge")
                        }
                    }
                }

                Section {
                    NavigationLink {
                        CertificatePage(installer: installer, check: check)
                    } label: {
                        step("Install Certificate", done: check.trusted == true,
                             status: check.trusted == nil ? "Checking…" : check.trusted! ? "Trusted" : "Not Trusted")
                    }
                    NavigationLink {
                        AccountsView(
                            store: accountStore,
                            keys: $keys,
                            check: check,
                            localDev: localDev,
                            signedApps: signedApps,
                            queue: queue,
                            onShowInstall: onShowInstall
                        )
                        .onAppear { accountStore.reload() }
                    } label: {
                        step("Signing & Accounts", done: keys != nil, status: signingStatus)
                    }
                    .contextMenu {
                        if let active = accountStore.active, CertificateExporter.canExportAny(active.keys) {
                            AccountExportMenuItems(
                                account: active,
                                onExport: { export($0, from: active) },
                                onCopyPassword: { copyPassword($0) }
                            )
                        }
                    }
                    NavigationLink {
                        LocalDevView(vpn: localDev)
                    } label: {
                        step("LocalDevVPN", done: localDev.isPaired, status: localDevStatus)
                    }
                }

                Section {
                    NavigationLink {
                        SigningDefaultsPage(keepExtensions: $keepExtensions, signedApps: signedApps)
                    } label: {
                        Label("Signing", systemImage: "signature")
                    }
                    NavigationLink {
                        PaidDeveloperView(
                            accountStore: accountStore,
                            signedApps: signedApps,
                            queue: queue,
                            onShowInstall: onShowInstall
                        )
                    } label: {
                        Label("Developer Portal", systemImage: "checkmark.seal")
                    }
                }

                Section {
                    NavigationLink {
                        UpdatesPage(updater: updater, keys: keys, installer: installer)
                    } label: {
                        LabeledContent {
                            Text(updateStatus)
                        } label: {
                            Label("Updates", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                } footer: {
                    Text("KyoSign \(Self.appVersion)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 8)
                }
            }
            .navigationTitle("Settings")
            .checksTrust(check)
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
        }
    }

    private var updateStatus: String {
        if case .available(let release) = updater.state { return release.tag }
        return Updater.currentVersion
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

private struct SigningDefaultsPage: View {
    @Binding var keepExtensions: Bool
    let signedApps: SignedAppsStore

    @AppStorage(SignedAppsStore.autoCleanupKey) private var autoCleanupRaw = SignedAppsStore.AutoCleanupPolicy.never.rawValue
    @State private var storedBytes: Int64 = 0
    @State private var confirmClear = false
    @State private var cleanupNote: String?

    private var policyBinding: Binding<SignedAppsStore.AutoCleanupPolicy> {
        Binding(
            get: { SignedAppsStore.AutoCleanupPolicy(rawValue: autoCleanupRaw) ?? .never },
            set: { autoCleanupRaw = $0.rawValue }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle("Always Keep Extensions", isOn: $keepExtensions)
            } footer: {
                Text("Keeps app extensions without asking during batch installs. Each kept extension uses its own App ID.")
            }

            Section {
                Picker("Auto-Clean Apps", selection: policyBinding) {
                    ForEach(SignedAppsStore.AutoCleanupPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
            } footer: {
                Text("After Install deletes the unsigned IPA from Imported once installed. Day limits remove saved Imported and Signed IPA copies older than the chosen age. Apps already installed on your iPhone are unaffected.")
            }

            Section {
                LabeledContent("Saved IPAs", value: storedBytes.formatted(.byteCount(style: .file)))
                Button("Clean Up Now") {
                    let policy = SignedAppsStore.currentAutoCleanup
                    if policy.rawValue > 0 {
                        let count = signedApps.applyAutoCleanup(policy: policy)
                        cleanupNote = count == 0 ? "Nothing older than \(policy.title.lowercased())." : "Removed \(count) saved \(count == 1 ? "app" : "apps")."
                    } else {
                        confirmClear = true
                    }
                    Task { storedBytes = await signedApps.calculateStoredBytes() }
                }
                .disabled(storedBytes == 0)
            } footer: {
                if let cleanupNote {
                    Text(cleanupNote)
                }
            }
        }
        .navigationTitle("Signing")
        .navigationBarTitleDisplayMode(.inline)
        .task { storedBytes = await signedApps.calculateStoredBytes() }
        .alert("Clear Saved IPAs?", isPresented: $confirmClear) {
            Button("Clear All", role: .destructive) {
                signedApps.clearAllStoredIPAs()
                cleanupNote = "Cleared saved IPAs."
                Task { storedBytes = await signedApps.calculateStoredBytes() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes saved Imported and Signed IPA copies from KyoSign. Apps installed on your iPhone stay installed, but won't be refreshable until re-installed.")
        }
    }
}

private struct UpdatesPage: View {
    let updater: Updater
    let keys: SigningKeys?
    let installer: Installer

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: Updater.currentVersion)
            }
            Section {
                switch updater.state {
                case .idle, .upToDate, .failed:
                    Button("Check for Updates") {
                        Task { await updater.check() }
                    }
                    if case .upToDate = updater.state {
                        Text("You're up to date.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if case .failed(let reason) = updater.state {
                        Text(reason)
                            .font(.subheadline)
                            .foregroundStyle(.red)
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
                            Text(release.notes)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(6)
                        }
                    }
                    if let keys {
                        Button("Download & Install Update") {
                            Task { await updater.installUpdate(release, keys: keys, installer: installer) }
                        }
                    } else {
                        Text("Set up signing first to self-update.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                case .downloading(let percent):
                    HStack {
                        Text("Downloading… \(percent)%")
                            .monospacedDigit()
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
        }
        .navigationTitle("Updates")
        .navigationBarTitleDisplayMode(.inline)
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
        Group {
            if let keys {
                Form {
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
                }
            } else {
                KeySetup(keys: $keys, check: check)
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

struct Acknowledgements: View {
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
