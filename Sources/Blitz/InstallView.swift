import SwiftUI
import UniformTypeIdentifiers

/// App Store / Feather-style Library screen with Signed / Free Dev / Imported sections
/// and a native iOS 26 Liquid Glass install sheet (no Close/Done/Install Again).
struct InstallView: View {
    private static let compactHeight: CGFloat = 200

    let queue: InstallQueue
    @ObservedObject var installer: Installer
    let signedApps: SignedAppsStore
    let accountStore: AccountStore
    let localDev: LocalDevVPN
    var onOpenSettings: () -> Void = {}

    @Environment(\.sharedFiles) private var sharedFiles
    @State private var search = ""
    @State private var activeSheet: ActiveSheet?
    @State private var lastSheetKind: SheetKind?
    @State private var pendingSigningRequest: SigningRequest?
    @State private var isDismissingPicker = false
    @State private var importError: String?
    @State private var selectedDetent: PresentationDetent = .height(compactHeight)
    @State private var expandedContentHeight: CGFloat = 520
    @State private var showSigned = true
    @State private var showAppleID = true
    @State private var showImported = true

    private enum SheetKind {
        case picker, signingOptions, install
    }

    private enum ActiveSheet: Identifiable {
        case picker
        case signingOptions(SigningRequest)
        case install

        var id: String {
            switch self {
            case .picker: "picker"
            case .signingOptions(let req): "options-\(req.id.uuidString)"
            case .install: "install"
            }
        }

        var kind: SheetKind {
            switch self {
            case .picker: .picker
            case .signingOptions: .signingOptions
            case .install: .install
            }
        }
    }

    private struct SigningRequest: Identifiable {
        let id = UUID()
        let ipaURL: URL
        let initialOptions: SigningOptions
        let initialAccountID: UUID?
        let existingAppID: UUID?
        let importedAppID: UUID?
        let isRefresh: Bool
        let displayName: String?
    }

    private var canSign: Bool { queue.keys != nil || !accountStore.accounts.isEmpty }
    private var isBusy: Bool { queue.step != nil || installer.state.busy }
    private var hasSession: Bool {
        queue.step != nil || queue.signed != nil || !queue.finished.isEmpty
    }

    private var filteredAllSigned: [SignedAppsStore.InstalledApp] {
        guard !search.isEmpty else { return signedApps.apps }
        return signedApps.apps.filter {
            $0.name.localizedCaseInsensitiveContains(search)
                || $0.bundleID.localizedCaseInsensitiveContains(search)
                || $0.version.localizedCaseInsensitiveContains(search)
        }
    }

    private var filteredCertSigned: [SignedAppsStore.InstalledApp] {
        filteredAllSigned.filter { !signedApps.isAppleID($0, accountStore: accountStore) }
    }

    private var filteredAppleID: [SignedAppsStore.InstalledApp] {
        filteredAllSigned.filter { signedApps.isAppleID($0, accountStore: accountStore) }
    }

    private var filteredImported: [SignedAppsStore.ImportedApp] {
        guard !search.isEmpty else { return signedApps.imported }
        return signedApps.imported.filter {
            $0.name.localizedCaseInsensitiveContains(search)
                || $0.bundleID.localizedCaseInsensitiveContains(search)
                || $0.version.localizedCaseInsensitiveContains(search)
        }
    }

    private var libraryIsEmpty: Bool {
        signedApps.apps.isEmpty && signedApps.imported.isEmpty
    }

    private var activeProgress: Double {
        if let step = queue.step {
            switch step {
            case .unpack: return 0.25
            case .profile: return 0.55
            case .sign: return 0.80
            }
        }
        if queue.signed != nil {
            switch installer.state {
            case .idle: return 0.86
            case .waiting: return 0.90
            case .sending: return 0.95
            case .delivered: return 1.0
            case .failed: return 0.0
            }
        }
        return 0.0
    }

    var body: some View {
        NavigationStack {
            libraryList
                .scrollDisabled(libraryIsEmpty)
                .scrollDismissesKeyboard(.immediately)
                .overlay { emptyOverlay }
                .navigationTitle("Library")
                // Hidden until pulled down, matching Discover so the large title stays expanded.
                .searchable(
                    text: $search,
                    placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: "Search"
                )
                .toolbar { toolbarContent }
        }
        .sensoryFeedback(.success, trigger: installer.state) { _, new in new == .delivered }
        .onChange(of: activeSheet?.id) { _, _ in
            if let sheet = activeSheet {
                lastSheetKind = sheet.kind
            }
        }
        .onChange(of: sharedFiles) { _, _ in
            if case .picker = activeSheet {
                activeSheet = nil
            }
        }
        .onChange(of: queue.current?.id) { _, _ in presentInstallSheetIfReady() }
        .onChange(of: hasSession) { _, active in
            if !active, case .install = activeSheet {
                activeSheet = nil
            }
        }
        .sheet(item: $activeSheet, onDismiss: handleSheetDismiss) { sheet in
            switch sheet {
            case .picker:
                DocumentPicker(
                    types: UTType.kyosignIPATypes,
                    allowsMultipleSelection: true,
                    onPickURLs: { files in
                        isDismissingPicker = true
                        activeSheet = nil
                        Task { await handlePickedFiles(files) }
                    },
                    onCancel: {
                        activeSheet = nil
                    }
                )
                .ignoresSafeArea()
            case .signingOptions(let req):
                signingOptionsSheet(req)
            case .install:
                installSheetContent
            }
        }
        .alert("Import Failed", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
    }

    @ViewBuilder
    private var emptyOverlay: some View {
        if !canSign && libraryIsEmpty {
            ContentUnavailableView(
                "Set Up Signing",
                systemImage: "key",
                description: Text("Add an account or certificate in Settings.")
            )
        } else if libraryIsEmpty {
            emptyState
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if canSign && !signedApps.apps.isEmpty {
            ToolbarItem(placement: .topBarLeading) {
                Button("Refresh All") {
                    queue.refresh(signedApps.apps)
                }
                .disabled(isBusy)
            }
        }
        if canSign {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add IPA", systemImage: "plus") { activeSheet = .picker }
            }
        }
    }

    private var needsExpandedScroll: Bool {
        !queue.waiting.isEmpty || queue.finished.count > 2 || expandedContentHeight > 680
    }

    private var expandedDetent: PresentationDetent {
        if needsExpandedScroll {
            return .large
        }
        return .height(min(max(expandedContentHeight, 240), 660))
    }

    private var installDetents: Set<PresentationDetent> {
        let compact = PresentationDetent.height(Self.compactHeight)
        if needsExpandedScroll {
            return [compact, .medium, .large]
        }
        return [compact, expandedDetent]
    }

    private var installSheetContent: some View {
        FeatherInstallSheet(
            queue: queue,
            installer: installer,
            signedApps: signedApps,
            progress: activeProgress,
            needsScroll: needsExpandedScroll,
            compactHeight: Self.compactHeight,
            onOpenSettings: {
                activeSheet = nil
                onOpenSettings()
            },
            detent: $selectedDetent,
            expandedContentHeight: $expandedContentHeight
        )
        .presentationDetents(installDetents, selection: $selectedDetent)
        .presentationDragIndicator(.visible)
        .onChange(of: expandedContentHeight) { _, _ in
            if selectedDetent != .height(Self.compactHeight) && !installDetents.contains(selectedDetent) {
                selectedDetent = expandedDetent
            }
        }
    }

    private func handleSheetDismiss() {
        let dismissed = lastSheetKind
        lastSheetKind = nil
        isDismissingPicker = false

        if dismissed == .install {
            handleInstallSheetDismiss()
        }

        if let pending = pendingSigningRequest {
            pendingSigningRequest = nil
            activeSheet = .signingOptions(pending)
            return
        }

        presentInstallSheetIfReady()
    }

    private func handleInstallSheetDismiss() {
        if !isBusy {
            queue.clear()
            queue.dismissSummary()
        }
    }

    private func signingOptionsSheet(_ req: SigningRequest) -> some View {
        SigningOptionsView(
            ipaURL: req.ipaURL,
            accountStore: accountStore,
            localDev: localDev,
            initialOptions: req.initialOptions,
            initialAccountID: req.initialAccountID
        ) { account, options in
            queue.add(
                req.ipaURL,
                account: account,
                options: options,
                existingAppID: req.existingAppID,
                importedAppID: req.importedAppID,
                isRefresh: req.isRefresh,
                displayName: req.displayName
            )
        }
    }

    private func presentInstallSheetIfReady() {
        guard queue.current != nil, activeSheet == nil, !isDismissingPicker else { return }
        selectedDetent = .height(Self.compactHeight)
        activeSheet = .install
    }

    private func handlePickedFiles(_ files: [URL]) async {
        var importedItems: [SignedAppsStore.ImportedApp] = []
        for url in files {
            if let item = await signedApps.importIPA(from: url) {
                importedItems.append(item)
            }
        }
        if importedItems.isEmpty, !files.isEmpty {
            importError = "Could not import the selected IPA file."
            return
        }
        if importedItems.count == 1, let single = importedItems.first {
            let req = SigningRequest(
                ipaURL: signedApps.importedIPAURL(for: single),
                initialOptions: SigningOptions(),
                initialAccountID: accountStore.active?.id,
                existingAppID: nil,
                importedAppID: single.id,
                isRefresh: false,
                displayName: single.name
            )
            if activeSheet == nil && !isDismissingPicker {
                activeSheet = .signingOptions(req)
            } else {
                pendingSigningRequest = req
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Apps", systemImage: "square.stack")
        } description: {
            Text("Import an IPA to sign and install on this iPhone.")
        } actions: {
            Button("Import IPA") { activeSheet = .picker }
                .buttonStyle(.glassProminent)
        }
    }

    private var libraryList: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            List {
                if !libraryIsEmpty && filteredCertSigned.isEmpty && filteredAppleID.isEmpty && filteredImported.isEmpty && !search.isEmpty {
                    ContentUnavailableView.search(text: search)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

                if !filteredCertSigned.isEmpty {
                    LibrarySectionHeader(title: "Signed", count: filteredCertSigned.count) {
                        withAnimation(.easeOut(duration: 0.18)) { showSigned.toggle() }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    if showSigned {
                        signedRows(filteredCertSigned, now: context.date)
                    }
                }

                if !filteredAppleID.isEmpty {
                    LibrarySectionHeader(title: "Free Dev", count: filteredAppleID.count) {
                        withAnimation(.easeOut(duration: 0.18)) { showAppleID.toggle() }
                    }
                    .padding(.top, filteredCertSigned.isEmpty ? 0 : 10)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    if showAppleID {
                        signedRows(filteredAppleID, now: context.date)
                    }
                }

                if !filteredImported.isEmpty {
                    LibrarySectionHeader(title: "Imported", count: filteredImported.count) {
                        withAnimation(.easeOut(duration: 0.18)) { showImported.toggle() }
                    }
                    .padding(.top, (filteredCertSigned.isEmpty && filteredAppleID.isEmpty) ? 0 : 10)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                    if showImported {
                        ForEach(Array(filteredImported.enumerated()), id: \.element.id) { index, item in
                            VStack(spacing: 0) {
                                LibraryImportedRow(
                                    app: item,
                                    icon: signedApps.importedIconImage(for: item),
                                    onSign: { openOptions(for: item) },
                                    onDelete: { signedApps.removeImported(item) }
                                )
                                if index < filteredImported.count - 1 {
                                    Divider()
                                        .padding(.leading, 80)
                                        .opacity(0.35)
                                }
                            }
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder
    private func signedRows(_ apps: [SignedAppsStore.InstalledApp], now: Date) -> some View {
        ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
            let activeHere = queue.isActive(app) && isBusy
            VStack(spacing: 0) {
                LibrarySignedRow(
                    app: app,
                    now: now,
                    icon: signedApps.iconImage(for: app),
                    isActive: activeHere,
                    activeProgress: activeHere ? activeProgress : nil,
                    isQueued: queue.isQueued(app),
                    canResignWithActive: canResignWithActive(app),
                    onRefresh: { queue.refresh([app]) },
                    onEditOptions: {
                        if activeHere {
                            selectedDetent = .height(Self.compactHeight)
                            activeSheet = .install
                        } else {
                            openOptions(for: app)
                        }
                    },
                    onResignWithActive: {
                        if let active = accountStore.active {
                            queue.refresh([app], using: active)
                        }
                    },
                    onDelete: { signedApps.remove(app) }
                )
                if index < apps.count - 1 {
                    Divider()
                        .padding(.leading, 80)
                        .opacity(0.35)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
    }

    private func openOptions(for app: SignedAppsStore.InstalledApp) {
        activeSheet = .signingOptions(SigningRequest(
            ipaURL: signedApps.ipaURL(for: app),
            initialOptions: signedApps.resolvedOptions(for: app),
            initialAccountID: app.accountID ?? accountStore.active?.id,
            existingAppID: app.id,
            importedAppID: nil,
            isRefresh: true,
            displayName: app.name
        ))
    }

    private func openOptions(for item: SignedAppsStore.ImportedApp) {
        activeSheet = .signingOptions(SigningRequest(
            ipaURL: signedApps.importedIPAURL(for: item),
            initialOptions: SigningOptions(),
            initialAccountID: accountStore.active?.id,
            existingAppID: nil,
            importedAppID: item.id,
            isRefresh: false,
            displayName: item.name
        ))
    }

    private func canResignWithActive(_ app: SignedAppsStore.InstalledApp) -> Bool {
        guard let active = accountStore.active else { return false }
        if let accountID = app.accountID { return active.id != accountID }
        return !app.teamID.isEmpty && active.keys.team != app.teamID
    }
}

/// Crisp section header with a subtle count badge (matching Feather's Library rhythm).
private struct LibrarySectionHeader: View {
    let title: String
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(count)")
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 22, minHeight: 22)
                    .padding(.horizontal, 5)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// App Store / Feather signed row: 52×52 icon (with live iOS radial ring during signing),
/// 2 clean lines, and a compact 26pt medium-weight pill.
private struct LibrarySignedRow: View {
    let app: SignedAppsStore.InstalledApp
    let now: Date
    let icon: UIImage?
    let isActive: Bool
    let activeProgress: Double?
    let isQueued: Bool
    let canResignWithActive: Bool
    let onRefresh: () -> Void
    let onEditOptions: () -> Void
    let onResignWithActive: () -> Void
    let onDelete: () -> Void

    private static let featherGreen = Color(red: 0.16, green: 0.72, blue: 0.35)
    private static let featherOrange = Color(red: 0.90, green: 0.54, blue: 0.08)
    private static let featherRed = Color(red: 0.88, green: 0.27, blue: 0.25)

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                AppIconView(image: icon, size: 52, progress: activeProgress)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(app.version) • \(app.bundleID)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onEditOptions)
            refreshPill
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contextMenu {
            Button("Refresh", systemImage: "arrow.clockwise", action: onRefresh)
                .disabled(isActive || isQueued)
            Button("Signing Options", systemImage: "slider.horizontal.3", action: onEditOptions)
                .disabled(isActive || isQueued)
            if canResignWithActive {
                Button("Re-sign with Active Account", systemImage: "person.crop.circle", action: onResignWithActive)
                    .disabled(isActive || isQueued)
            }
            Divider()
            Button("Remove", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }

    @ViewBuilder
    private var refreshPill: some View {
        if isActive {
            Text("\(Int((activeProgress ?? 0) * 100))%")
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Color(.tertiarySystemFill), in: Capsule())
        } else if isQueued {
            Text("Queued")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Color(.tertiarySystemFill), in: Capsule())
        } else {
            let urgency = app.expiryUrgency(now: now)
            Button(action: onRefresh) {
                Text(app.expiryBadge(now: now))
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(pillColor(urgency), in: Capsule())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("Refresh \(app.name), \(app.expiryBadge(now: now))")
        }
    }

    private func pillColor(_ urgency: SignedAppsStore.InstalledApp.ExpiryUrgency) -> Color {
        switch urgency {
        case .normal: Self.featherGreen
        case .soon: Self.featherOrange
        case .expired: Self.featherRed
        }
    }
}

/// App Store / Feather imported row with a slim dark "Sign" pill.
private struct LibraryImportedRow: View {
    let app: SignedAppsStore.ImportedApp
    let icon: UIImage?
    let onSign: () -> Void
    let onDelete: () -> Void

    private static let signInk = Color(red: 0.54, green: 0.56, blue: 0.98)

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                AppIconView(image: icon, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(app.version) • \(app.bundleID)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onSign)

            Button(action: onSign) {
                Text("Sign")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Self.signInk)
                    .padding(.horizontal, 14)
                    .frame(height: 26)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }
            .buttonStyle(PressScaleButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contextMenu {
            Button("Sign", systemImage: "signature", action: onSign)
            Divider()
            Button("Remove", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }
}

/// Install sheet matching Feather's `InstallPreviewView` + `InstallProgressView` on iOS 26:
/// - Compact detent (`200pt`): native iOS 26 Liquid Glass outer sheet with `.presentationDragIndicator(.visible)`
///   and Feather's concentric `Color(.secondarySystemBackground)` card (`cornerRadius: 28`, `.padding(16)`),
///   centered icon with `PieShape` mask, bottom-left status, and optional right action (`Install` / `Retry`).
/// - Drag transition: single shared `AppIconView` driven 1:1 by live sheet height; the compact card
///   smoothly dissolves into the native Liquid Glass sheet with translucent grouped detail cards.
/// - Expanded detent: tightly fitted to measured content height, scrolling disabled unless queue overflows.
private struct FeatherInstallSheet: View {
    let queue: InstallQueue
    @ObservedObject var installer: Installer
    let signedApps: SignedAppsStore
    let progress: Double
    let needsScroll: Bool
    let compactHeight: CGFloat
    let onOpenSettings: () -> Void
    @Binding var detent: PresentationDetent
    @Binding var expandedContentHeight: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var cachedSignedIcon: UIImage?
    @State private var cachedSignedTitle = ""
    @State private var compactBaseHeight: CGFloat?

    private var displayIcon: UIImage? {
        if let signed = queue.signed {
            if cachedSignedTitle == signed.title, let cachedSignedIcon { return cachedSignedIcon }
            if let data = signed.icon { return UIImage(data: data) }
        }
        if let existingID = queue.current?.existingAppID,
           let match = signedApps.apps.first(where: { $0.id == existingID }) {
            return signedApps.iconImage(for: match)
        }
        return queue.lastIcon
    }

    private var isCompleted: Bool {
        if queue.signed != nil, queue.step == nil, installer.state == .delivered {
            return true
        }
        if queue.step == nil, queue.signed == nil, !queue.finished.isEmpty {
            return !queue.finished.contains {
                if case .failed = $0.outcome { return true }
                return false
            }
        }
        return false
    }

    private var isFailed: Bool {
        if queue.signed != nil, case .failed = installer.state { return true }
        if queue.step == nil, queue.signed == nil, !queue.finished.isEmpty {
            return queue.finished.contains {
                if case .failed = $0.outcome { return true }
                return false
            }
        }
        return false
    }

    private var showRing: Bool {
        queue.step != nil || (queue.signed != nil && !isFailed && !isCompleted)
    }

    private var maskedProgress: Double? {
        if isCompleted { return 1.0 }
        if showRing { return progress }
        return nil
    }

    private var statusSymbol: String {
        if let step = queue.step {
            switch step {
            case .unpack: return "archivebox.fill"
            case .profile: return "doc.text.fill"
            case .sign: return "signature"
            }
        }
        if queue.signed != nil {
            switch installer.state {
            case .idle: return "arrow.down.circle.fill"
            case .waiting, .sending: return "arrow.down.app.fill"
            case .delivered: return "checkmark.circle.fill"
            case .failed: return "exclamationmark.triangle.fill"
            }
        }
        return isFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
    }

    private var statusLabel: String {
        if let step = queue.step {
            switch step {
            case .unpack: return "Unpacking"
            case .profile: return "Preparing"
            case .sign: return "Packaging"
            }
        }
        if queue.signed != nil {
            switch installer.state {
            case .idle: return "Ready"
            case .waiting: return "Confirm install"
            case .sending: return "Installing"
            case .delivered: return "Installed"
            case .failed(let reason): return reason
            }
        }
        let failed = queue.finished.filter {
            if case .failed = $0.outcome { return true }
            return false
        }.count
        if queue.finished.count == 1, let only = queue.finished.first, case .failed(let reason) = only.outcome {
            return reason
        }
        return failed > 0 ? "\(queue.finished.count - failed) done, \(failed) failed" : "Done"
    }

    private var statusColor: Color {
        if queue.signed != nil {
            if case .failed = installer.state { return .red }
            if installer.state == .delivered { return .green }
        }
        return .primary
    }

    private static let compactCardPad: CGFloat = 16
    private static let compactCardRadius: CGFloat = 28
    private static let scrollTopPad: CGFloat = 26
    private static let iconSize: CGFloat = 68
    private static let cardCornerRadius: CGFloat = 20

    private var cardFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.65)
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }

    private var canTriggerInstall: Bool {
        queue.signed != nil && (installer.state == .idle || installer.state.failed)
    }

    private var canRetry: Bool {
        queue.step == nil && queue.signed == nil && queue.lastFailedItem != nil
    }

    private var isAuthError: Bool {
        guard isFailed else { return false }
        let lower = statusLabel.lowercased()
        return lower.contains("-22411")
            || lower.contains("sign in again")
            || lower.contains("session expired")
            || lower.contains("developer token")
    }

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let topSafeArea = proxy.safeAreaInsets.top
            let bottomSafeArea = proxy.safeAreaInsets.bottom
            let verticalSafeArea = topSafeArea + bottomSafeArea
            let baseHeight = compactBaseHeight ?? height
            let dragRange = max(100, min(160, (expandedContentHeight - compactHeight) * 0.65))

            let t = min(max((height - baseHeight) / dragRange, 0), 1)
            let easedT = t * t * (3 - 2 * t)
            let compactOpacity = max(0, 1 - t / 0.30)
            let expandedRaw = min(max((t - 0.18) / 0.68, 0), 1)
            let expandedT = expandedRaw * expandedRaw * (3 - 2 * expandedRaw)

            let compactCardHeight = max(116, baseHeight - Self.compactCardPad * 2)
            let compactCenterY = Self.compactCardPad + compactCardHeight / 2 - 4
            let expandedCenterY = Self.scrollTopPad + Self.iconSize / 2
            let iconOffsetY = (compactCenterY - expandedCenterY) * (1 - easedT)

            ZStack(alignment: .top) {
                // Feather's exact concentric `secondarySystemBackground` card inside the native
                // iOS 26 Liquid Glass sheet; smoothly fades into the glass platter as it expands.
                RoundedRectangle(cornerRadius: Self.compactCardRadius, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
                    .frame(height: max(compactCardHeight, height - Self.compactCardPad * 2))
                    .padding(Self.compactCardPad)
                    .opacity(compactOpacity)
                    .allowsHitTesting(false)

                if needsScroll {
                    ScrollView {
                        expandedStack(
                            expandedT: expandedT,
                            iconOffsetY: iconOffsetY,
                            bottomSafeArea: bottomSafeArea,
                            verticalSafeArea: verticalSafeArea
                        )
                    }
                    .scrollDisabled(t < 0.85)
                    .scrollIndicators(.hidden)
                } else {
                    expandedStack(
                        expandedT: expandedT,
                        iconOffsetY: iconOffsetY,
                        bottomSafeArea: bottomSafeArea,
                        verticalSafeArea: verticalSafeArea
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .clipped()
                }

                // Compact Feather `_status()` + contextual action button inside the card.
                HStack(alignment: .center, spacing: 10) {
                    HStack(spacing: 6) {
                        Label(statusLabel, systemImage: statusSymbol)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(statusColor)
                            .labelStyle(.titleAndIcon)
                            .lineLimit(1)
                            .animation(.smooth, value: statusSymbol)
                        if queue.batchTotal > 1 && (queue.step != nil || queue.signed != nil) {
                            Text("\(queue.batchIndex)/\(queue.batchTotal)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }

                    Spacer(minLength: 8)

                    if canTriggerInstall {
                        Button("Install", action: queue.install)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.tint)
                            .buttonStyle(.plain)
                    } else if canRetry {
                        Button("Retry", action: queue.retryFailed)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.tint)
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Self.compactCardPad + 16)
                .padding(.bottom, Self.compactCardPad + 14)
                .frame(maxWidth: .infinity, alignment: .bottom)
                .frame(height: baseHeight, alignment: .bottom)
                .opacity(compactOpacity)
                .allowsHitTesting(t < 0.2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onChange(of: height, initial: true) { _, newHeight in
                guard newHeight > 80, detent == .height(compactHeight), compactBaseHeight == nil else { return }
                compactBaseHeight = newHeight
            }
        }
        .onChange(of: queue.signed?.title, initial: true) {
            if let signed = queue.signed {
                cachedSignedTitle = signed.title
                cachedSignedIcon = signed.icon.flatMap(UIImage.init(data:))
            } else {
                cachedSignedTitle = ""
                cachedSignedIcon = nil
            }
        }
    }

    @ViewBuilder
    private func expandedStack(
        expandedT: CGFloat,
        iconOffsetY: CGFloat,
        bottomSafeArea: CGFloat,
        verticalSafeArea: CGFloat
    ) -> some View {
        VStack(spacing: 14) {
            VStack(spacing: 8) {
                AppIconView(
                    image: displayIcon,
                    size: Self.iconSize,
                    progress: maskedProgress,
                    isCompleted: isCompleted,
                    isPulsingActive: showRing,
                    showBorder: false,
                    featherExact: true
                )
                .scaleEffect(reduceMotion ? 1.0 : (1.0 + 0.08 * expandedT))
                .offset(y: iconOffsetY)
                .zIndex(1)

                VStack(spacing: 3) {
                    Text(queue.signed?.title ?? queue.current?.name ?? (queue.finished.count == 1 ? queue.finished[0].name : "Summary"))
                        .font(.headline.weight(.semibold))
                        .multilineTextAlignment(.center)

                    if let signed = queue.signed {
                        Text("\(signed.version) • \(signed.package.size.formatted(.byteCount(style: .file)))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Label(statusLabel, systemImage: statusSymbol)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(statusColor == .primary ? .secondary : statusColor)
                        .multilineTextAlignment(.center)
                        .padding(.top, 1)

                    if canTriggerInstall {
                        Button("Install", action: queue.install)
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                            .padding(.top, 6)
                    } else if canRetry || isAuthError {
                        HStack(spacing: 10) {
                            if canRetry {
                                Button("Retry", action: queue.retryFailed)
                                    .buttonStyle(.glassProminent)
                                    .controlSize(.small)
                            }
                            if isAuthError {
                                Button("Settings", action: onOpenSettings)
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                        .padding(.top, 6)
                    }
                }
                .opacity(expandedT)
                .offset(y: reduceMotion ? 0 : (14 * (1 - expandedT)))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Self.scrollTopPad)

            VStack(spacing: 14) {
                expandedSections
            }
            .opacity(expandedT)
            .offset(y: reduceMotion ? 0 : (18 * (1 - expandedT)))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, bottomSafeArea > 0 ? 12 : 18)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured in
            let target = measured + verticalSafeArea
            guard target > 120, abs(target - expandedContentHeight) > 3 else { return }
            expandedContentHeight = target
        }
    }

    @ViewBuilder
    private var expandedSections: some View {
        if let signed = queue.signed {
            groupedCard(title: "App Details") {
                detailRow(label: "Bundle ID") {
                    Text(signed.bundleID)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                rowDivider
                detailRow(label: "Size") {
                    Text(signed.package.size.formatted(.byteCount(style: .file)))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if let expiresAt = signed.expiresAt {
                    rowDivider
                    detailRow(label: "Expires") {
                        Text(Self.expiryLabel(for: expiresAt))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }

            let stages = Self.cleanTimings(from: signed.timings)
            if !stages.isEmpty {
                groupedCard(
                    title: "Signing Time",
                    trailing: "\(signed.seconds.formatted(.number.precision(.fractionLength(1)))) s"
                ) {
                    ForEach(Array(stages.enumerated()), id: \.element.label) { idx, stage in
                        if idx > 0 { rowDivider }
                        detailRow(label: stage.label) {
                            Text("\(stage.seconds, format: .number.precision(.fractionLength(2))) s")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }
        }

        if !queue.waiting.isEmpty {
            groupedCard(title: "Up Next") {
                ForEach(Array(queue.waiting.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 { rowDivider }
                    HStack {
                        Text(item.name)
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }

        let hideSingleFailedDuplicate = isFailed && queue.finished.count == 1 && queue.signed == nil && queue.step == nil
        if !queue.finished.isEmpty && !hideSingleFailedDuplicate {
            groupedCard(title: "Completed") {
                ForEach(Array(queue.finished.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 { rowDivider }
                    FinishedRow(app: item)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
            }
        }
    }

    private func groupedCard<Content: View>(
        title: String,
        trailing: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let trailing {
                    Text(trailing)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 14)

            VStack(spacing: 0) {
                content()
            }
            .background(
                cardFill,
                in: RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
                    .strokeBorder(cardBorder, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
    }

    private func detailRow<Value: View>(label: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer(minLength: 12)
            value()
                .font(.subheadline)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var rowDivider: some View {
        Divider()
            .padding(.leading, 14)
            .opacity(0.45)
    }

    private struct TimingStage {
        let label: String
        let seconds: Double
    }

    private static func cleanTimings(from raw: [(step: String, seconds: Double)]) -> [TimingStage] {
        let mapping: [String: String] = [
            "Unpack": "Unpack",
            "Profile": "Provisioning",
            "Sign": "Signing",
            "Plan IPA": "Packaging",
            "Pack": "Packaging",
        ]
        var result: [TimingStage] = []
        for entry in raw {
            guard let label = mapping[entry.step] else { continue }
            result.append(TimingStage(label: label, seconds: entry.seconds))
        }
        return result
    }

    private static func expiryLabel(for date: Date) -> String {
        let remaining = date.timeIntervalSinceNow
        if remaining <= 0 { return "Expired" }
        let hours = remaining / 3600
        if hours >= 24 {
            let days = Int(hours / 24)
            return days == 1 ? "1 day" : "\(days) days"
        }
        if hours >= 1 {
            let h = Int(hours)
            return h == 1 ? "1 hr" : "\(h) hrs"
        }
        let mins = max(1, Int(remaining / 60))
        return "\(mins) min"
    }
}

private extension Installer.State {
    var failed: Bool { if case .failed = self { true } else { false } }
}

private struct FinishedRow: View {
    let app: InstallQueue.Finished

    var body: some View {
        HStack(spacing: 10) {
            switch app.outcome {
            case .installed: Image(systemName: "checkmark").font(.caption).foregroundStyle(.green).frame(width: 16)
            case .skipped: Image(systemName: "minus").font(.caption).foregroundStyle(.secondary).frame(width: 16)
            case .failed: Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).frame(width: 16)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name).font(.subheadline).lineLimit(1)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String? {
        switch app.outcome {
        case .installed: nil
        case .skipped: "Skipped"
        case .failed(let reason): reason
        }
    }
}

/// Immediate tactile press feedback without heavy bounce.
private struct PressScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.96 : 1.0))
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Feather-accurate `InstallProgressView` pie mask shape.
private struct PieShape: Shape {
    var progress: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        let startAngle = Angle(degrees: -90)
        let endAngle = Angle(degrees: -90 + progress * 360)

        path.move(to: center)
        path.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        path.closeSubpath()

        return path
    }

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
}

/// Cached app icon thumbnail matching Feather's `InstallProgressView.swift` 1:1
/// (dimmed 0.2 base icon + full-brightness icon masked by `Circle().strokeBorder` + `PieShape`,
/// with no extra drawn colored ring).
private struct AppIconView: View {
    let image: UIImage?
    var size: CGFloat = 52
    var progress: Double? = nil
    var isCompleted = false
    var isPulsingActive = false
    var showBorder = true
    var featherExact = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        let lineWidth = featherExact ? 5.0 : max(3.5, size * (4.5 / 54.0))

        Group {
            if let progress {
                let clamped = min(max(progress, 0.0), 1.0)
                ZStack {
                    iconContent(shape: shape)
                        .opacity(featherExact ? 0.2 : 0.32)
                    iconContent(shape: shape)
                        .mask(
                            ZStack {
                                Circle()
                                    .strokeBorder(Color.white, lineWidth: lineWidth)
                                PieShape(progress: clamped)
                                    .scaleEffect(isCompleted ? 2.2 : 1.0)
                                    .animation(.smooth, value: isCompleted)
                            }
                        )
                        .animation(.smooth, value: clamped)
                }
                .overlay {
                    if !featherExact {
                        shape.strokeBorder(.primary.opacity(0.14), lineWidth: 0.75)
                    }
                }
            } else {
                iconContent(shape: shape)
            }
        }
        .scaleEffect(pulsingScale)
        .onAppear {
            updatePulse(active: isPulsingActive)
        }
        .onChange(of: isPulsingActive) { _, active in
            updatePulse(active: active)
        }
        .accessibilityHidden(true)
    }

    private var pulsingScale: CGFloat {
        guard isPulsingActive, !reduceMotion else { return 1.0 }
        if featherExact {
            return isPulsing ? 0.96 : 0.90
        }
        return isPulsing ? 0.99 : 0.94
    }

    private func updatePulse(active: Bool) {
        guard active, !reduceMotion else {
            withAnimation(.easeOut(duration: 0.2)) {
                isPulsing = false
            }
            return
        }
        isPulsing = false
        withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
            isPulsing = true
        }
    }

    @ViewBuilder
    private func iconContent(shape: RoundedRectangle) -> some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "app")
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.24)
                    .foregroundStyle(.secondary)
                    .background(Color(.tertiarySystemFill))
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay {
            if showBorder {
                shape.strokeBorder(Color(.separator).opacity(0.4), lineWidth: 0.5)
            }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
