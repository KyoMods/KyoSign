import Foundation
import SwiftUI
import UIKit

/// Tracks apps signed and installed through KyoSign along with their original unsigned IPA
/// snapshots so they can be refreshed later with their owning account(s).
@MainActor @Observable
final class SignedAppsStore {
    struct InstalledApp: Codable, Identifiable, Equatable {
        let id: UUID
        var name: String
        var bundleID: String
        var version: String
        var accountID: UUID?
        var accountLabel: String
        var accountKind: AccountStore.Kind? = nil
        var teamID: String
        var signedAt: Date
        var expiresAt: Date?
        var keptExtensions: Bool
        var ipaFileName: String
        var iconFileName: String?
        /// Cached from the app's provisioning profile (nil on legacy records).
        var moreMemory: Bool? = nil
        /// Saved per-app Feather-style signing overrides (dylib paths stored as filenames in `dylibs/`).
        var options: SigningOptions? = nil
        var dylibFileNames: [String]? = nil

        /// Feather/SideStore-style remaining time badge: whole days while >= 24h remain,
        /// hours on the final day, minutes in the final hour.
        func expiryBadge(now: Date = .now) -> String {
            guard let expiresAt else { return "Refresh" }
            let remaining = expiresAt.timeIntervalSince(now)
            if remaining <= 0 { return "Expired" }
            let days = Int(remaining / 86_400)
            if days >= 1 {
                return days == 1 ? "1 day" : "\(days) days"
            }
            let hours = Int(remaining / 3600)
            if hours >= 1 {
                return hours == 1 ? "1 hr" : "\(hours) hrs"
            }
            let minutes = max(1, Int(remaining / 60))
            return "\(minutes) min"
        }

        enum ExpiryUrgency { case normal, soon, expired }

        func expiryUrgency(now: Date = .now) -> ExpiryUrgency {
            guard let expiresAt else { return .normal }
            let remaining = expiresAt.timeIntervalSince(now)
            if remaining <= 0 { return .expired }
            if remaining < 86_400 { return .soon }
            return .normal
        }
    }

    struct ImportedApp: Codable, Identifiable, Equatable {
        let id: UUID
        var name: String
        var bundleID: String
        var version: String
        var importedAt: Date
        var ipaFileName: String
        var iconFileName: String?
    }

    private(set) var apps: [InstalledApp] = []
    private(set) var imported: [ImportedApp] = []
    @ObservationIgnored private var iconCache: [UUID: UIImage] = [:]
    @ObservationIgnored private var missingIcons: Set<UUID> = []

    private nonisolated static var rootFolder: URL {
        URL.applicationSupportDirectory.appending(path: "installed-apps", directoryHint: .isDirectory)
    }

    private nonisolated static var importedRootFolder: URL {
        URL.applicationSupportDirectory.appending(path: "imported-apps", directoryHint: .isDirectory)
    }

    private nonisolated static var stagingFolder: URL {
        rootFolder.appending(path: ".staging", directoryHint: .isDirectory)
    }

    private nonisolated static var indexURL: URL {
        rootFolder.appending(path: "index.json")
    }

    private nonisolated static var importedIndexURL: URL {
        importedRootFolder.appending(path: "index.json")
    }

    enum AutoCleanupPolicy: Int, CaseIterable, Identifiable {
        case never = -1
        case immediately = 0
        case days1 = 1
        case days3 = 3
        case days7 = 7
        case days14 = 14
        case days30 = 30
        case days60 = 60
        case days90 = 90

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .never: "Never"
            case .immediately: "After Install"
            case .days1: "1 Day"
            case .days3: "3 Days"
            case .days7: "7 Days"
            case .days14: "14 Days"
            case .days30: "30 Days"
            case .days60: "60 Days"
            case .days90: "90 Days"
            }
        }
    }

    static let autoCleanupKey = "library.autoCleanupDays"

    static var currentAutoCleanup: AutoCleanupPolicy {
        guard UserDefaults.standard.object(forKey: autoCleanupKey) != nil else { return .never }
        let raw = UserDefaults.standard.integer(forKey: autoCleanupKey)
        return AutoCleanupPolicy(rawValue: raw) ?? .never
    }

    init() {
        load()
        loadImported()
        applyAutoCleanup()
    }

    /// Removes leftover staging copies from installs that were cut short before finishing.
    nonisolated static func cleanupStaging() {
        try? FileManager.default.removeItem(at: stagingFolder)
    }

    /// Copies the original unsigned IPA into a private staging folder (CoW clone on APFS).
    nonisolated static func stageCopy(of source: URL) -> URL? {
        let files = FileManager.default
        let dir = stagingFolder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let target = dir.appending(path: "app.ipa")
        do {
            try ensureRootExcludedFromBackup()
            try files.createDirectory(at: dir, withIntermediateDirectories: true)
            try files.copyItem(at: source, to: target)
            return target
        } catch {
            try? files.removeItem(at: dir)
            return nil
        }
    }

    nonisolated static func discardStaged(_ url: URL?) {
        guard let url else { return }
        let dir = url.deletingLastPathComponent()
        guard dir.deletingLastPathComponent().path == stagingFolder.path else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    func ipaURL(for app: InstalledApp) -> URL {
        Self.rootFolder.appending(path: app.id.uuidString, directoryHint: .isDirectory)
            .appending(path: app.ipaFileName)
    }

    /// Returns a cached decoded icon image so scrolling and timer ticks never hit disk on the main thread.
    func iconImage(for app: InstalledApp) -> UIImage? {
        if let cached = iconCache[app.id] { return cached }
        if missingIcons.contains(app.id) { return nil }
        guard let iconFileName = app.iconFileName else {
            missingIcons.insert(app.id)
            return nil
        }
        let url = Self.rootFolder.appending(path: app.id.uuidString, directoryHint: .isDirectory)
            .appending(path: iconFileName)
        guard let data = try? Data(contentsOf: url),
              let image = UIImage(data: data) else {
            missingIcons.insert(app.id)
            return nil
        }
        iconCache[app.id] = image
        return image
    }

    func apps(for account: AccountStore.Account) -> [InstalledApp] {
        apps.filter { app in
            if app.accountID == account.id { return true }
            if app.accountID == nil, !account.keys.team.isEmpty, app.teamID == account.keys.team {
                return true
            }
            return false
        }
    }

    func dylibURLs(for app: InstalledApp) -> [URL] {
        guard let names = app.dylibFileNames, !names.isEmpty else { return [] }
        let dir = Self.rootFolder.appending(path: app.id.uuidString, directoryHint: .isDirectory)
            .appending(path: "dylibs", directoryHint: .isDirectory)
        return names.map { dir.appending(path: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func resolvedOptions(for app: InstalledApp) -> SigningOptions {
        var opts = app.options ?? SigningOptions(keepExtensions: app.keptExtensions)
        opts.keepExtensions = app.keptExtensions
        opts.dylibPaths = dylibURLs(for: app).map(\.path)
        return opts
    }

    /// Returns true when the app was signed with a free/personal Apple ID account.
    func isAppleID(_ app: InstalledApp, accountStore: AccountStore) -> Bool {
        if let accountID = app.accountID,
           let match = accountStore.accounts.first(where: { $0.id == accountID }) {
            return match.kind == .appleID
        }
        if let kind = app.accountKind {
            return kind == .appleID
        }
        return false
    }

    /// Saves or updates an installed app record after installation succeeds.
    func record(
        signed app: SignedApp,
        accountID: UUID?,
        accountLabel: String,
        accountKind: AccountStore.Kind? = nil,
        teamID: String,
        stagedIPA: URL?,
        existingID: UUID?,
        options: SigningOptions? = nil
    ) {
        let files = FileManager.default
        let targetIndex = existingID.flatMap { id in apps.firstIndex(where: { $0.id == id }) }
            ?? apps.firstIndex(where: { $0.bundleID == app.bundleID })

        let recordID = targetIndex.map { apps[$0].id } ?? UUID()
        let appDir = Self.rootFolder.appending(path: recordID.uuidString, directoryHint: .isDirectory)
        let destIPA = appDir.appending(path: "app.ipa")

        do {
            try Self.ensureRootExcludedFromBackup()
            try files.createDirectory(at: appDir, withIntermediateDirectories: true)

            if let stagedIPA, files.fileExists(atPath: stagedIPA.path) {
                if files.fileExists(atPath: destIPA.path) {
                    try files.removeItem(at: destIPA)
                }
                try files.moveItem(at: stagedIPA, to: destIPA)
                try? files.removeItem(at: stagedIPA.deletingLastPathComponent())
            } else if !files.fileExists(atPath: destIPA.path) {
                // Nothing to refresh later if the source IPA could not be retained.
                return
            }

            var iconName = targetIndex.flatMap { apps[$0].iconFileName }
            if let icon = app.icon, !icon.isEmpty {
                let iconURL = appDir.appending(path: "icon.png")
                if (try? icon.write(to: iconURL, options: .atomic)) != nil {
                    iconName = "icon.png"
                    if let decoded = UIImage(data: icon) {
                        iconCache[recordID] = decoded
                        missingIcons.remove(recordID)
                    } else {
                        iconCache.removeValue(forKey: recordID)
                    }
                }
            }

            var savedDylibNames = targetIndex.flatMap { apps[$0].dylibFileNames }
            if let options {
                let dylibsDir = appDir.appending(path: "dylibs", directoryHint: .isDirectory)
                if options.dylibPaths.isEmpty {
                    try? files.removeItem(at: dylibsDir)
                    savedDylibNames = nil
                } else {
                    try? files.createDirectory(at: dylibsDir, withIntermediateDirectories: true)
                    var names: [String] = []
                    for rawPath in options.dylibPaths {
                        let src = URL(fileURLWithPath: rawPath)
                        guard files.fileExists(atPath: src.path) else { continue }
                        let name = src.lastPathComponent
                        let dst = dylibsDir.appending(path: name)
                        if src.standardizedFileURL.path != dst.standardizedFileURL.path {
                            try? files.removeItem(at: dst)
                            try? files.copyItem(at: src, to: dst)
                        }
                        if files.fileExists(atPath: dst.path) {
                            names.append(name)
                        }
                    }
                    savedDylibNames = names.isEmpty ? nil : names
                }
            }

            let entry = InstalledApp(
                id: recordID,
                name: app.title,
                bundleID: app.bundleID,
                version: app.version,
                accountID: accountID,
                accountLabel: accountLabel,
                accountKind: accountKind ?? targetIndex.flatMap { apps[$0].accountKind },
                teamID: teamID,
                signedAt: .now,
                expiresAt: app.expiresAt,
                keptExtensions: app.keptExtensions,
                ipaFileName: "app.ipa",
                iconFileName: iconName,
                moreMemory: app.moreMemory,
                options: options?.strippingDylibPaths() ?? targetIndex.flatMap { apps[$0].options },
                dylibFileNames: savedDylibNames
            )

            if let targetIndex {
                apps[targetIndex] = entry
            } else {
                apps.append(entry)
            }
            apps.sort { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
            save()
        } catch {
            Self.discardStaged(stagedIPA)
        }
    }

    func importedIPAURL(for app: ImportedApp) -> URL {
        Self.importedRootFolder.appending(path: app.id.uuidString, directoryHint: .isDirectory)
            .appending(path: app.ipaFileName)
    }

    func importedIconImage(for app: ImportedApp) -> UIImage? {
        if let cached = iconCache[app.id] { return cached }
        if missingIcons.contains(app.id) { return nil }
        guard let iconFileName = app.iconFileName else {
            missingIcons.insert(app.id)
            return nil
        }
        let url = Self.importedRootFolder.appending(path: app.id.uuidString, directoryHint: .isDirectory)
            .appending(path: iconFileName)
        guard let data = try? Data(contentsOf: url),
              let image = UIImage(data: data) else {
            missingIcons.insert(app.id)
            return nil
        }
        iconCache[app.id] = image
        return image
    }

    /// Saves an unsigned IPA into the Imported library section (deduplicated by bundleID + version).
    @discardableResult
    func importIPA(from source: URL) async -> ImportedApp? {
        let copyResult = await Task.detached(priority: .userInitiated) { () -> (ImportedApp, UIImage?, URL)? in
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }

            let files = FileManager.default
            let id = UUID()
            let dir = Self.importedRootFolder.appending(path: id.uuidString, directoryHint: .isDirectory)
            let destIPA = dir.appending(path: "app.ipa")

            do {
                try Self.ensureExcludedFromBackup(Self.importedRootFolder)
                try files.createDirectory(at: dir, withIntermediateDirectories: true)
                try files.copyItem(at: source, to: destIPA)

                let preview = IPAPreview.read(from: destIPA)
                let name = preview?.title ?? source.deletingPathExtension().lastPathComponent
                let bundleID = preview?.bundleID ?? source.deletingPathExtension().lastPathComponent
                let version = preview?.version ?? "1.0"

                var iconName: String?
                if let icon = preview?.icon, let png = icon.pngData() {
                    let iconURL = dir.appending(path: "icon.png")
                    if (try? png.write(to: iconURL, options: .atomic)) != nil {
                        iconName = "icon.png"
                    }
                }

                let item = ImportedApp(
                    id: id,
                    name: name,
                    bundleID: bundleID,
                    version: version,
                    importedAt: .now,
                    ipaFileName: "app.ipa",
                    iconFileName: iconName
                )
                return (item, preview?.icon, dir)
            } catch {
                try? files.removeItem(at: dir)
                return nil
            }
        }.value

        guard let (item, icon, dir) = copyResult else { return nil }
        if let existingIdx = imported.firstIndex(where: { $0.bundleID == item.bundleID && $0.version == item.version }) {
            let old = imported[existingIdx]
            let oldDir = Self.importedRootFolder.appending(path: old.id.uuidString, directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: oldDir)
            iconCache.removeValue(forKey: old.id)
            missingIcons.remove(old.id)
            imported[existingIdx] = item
        } else {
            imported.insert(item, at: 0)
        }
        if let icon {
            iconCache[item.id] = icon
            missingIcons.remove(item.id)
        } else {
            _ = dir
            missingIcons.insert(item.id)
        }
        saveImported()
        return item
    }

    func removeImported(_ app: ImportedApp) {
        let dir = Self.importedRootFolder.appending(path: app.id.uuidString, directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: dir)
        iconCache.removeValue(forKey: app.id)
        missingIcons.remove(app.id)
        imported.removeAll { $0.id == app.id }
        saveImported()
    }

    /// Removes matching unsigned Imported IPA after a successful install when policy is "After Install".
    func cleanupAfterInstall(
        importedID: UUID? = nil,
        sourceURL: URL?,
        bundleID: String,
        originalBundleID: String? = nil
    ) {
        guard Self.currentAutoCleanup == .immediately else { return }
        let sourcePath = sourceURL?.resolvingSymlinksInPath().standardizedFileURL.path
        let matches = imported.filter { item in
            if let importedID, item.id == importedID { return true }
            let itemPath = importedIPAURL(for: item).resolvingSymlinksInPath().standardizedFileURL.path
            if let sourcePath, itemPath == sourcePath { return true }
            if let originalBundleID, !originalBundleID.isEmpty, item.bundleID == originalBundleID {
                return true
            }
            return item.bundleID == bundleID || bundleID.hasPrefix(item.bundleID + ".")
        }
        for item in matches {
            removeImported(item)
        }
    }

    /// Applies age-based cleanup for policies >= 1 day (1, 3, 7, 14, 30, 60, 90 days).
    @discardableResult
    func applyAutoCleanup(policy: AutoCleanupPolicy? = nil, now: Date = .now) -> Int {
        let policy = policy ?? Self.currentAutoCleanup
        guard policy.rawValue > 0 else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(policy.rawValue) * 86_400)
        var removed = 0

        let staleImported = imported.filter { $0.importedAt < cutoff }
        for item in staleImported {
            removeImported(item)
            removed += 1
        }

        let staleSigned = apps.filter { $0.signedAt < cutoff }
        for app in staleSigned {
            remove(app)
            removed += 1
        }
        return removed
    }

    /// Clears all stored unsigned Imported IPAs and saved Signed IPA copies.
    func clearAllStoredIPAs() {
        for item in imported {
            removeImported(item)
        }
        for app in apps {
            remove(app)
        }
    }

    /// Computes total disk usage of saved Imported + Signed app folders.
    func calculateStoredBytes() async -> Int64 {
        await Task.detached(priority: .utility) {
            let roots = [Self.rootFolder, Self.importedRootFolder]
            var total: Int64 = 0
            let files = FileManager.default
            for root in roots {
                guard let enumerator = files.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.fileSizeKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                while let url = enumerator.nextObject() as? URL {
                    if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        total += Int64(size)
                    }
                }
            }
            return total
        }.value
    }

    func remove(_ app: InstalledApp) {
        let appDir = Self.rootFolder.appending(path: app.id.uuidString, directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: appDir)
        iconCache.removeValue(forKey: app.id)
        missingIcons.remove(app.id)
        apps.removeAll { $0.id == app.id }
        save()
    }

    private func loadImported() {
        guard let data = try? Data(contentsOf: Self.importedIndexURL),
              let decoded = try? JSONDecoder().decode([ImportedApp].self, from: data) else {
            imported = []
            return
        }
        imported = decoded.filter { FileManager.default.fileExists(atPath: importedIPAURL(for: $0).path) }
    }

    private func saveImported() {
        do {
            try Self.ensureExcludedFromBackup(Self.importedRootFolder)
            let data = try JSONEncoder().encode(imported)
            try data.write(to: Self.importedIndexURL, options: .atomic)
        } catch {}
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.indexURL),
              let decoded = try? JSONDecoder().decode([InstalledApp].self, from: data) else {
            apps = []
            return
        }
        apps = decoded
            .filter { FileManager.default.fileExists(atPath: ipaURL(for: $0).path) }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    private func save() {
        do {
            try Self.ensureRootExcludedFromBackup()
            let data = try JSONEncoder().encode(apps)
            try data.write(to: Self.indexURL, options: .atomic)
        } catch {
            // Keep in-memory list intact even if disk write fails.
        }
    }

    private nonisolated static func ensureRootExcludedFromBackup() throws {
        try ensureExcludedFromBackup(rootFolder)
    }

    private nonisolated static func ensureExcludedFromBackup(_ folder: URL) throws {
        let files = FileManager.default
        if !files.fileExists(atPath: folder.path) {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
