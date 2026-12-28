import SwiftUI

struct ContentView: View {
    @State private var queue = InstallQueue()
    @State private var keys = SigningKeys.stored.load()
    @State private var catalog = Catalog()
    @State private var downloader = Downloader()
    @State private var tab = Page.install
    @State private var check = DeviceCheck()
    @State private var accountStore = AccountStore()
    @State private var signedApps = SignedAppsStore()
    @State private var localDev = LocalDevVPN()
    @State private var iconManager = AppIconManager()
    @State private var sharedFiles = 0
    /// Setup has been completed once. Removing keys later goes through Settings instead.
    @AppStorage("setup.done") private var setupDone = false
    @AppStorage(Appearance.styleKey) private var styleRaw = UIUserInterfaceStyle.unspecified.rawValue
    @AppStorage(Appearance.tintKey) private var tintHex = Appearance.defaultTintHex
    @Environment(\.scenePhase) private var scenePhase

    private enum Page { case discover, install, settings }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Discover", systemImage: "sparkle.magnifyingglass", value: Page.discover) {
                DiscoverView(catalog: catalog, downloader: downloader, canSign: keys != nil) { file in
                    queue.add([file])
                    // Stay while more apps are downloading.
                    if downloader.appID == nil { tab = .install }
                }
                .smoothTabTransitions()
            }
            Tab("Library", systemImage: "square.grid.2x2.fill", value: Page.install) {
                InstallView(queue: queue, installer: queue.installer,
                            signedApps: signedApps, accountStore: accountStore,
                            localDev: localDev, onOpenSettings: { tab = .settings })
                .smoothTabTransitions()
            }
            Tab("Settings", systemImage: "gearshape", value: Page.settings) {
                SettingsView(keys: $keys, installer: queue.installer, check: check,
                             accountStore: accountStore, localDev: localDev,
                             iconManager: iconManager, signedApps: signedApps,
                             queue: queue, onShowInstall: { tab = .install })
                .smoothTabTransitions()
            }
        }
        .tint(Appearance.color(hex: tintHex))
        .preferredColorScheme(Appearance.colorScheme(for: styleRaw))
        .environment(\.sharedFiles, sharedFiles)
        .onOpenURL(perform: open)
        .onAppear {
            queue.localDev = localDev
            queue.signedApps = signedApps
            queue.accountStore = accountStore
            Appearance.applyToWindows(styleRaw: styleRaw, tintHex: tintHex)
        }
        .onChange(of: styleRaw) { _, newValue in
            Appearance.applyToWindows(styleRaw: newValue, tintHex: tintHex)
        }
        .onChange(of: tintHex) { _, newHex in
            Appearance.applyToWindows(styleRaw: styleRaw, tintHex: newHex)
        }
        .onChange(of: keys, initial: true) { queue.keys = keys }
        .task { await refreshLocalDevAndAccount() }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                queue.becameActive()
                iconManager.sync()
                signedApps.applyAutoCleanup()
                Task { await refreshLocalDevAndAccount() }
            }
        }
        .modifier(AsksAboutExtensions(queue: queue))
        // Not "keys == nil": iOS keeps the Keychain when an app is deleted, and a fresh install
        // should still walk through setup.
        .fullScreenCover(isPresented: .constant(!setupDone)) {
            Onboarding(installer: queue.installer, check: check, iconManager: iconManager) { ready in
                accountStore.add(keys: ready, label: ready.displayName)
                keys = ready
                setupDone = true
            }
            .interactiveDismissDisabled()
        }
    }

    private func refreshLocalDevAndAccount() async {
        await localDev.checkTunnel()
        if let fallback = accountStore.fallbackIfAppleIDUnavailable(localDevOnline: localDev.isOnline) {
            keys = fallback.keys
        }
    }

    /// An IPA from another app's share sheet; several shared together arrive one by one.
    private func open(_ file: URL) {
        guard file.isFileURL else { return }
        tab = .install
        sharedFiles += 1
        queue.add([SharedFile.claim(file)])
    }
}

/// Asked over whichever tab is open, as the queue goes on in all of them.
private struct AsksAboutExtensions: ViewModifier {
    let queue: InstallQueue

    func body(content: Content) -> some View {
        content.alert(
            "\u{201C}\(queue.question?.title ?? "")\u{201D} Contains Extensions",
            isPresented: Binding(get: { queue.question != nil }, set: { if !$0, queue.question != nil { queue.answer(nil) } }),
            presenting: queue.question
        ) { _ in
            Button("Keep App Extensions") { queue.answer(true) }
            Button("Remove App Extensions", role: .destructive) { queue.answer(false) }
            Button(queue.waiting.isEmpty ? "Cancel" : "Skip This App", role: .cancel) { queue.answer(nil) }
        } message: { question in
            Text("\(question.names.formatted()). Some apps, like browsers, don't work without their extensions. Each one kept gets its own App ID on your developer account.\n\nTo always keep them, turn on Always Keep Extensions in Settings.")
        }
    }
}
