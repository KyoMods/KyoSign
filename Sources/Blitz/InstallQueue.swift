import SwiftUI

/// Signs and installs IPAs one after another. iOS asks about each app in turn, so the next one
/// starts once iOS has the last one.
@MainActor @Observable
final class InstallQueue {
    struct Item: Identifiable {
        let id = UUID()
        let file: URL
        let displayName: String?
        let accountKeys: SigningKeys?
        let accountID: UUID?
        let accountLabel: String?
        let existingAppID: UUID?
        let importedAppID: UUID?
        let preferredKeepExtensions: Bool?
        let forceRefreshProfile: Bool
        let isRefresh: Bool
        let options: SigningOptions?

        var name: String {
            if let displayName = options?.normalizedDisplayName, !displayName.isEmpty {
                return displayName
            }
            return displayName ?? file.deletingPathExtension().lastPathComponent
        }

        init(
            file: URL,
            displayName: String? = nil,
            accountKeys: SigningKeys? = nil,
            accountID: UUID? = nil,
            accountLabel: String? = nil,
            existingAppID: UUID? = nil,
            importedAppID: UUID? = nil,
            preferredKeepExtensions: Bool? = nil,
            forceRefreshProfile: Bool = false,
            isRefresh: Bool = false,
            options: SigningOptions? = nil
        ) {
            self.file = file
            self.displayName = displayName
            self.accountKeys = accountKeys
            self.accountID = accountID
            self.accountLabel = accountLabel
            self.existingAppID = existingAppID
            self.importedAppID = importedAppID
            self.preferredKeepExtensions = preferredKeepExtensions
            self.forceRefreshProfile = forceRefreshProfile
            self.isRefresh = isRefresh
            self.options = options
        }
    }

    struct Finished: Identifiable {
        enum Outcome { case installed, skipped, failed(String) }

        let id = UUID()
        let name: String
        let outcome: Outcome
    }

    private(set) var waiting: [Item] = []
    private(set) var current: Item?
    /// How far signing the current app is; nil once it is signed.
    private(set) var step: SigningStep?
    private(set) var signed: SignedApp?
    /// The apps before the current one, since the queue was last empty.
    private(set) var finished: [Finished] = []
    /// The app being signed has extensions, and we ask whether to keep them.
    private(set) var question: ExtensionQuestion?
    /// Total items in the current batch (used by the floating progress bar).
    private(set) var batchTotal = 0
    /// Cached icon for the current or just-finished item so imported/failed IPAs still show art.
    private(set) var lastIcon: UIImage?
    /// Last failed item so the install sheet can offer a one-tap Retry.
    private(set) var lastFailedItem: Item?

    /// The setting that keeps extensions without asking.
    nonisolated static let keepExtensions = "extensions.keepAll"

    /// Nothing is signed until there are keys.
    var keys: SigningKeys? { didSet { next() } }
    /// Used automatically when installing apps signed with an Apple ID account.
    var localDev: LocalDevVPN?
    /// Tracks signed apps and retained unsigned IPAs for refreshing.
    var signedApps: SignedAppsStore?
    /// Used to match installed apps back to their owning account(s).
    var accountStore: AccountStore?

    let installer = Installer()
    /// Signed while Blitz wasn't on screen, so the install starts when it is.
    @ObservationIgnored private var installWhenActive = false
    /// The answer about the current app's extensions, for signing it again.
    @ObservationIgnored private var kept: Bool?
    @ObservationIgnored private var answered: CheckedContinuation<Bool?, Never>?
    @ObservationIgnored private let background = BackgroundTime()
    @ObservationIgnored private var currentKeys: SigningKeys?
    @ObservationIgnored private var stagedIPA: URL?
    @ObservationIgnored private var recordedCurrent = false

    var batchIndex: Int {
        min(max(1, finished.count + (current == nil ? 0 : 1)), max(1, batchTotal))
    }

    func isActive(_ app: SignedAppsStore.InstalledApp) -> Bool {
        current?.existingAppID == app.id
    }

    func isQueued(_ app: SignedAppsStore.InstalledApp) -> Bool {
        waiting.contains(where: { $0.existingAppID == app.id })
    }

    func add(_ files: [URL]) {
        guard !files.isEmpty else { return }
        // The last app is done with and only its result is still on show.
        if waiting.isEmpty, signed != nil, !installer.state.busy { close() }
        if waiting.isEmpty, current == nil {
            if let old = lastFailedItem, !old.isRefresh { IncomingFile.release(old.file) }
            finished = []
            batchTotal = 0
            lastFailedItem = nil
            lastIcon = nil
        }
        let active = accountStore?.active
        waiting += files.map {
            Item(
                file: $0,
                accountID: active?.id,
                accountLabel: active?.label
            )
        }
        batchTotal += files.count
        next()
    }

    /// Adds a single IPA with explicit account and Feather-style signing options.
    func add(
        _ file: URL,
        account: AccountStore.Account,
        options: SigningOptions,
        existingAppID: UUID? = nil,
        importedAppID: UUID? = nil,
        isRefresh: Bool = false,
        displayName: String? = nil
    ) {
        if waiting.isEmpty, signed != nil, !installer.state.busy { close() }
        if waiting.isEmpty, current == nil {
            finished = []
            batchTotal = 0
        }
        waiting.append(Item(
            file: file,
            displayName: displayName,
            accountKeys: account.keys,
            accountID: account.id,
            accountLabel: account.label,
            existingAppID: existingAppID,
            importedAppID: importedAppID,
            preferredKeepExtensions: options.keepExtensions,
            forceRefreshProfile: isRefresh,
            isRefresh: isRefresh,
            options: options
        ))
        batchTotal += 1
        next()
    }

    /// Re-signs and reinstalls previously installed app(s) with fresh provisioning profiles,
    /// using each app's owning account unless `overrideAccount` is supplied.
    func refresh(_ apps: [SignedAppsStore.InstalledApp], using overrideAccount: AccountStore.Account? = nil) {
        guard !apps.isEmpty, let signedApps else { return }
        if waiting.isEmpty, signed != nil, !installer.state.busy { close() }
        if waiting.isEmpty, current == nil {
            finished = []
            batchTotal = 0
        }

        var enqueued = 0
        for app in apps {
            if isActive(app) || isQueued(app) { continue }
            let ipa = signedApps.ipaURL(for: app)
            guard FileManager.default.fileExists(atPath: ipa.path) else {
                finished.append(Finished(name: app.name, outcome: .failed("Saved IPA is missing. Re-install it once to enable refresh.")))
                enqueued += 1
                continue
            }
            guard let account = overrideAccount ?? resolveAccount(for: app) else {
                finished.append(Finished(name: app.name, outcome: .failed("Owning account was removed. Long-press to re-sign with your active account.")))
                enqueued += 1
                continue
            }
            let savedOptions = signedApps.resolvedOptions(for: app)
            waiting.append(Item(
                file: ipa,
                displayName: app.name,
                accountKeys: account.keys,
                accountID: account.id,
                accountLabel: account.label,
                existingAppID: app.id,
                preferredKeepExtensions: app.keptExtensions,
                forceRefreshProfile: true,
                isRefresh: true,
                options: savedOptions
            ))
            enqueued += 1
        }
        batchTotal += enqueued
        next()
    }

    func dismissSummary() {
        guard current == nil, signed == nil else { return }
        if let old = lastFailedItem, !old.isRefresh { IncomingFile.release(old.file) }
        finished = []
        batchTotal = 0
        lastIcon = nil
        lastFailedItem = nil
    }

    func retryFailed() {
        guard current == nil, signed == nil, let failed = lastFailedItem else { return }
        guard FileManager.default.fileExists(atPath: failed.file.path) else { return }
        let refreshedKeys: SigningKeys? = failed.accountID.flatMap { id in
            accountStore?.accounts.first(where: { $0.id == id })?.keys
        } ?? failed.accountKeys ?? keys
        finished = []
        batchTotal = 1
        lastFailedItem = nil
        waiting.append(Item(
            file: failed.file,
            displayName: failed.displayName,
            accountKeys: refreshedKeys,
            accountID: failed.accountID,
            accountLabel: failed.accountLabel,
            existingAppID: failed.existingAppID,
            importedAppID: failed.importedAppID,
            preferredKeepExtensions: failed.preferredKeepExtensions,
            forceRefreshProfile: failed.forceRefreshProfile,
            isRefresh: failed.isRefresh,
            options: failed.options
        ))
        next()
    }

    func remove(_ offsets: IndexSet) {
        for index in offsets {
            let item = waiting[index]
            if !item.isRefresh { IncomingFile.release(item.file) }
        }
        waiting.remove(atOffsets: offsets)
        batchTotal = max(0, batchTotal - offsets.count)
    }

    /// Goes on to the next app, whether or not this one was installed.
    func skip() {
        guard signed != nil else { return }
        finish(installer.state == .delivered ? .installed : .skipped)
    }

    /// Back to the start, once the last app is signed.
    func clear() {
        guard signed != nil, waiting.isEmpty else { return }
        close()
        finished = []
        batchTotal = 0
    }

    func install() {
        guard let signed else { return }
        installWhenActive = false
        let onDelivered: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            recordCurrentIfNeeded()
            guard !waiting.isEmpty else { return }
            finish(.installed)
        }
        if (currentKeys ?? keys)?.isAppleID == true, let localDev {
            installer.installViaLocalDev(signed, localDev: localDev, delivered: onDelivered)
        } else {
            installer.install(signed, delivered: onDelivered)
        }
    }

    func becameActive() {
        if installWhenActive { install() } else { installer.promptClosed() }
    }

    func answer(_ keep: Bool?) {
        question = nil
        kept = keep
        answered?.resume(returning: keep)
        answered = nil
    }

    // MARK: Steps

    private func resolveAccount(for app: SignedAppsStore.InstalledApp) -> AccountStore.Account? {
        guard let accountStore else { return nil }
        if let accountID = app.accountID,
           let match = accountStore.accounts.first(where: { $0.id == accountID }) {
            return match
        }
        if !app.teamID.isEmpty,
           let match = accountStore.accounts.first(where: { $0.keys.team == app.teamID }) {
            return match
        }
        return nil
    }

    private func next() {
        guard current == nil, !waiting.isEmpty else { return }
        guard let first = waiting.first, let effectiveKeys = first.accountKeys ?? keys else { return }
        let item = waiting.removeFirst()
        current = item
        currentKeys = effectiveKeys
        recordedCurrent = false
        lastFailedItem = nil
        lastIcon = lookupIcon(for: item)
        start(item, effectiveKeys)
    }

    private func lookupIcon(for item: Item) -> UIImage? {
        guard let signedApps else { return nil }
        if let existingID = item.existingAppID,
           let match = signedApps.apps.first(where: { $0.id == existingID }) {
            return signedApps.iconImage(for: match)
        }
        if let importedID = item.importedAppID,
           let imported = signedApps.imported.first(where: { $0.id == importedID }) {
            return signedApps.importedIconImage(for: imported)
        }
        let itemPath = item.file.resolvingSymlinksInPath().standardizedFileURL.path
        if let imported = signedApps.imported.first(where: {
            signedApps.importedIPAURL(for: $0).resolvingSymlinksInPath().standardizedFileURL.path == itemPath
        }) {
            return signedApps.importedIconImage(for: imported)
        }
        if let name = item.displayName,
           let imported = signedApps.imported.first(where: { $0.name == name }) {
            return signedApps.importedIconImage(for: imported)
        }
        return nil
    }

    private func start(_ item: Item, _ keys: SigningKeys) {
        step = .unpack
        background.begin()
        Installer.warmUp()
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            let result = await sign(item, keys)
            UIApplication.shared.isIdleTimerDisabled = false
            step = nil
            switch result {
            case .success(let app?):
                signed = app
                if let data = app.icon, let image = UIImage(data: data) {
                    lastIcon = image
                }
                // iOS only shows its prompt for the app on screen.
                if UIApplication.shared.applicationState == .active {
                    install()
                } else {
                    installWhenActive = true
                }
            case .success(nil): finish(.skipped)
            case .failure(let error): finish(.failed(error.localizedDescription))
            }
        }
    }

    private func sign(_ item: Item, _ keys: SigningKeys) async -> Result<SignedApp?, Error> {
        let scoped = item.file.startAccessingSecurityScopedResource()
        defer { if scoped { item.file.stopAccessingSecurityScopedResource() } }
        if !item.isRefresh, stagedIPA == nil {
            stagedIPA = SignedAppsStore.stageCopy(of: item.file)
        }
        do {
            return .success(try await Signer.sign(
                item.file,
                keys: keys,
                forceRefreshProfile: item.forceRefreshProfile,
                options: item.options,
                keepExtensions: { [item] question in
                    if let preferred = item.preferredKeepExtensions { return preferred }
                    return await self.ask(question)
                },
                progress: { self.step = $0 }
            ))
        } catch {
            return .failure(error)
        }
    }

    private func recordCurrentIfNeeded() {
        guard !recordedCurrent, let signed, let current, let signedApps else { return }
        recordedCurrent = true
        let activeKeys = currentKeys ?? keys
        let resolvedID = current.accountID ?? accountStore?.active?.id
        let resolvedLabel = current.accountLabel
            ?? accountStore?.accounts.first(where: { $0.id == resolvedID })?.label
            ?? activeKeys?.displayName
            ?? "Account"
        let resolvedAccount = accountStore?.accounts.first(where: { $0.id == resolvedID })
        let resolvedKind: AccountStore.Kind? = resolvedAccount?.kind
            ?? (activeKeys?.isAppleID == true ? .appleID : (activeKeys?.isImported == true ? .importedP12 : (activeKeys == nil ? nil : .appStoreConnectAPI)))
        signedApps.record(
            signed: signed,
            accountID: resolvedID,
            accountLabel: resolvedLabel,
            accountKind: resolvedKind,
            teamID: activeKeys?.team ?? "",
            stagedIPA: current.isRefresh ? nil : stagedIPA,
            existingID: current.existingAppID,
            options: current.options
        )
        if !current.isRefresh {
            stagedIPA = nil
            signedApps.cleanupAfterInstall(
                importedID: current.importedAppID,
                sourceURL: current.file,
                bundleID: signed.bundleID,
                originalBundleID: signed.originalBundleID
            )
        }
    }

    private func ask(_ question: ExtensionQuestion) async -> Bool? {
        if UserDefaults.standard.bool(forKey: Self.keepExtensions) { return true }
        if let kept { return kept }
        // An alert can't appear over a sheet, or while the file picker is still closing.
        while SharedFile.covered { try? await Task.sleep(for: .milliseconds(50)) }
        return await withCheckedContinuation { continuation in
            answered = continuation
            self.question = question
        }
    }

    private func finish(_ outcome: Finished.Outcome) {
        guard let current else { return }
        let failedNow: Bool
        if case .failed = outcome { failedNow = true } else { failedNow = false }
        if failedNow, FileManager.default.fileExists(atPath: current.file.path) {
            lastFailedItem = current
        } else {
            lastFailedItem = nil
        }
        finished.append(Finished(name: signed?.title ?? current.name, outcome: outcome))
        close(preserveFileForRetry: failedNow)
        next()
    }

    private func close(preserveFileForRetry: Bool = false) {
        if let current, !current.isRefresh, !preserveFileForRetry { IncomingFile.release(current.file) }
        SignedAppsStore.discardStaged(stagedIPA)
        stagedIPA = nil
        recordedCurrent = false
        current = nil
        currentKeys = nil
        signed = nil
        kept = nil
        installWhenActive = false
        installer.reset()
        background.end()
    }
}
