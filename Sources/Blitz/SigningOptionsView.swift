import SwiftUI
import UniformTypeIdentifiers

/// Pre-signing screen patterned after Feather: compact navigation rows, clean toolbar Sign action,
/// zero bloated full-width buttons, and zero keyboard overlap.
struct SigningOptionsView: View {
    let ipaURL: URL
    let accountStore: AccountStore
    let localDev: LocalDevVPN
    let initialOptions: SigningOptions
    let initialAccountID: UUID?
    let onSign: (AccountStore.Account, SigningOptions) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var options: SigningOptions
    @State private var selectedAccountID: UUID?
    @State private var userPickedAccount = false
    @State private var didLoadInitial = false
    @State private var preview: IPAPreview?
    @State private var stagedDylibDirs: [URL] = []
    @State private var didCommit = false

    init(
        ipaURL: URL,
        accountStore: AccountStore,
        localDev: LocalDevVPN,
        initialOptions: SigningOptions = SigningOptions(),
        initialAccountID: UUID? = nil,
        onSign: @escaping (AccountStore.Account, SigningOptions) -> Void
    ) {
        self.ipaURL = ipaURL
        self.accountStore = accountStore
        self.localDev = localDev
        self.initialOptions = initialOptions
        self.initialAccountID = initialAccountID
        self.onSign = onSign
        _options = State(initialValue: initialOptions)
        _selectedAccountID = State(initialValue: Self.initialSelection(
            preferredID: initialAccountID,
            accountStore: accountStore,
            localDev: localDev
        ))
    }

    private static func initialSelection(
        preferredID: UUID?,
        accountStore: AccountStore,
        localDev: LocalDevVPN
    ) -> UUID? {
        let canUse: (AccountStore.Account) -> Bool = { $0.kind != .appleID || localDev.isOnline }
        if let preferredID,
           let match = accountStore.accounts.first(where: { $0.id == preferredID }),
           canUse(match) {
            return match.id
        }
        if let active = accountStore.active, canUse(active) {
            return active.id
        }
        return accountStore.accounts.first(where: canUse)?.id
    }

    private var selectedAccount: AccountStore.Account? {
        if let selectedAccountID,
           let match = accountStore.accounts.first(where: { $0.id == selectedAccountID }),
           isSelectable(match) {
            return match
        }
        return accountStore.accounts.first(where: { isSelectable($0) })
    }

    private var waitingOnAppleIDCheck: Bool {
        selectedAccount == nil
            && localDev.isChecking
            && accountStore.accounts.contains(where: { $0.kind == .appleID })
    }

    private func isSelectable(_ account: AccountStore.Account) -> Bool {
        account.kind != .appleID || localDev.isOnline
    }

    private var effectiveName: String {
        let custom = options.normalizedDisplayName
        return custom.isEmpty ? (preview?.title ?? ipaURL.deletingPathExtension().lastPathComponent) : custom
    }

    private var effectiveBundleID: String {
        let custom = options.normalizedBundleID
        return custom.isEmpty ? (preview?.bundleID ?? ipaURL.lastPathComponent) : custom
    }

    private var effectiveVersion: String {
        let custom = options.normalizedVersion
        return custom.isEmpty ? (preview?.version ?? "—") : custom
    }

    private var propertiesSummary: String {
        let count = [
            options.fileSharing,
            options.documentBrowser,
            options.proMotion,
            options.gameMode,
            options.ipadFullscreen,
            options.orientationLock != .system,
            !options.normalizedMinOS.isEmpty,
        ].filter { $0 }.count
        return count == 0 ? "Default" : "\(count) active"
    }

    private var removalSummary: String {
        let parts = [
            options.keepExtensions ? nil : "No Extensions",
            options.removeWatchApp ? "Watch" : nil,
            options.removeSupportedDevices ? "Devices" : nil,
        ].compactMap { $0 }
        return parts.isEmpty ? "Default" : "\(parts.count) active"
    }

    private var tweaksSummary: String {
        let count = options.dylibPaths.count
        return count == 0 ? "None" : "\(count) dylib"
    }

    var body: some View {
        NavigationStack {
            Form {
                customizationSection

                Section("Signing") {
                    NavigationLink {
                        CertificatePickerPage(
                            accountStore: accountStore,
                            localDev: localDev,
                            selectedAccountID: $selectedAccountID,
                            userPickedAccount: $userPickedAccount
                        )
                    } label: {
                        HStack(spacing: 12) {
                            if waitingOnAppleIDCheck {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Checking LocalDevVPN…")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text("Apple ID")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Image(systemName: selectedAccount == nil ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                                    .font(.title3)
                                    .foregroundStyle(selectedAccount == nil ? .orange : .green)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(selectedAccount?.label ?? "No Certificate Selected")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(selectedAccount == nil ? .orange : .primary)
                                        .lineLimit(1)
                                    Text(selectedAccount?.kind.rawValue ?? "Tap to choose an account")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section("Advanced") {
                    NavigationLink {
                        PropertiesOptionsPage(options: $options, preview: preview)
                    } label: {
                        LabeledContent {
                            Text(propertiesSummary)
                        } label: {
                            Label("Properties", systemImage: "slider.horizontal.3")
                        }
                    }

                    NavigationLink {
                        RemovalOptionsPage(options: $options)
                    } label: {
                        LabeledContent {
                            Text(removalSummary)
                        } label: {
                            Label("Removal", systemImage: "trash")
                        }
                    }

                    NavigationLink {
                        TweaksOptionsPage(options: $options, stagedDylibDirs: $stagedDylibDirs)
                    } label: {
                        LabeledContent {
                            Text(tweaksSummary)
                        } label: {
                            Label("Tweaks", systemImage: "puzzlepiece.extension")
                        }
                    }
                }

                if options != SigningOptions() {
                    Section {
                        Button("Reset Options", role: .destructive) {
                            options = SigningOptions()
                        }
                    }
                }
            }
            .navigationTitle("Signing Options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sign") {
                        guard let account = selectedAccount else { return }
                        didCommit = true
                        onSign(account, options)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(selectedAccount == nil)
                }
            }
            .task {
                if preview == nil {
                    let url = ipaURL
                    preview = await Task.detached(priority: .userInitiated) {
                        IPAPreview.read(from: url)
                    }.value
                }
                await localDev.checkTunnel()
                ensureValidSelection(preferInitial: !didLoadInitial && !userPickedAccount)
                didLoadInitial = true
            }
            .onChange(of: localDev.status) {
                ensureValidSelection(preferInitial: !userPickedAccount && localDev.isOnline)
            }
            .onDisappear {
                if !didCommit {
                    for dir in stagedDylibDirs {
                        try? FileManager.default.removeItem(at: dir)
                    }
                }
            }
        }
    }

    private var customizationSection: some View {
        Section("Customization") {
            HStack(spacing: 14) {
                let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
                Group {
                    if let icon = preview?.icon {
                        Image(uiImage: icon).resizable().scaledToFill()
                    } else {
                        Image(systemName: "app")
                            .resizable()
                            .scaledToFit()
                            .padding(12)
                            .foregroundStyle(.secondary)
                            .background(Color(.tertiarySystemFill))
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(shape)
                .overlay { shape.strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.5) }

                VStack(alignment: .leading, spacing: 2) {
                    Text(effectiveName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(effectiveBundleID)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let version = preview?.version {
                        Text("v\(version)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                }
            }
            .padding(.vertical, 2)

            NavigationLink {
                IdentityOptionsPage(options: $options, preview: preview)
            } label: {
                LabeledContent("Name", value: effectiveName)
            }

            NavigationLink {
                IdentityOptionsPage(options: $options, preview: preview)
            } label: {
                LabeledContent("Identifier") {
                    Text(effectiveBundleID)
                        .font(.subheadline.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            NavigationLink {
                IdentityOptionsPage(options: $options, preview: preview)
            } label: {
                LabeledContent("Version", value: effectiveVersion)
                    .monospacedDigit()
            }
        }
    }

    private func ensureValidSelection(preferInitial: Bool) {
        if preferInitial,
           let preferredID = initialAccountID ?? accountStore.active?.id,
           let preferred = accountStore.accounts.first(where: { $0.id == preferredID }),
           isSelectable(preferred) {
            selectedAccountID = preferred.id
            return
        }
        if let current = selectedAccountID,
           let match = accountStore.accounts.first(where: { $0.id == current }),
           isSelectable(match) {
            return
        }
        selectedAccountID = accountStore.accounts.first(where: { isSelectable($0) })?.id
    }
}

private struct CertificatePickerPage: View {
    let accountStore: AccountStore
    let localDev: LocalDevVPN
    @Binding var selectedAccountID: UUID?
    @Binding var userPickedAccount: Bool
    @Environment(\.dismiss) private var dismiss

    private var hasLockedAppleID: Bool {
        !localDev.isOnline && accountStore.accounts.contains(where: { $0.kind == .appleID })
    }

    private func isSelectable(_ account: AccountStore.Account) -> Bool {
        account.kind != .appleID || localDev.isOnline
    }

    var body: some View {
        Form {
            Section {
                ForEach(accountStore.accounts) { account in
                    let selectable = isSelectable(account)
                    let chosen = selectedAccountID == account.id && selectable
                    Button {
                        selectedAccountID = account.id
                        userPickedAccount = true
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.label)
                                    .foregroundStyle(selectable ? .primary : .secondary)
                                    .lineLimit(1)
                                Text(selectable
                                     ? account.kind.rawValue
                                     : (localDev.isChecking ? "Checking LocalDevVPN…" : "Turn on LocalDevVPN"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if chosen {
                                Image(systemName: "checkmark")
                                    .font(.subheadline)
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .disabled(!selectable)
                }
            } footer: {
                if hasLockedAppleID {
                    Text("Apple ID accounts require an active LocalDevVPN tunnel.")
                }
            }

            if hasLockedAppleID {
                Section {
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
        .navigationTitle("Certificate")
        .navigationBarTitleDisplayMode(.inline)
        .task { await localDev.checkTunnel() }
    }
}

private struct IdentityOptionsPage: View {
    @Binding var options: SigningOptions
    let preview: IPAPreview?

    var body: some View {
        Form {
            Section {
                LabeledContent("Name") {
                    TextField(preview?.title ?? "Original", text: $options.displayName)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Bundle ID") {
                    TextField(preview?.bundleID ?? "Default", text: $options.bundleID)
                        .font(.body.monospaced())
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                LabeledContent("Version") {
                    TextField(preview?.version ?? "Original", text: $options.version)
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } footer: {
                Text("Leave fields empty to keep the app's original values.")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Identity")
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

private struct PropertiesOptionsPage: View {
    @Binding var options: SigningOptions
    let preview: IPAPreview?

    var body: some View {
        Form {
            Section {
                Toggle("File Sharing", isOn: $options.fileSharing)
                Toggle("Document Browser", isOn: $options.documentBrowser)
            }
            Section {
                Toggle("ProMotion (120Hz)", isOn: $options.proMotion)
                Toggle("Game Mode", isOn: $options.gameMode)
                Toggle("iPad Full Screen", isOn: $options.ipadFullscreen)
                Picker("Orientation", selection: $options.orientationLock) {
                    ForEach(SigningOptions.OrientationLock.allCases) { lock in
                        Text(lock.rawValue).tag(lock)
                    }
                }
            }
            Section {
                LabeledContent("Minimum iOS") {
                    TextField(preview?.minOSVersion.isEmpty == false ? preview!.minOSVersion : "Original", text: $options.minOSVersion)
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Properties")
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

private struct RemovalOptionsPage: View {
    @Binding var options: SigningOptions

    var body: some View {
        Form {
            Section {
                Toggle("Keep Extensions", isOn: $options.keepExtensions)
                Toggle("Remove Watch App", isOn: $options.removeWatchApp)
                Toggle("Remove Supported Devices", isOn: $options.removeSupportedDevices)
            }
        }
        .navigationTitle("Removal")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TweaksOptionsPage: View {
    @Binding var options: SigningOptions
    @Binding var stagedDylibDirs: [URL]

    @State private var pickingDylib = false
    @State private var dylibError: String?

    var body: some View {
        Form {
            if !options.dylibPaths.isEmpty {
                Section {
                    ForEach(options.dylibPaths, id: \.self) { path in
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .font(.subheadline.monospaced())
                            .lineLimit(1)
                    }
                    .onDelete { offsets in
                        options.dylibPaths.remove(atOffsets: offsets)
                    }
                }
            }
            Section {
                Button("Add Dylib") { pickingDylib = true }
            }
            Section {
                Toggle("Weak Inject", isOn: $options.weakInject)
                Toggle("Inject into Extensions", isOn: $options.injectExtensions)
                    .disabled(!options.keepExtensions)
            }
        }
        .navigationTitle("Tweaks")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $pickingDylib) {
            DocumentPicker(types: [.item], onPick: { result in
                pickingDylib = false
                addDylib(result)
            }, onCancel: {
                pickingDylib = false
            })
            .ignoresSafeArea()
        }
        .alert("Could Not Add Dylib", isPresented: Binding(get: { dylibError != nil }, set: { if !$0 { dylibError = nil } })) {
            Button("OK", role: .cancel) { dylibError = nil }
        } message: {
            Text(dylibError ?? "")
        }
    }

    private func addDylib(_ result: Result<URL, Error>) {
        let url: URL
        switch result {
        case .success(let value): url = value
        case .failure(let error):
            dylibError = error.localizedDescription
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "signing-dylibs/\(UUID().uuidString)", directoryHint: .isDirectory)
        let target = dir.appending(path: name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: target)
            stagedDylibDirs.append(dir)
            if !options.dylibPaths.contains(target.path) {
                options.dylibPaths.append(target.path)
            }
        } catch {
            dylibError = error.localizedDescription
        }
    }
}
