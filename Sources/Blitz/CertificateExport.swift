import SwiftUI
import UIKit

/// Prepares certificate artifacts (`.p12` and optional `.mobileprovision`) for system sharing.
enum CertificateExporter {
    enum Kind {
        case p12
        case profile
        case bundle
    }

    struct ShareItem: Identifiable {
        let id = UUID()
        let urls: [URL]
        let directory: URL
    }

    static func canExportP12(_ keys: SigningKeys) -> Bool {
        !keys.p12.isEmpty && Data(base64Encoded: keys.p12) != nil
    }

    static func canExportProfile(_ keys: SigningKeys) -> Bool {
        guard let raw = keys.profile, !raw.isEmpty else { return false }
        return Data(base64Encoded: raw) != nil
    }

    static func canExportAny(_ keys: SigningKeys) -> Bool {
        canExportP12(keys) || canExportProfile(keys)
    }

    static func prepare(_ kind: Kind, for account: AccountStore.Account) throws -> ShareItem {
        let baseName = safeFileName(for: account)
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "cert-exports/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        do {
            var urls: [URL] = []

            if kind == .p12 || kind == .bundle {
                guard let data = Data(base64Encoded: account.keys.p12), !data.isEmpty else {
                    throw APIError(errorDescription: "This account does not contain a .p12 certificate.")
                }
                let url = dir.appending(path: "\(baseName).p12")
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                urls.append(url)
            }

            if kind == .profile || kind == .bundle {
                guard let raw = account.keys.profile,
                      let data = Data(base64Encoded: raw), !data.isEmpty else {
                    throw APIError(errorDescription: "This account does not store a .mobileprovision file.")
                }
                let url = dir.appending(path: "\(baseName).mobileprovision")
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                urls.append(url)
            }

            return ShareItem(urls: urls, directory: dir)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    static func cleanup(_ item: ShareItem) {
        try? FileManager.default.removeItem(at: item.directory)
    }

    private static func safeFileName(for account: AccountStore.Account) -> String {
        let raw = account.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = account.keys.team.isEmpty ? "certificate" : account.keys.team
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let parts = (raw.isEmpty ? fallback : raw).components(separatedBy: forbidden)
        let cleaned = parts
            .joined(separator: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ._"))
        if cleaned.isEmpty { return fallback }
        return String(cleaned.prefix(64))
    }
}

/// Reusable export menu actions shared by account context menus and detail rows.
struct AccountExportMenuItems: View {
    let account: AccountStore.Account
    let onExport: (CertificateExporter.Kind) -> Void
    let onCopyPassword: (String) -> Void

    private var hasP12: Bool { CertificateExporter.canExportP12(account.keys) }
    private var hasProfile: Bool { CertificateExporter.canExportProfile(account.keys) }

    var body: some View {
        if hasP12 && hasProfile {
            Button("Export Certificate & Profile", systemImage: "folder") {
                onExport(.bundle)
            }
        }
        if hasP12 {
            Button("Export .p12", systemImage: "square.and.arrow.up") {
                onExport(.p12)
            }
        }
        if hasProfile {
            Button("Export .mobileprovision", systemImage: "doc.badge.gearshape") {
                onExport(.profile)
            }
        }
        if hasP12 && !account.keys.p12_password.isEmpty {
            Button("Copy .p12 Password", systemImage: "doc.on.doc") {
                onCopyPassword(account.keys.p12_password)
            }
        }
    }
}

/// Wraps `UIActivityViewController` and removes temporary exported files once sharing finishes.
struct ActivityShareSheet: UIViewControllerRepresentable {
    let item: CertificateExporter.ShareItem

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: item.urls, applicationActivities: nil)
        let target = item
        controller.completionWithItemsHandler = { _, _, _, _ in
            CertificateExporter.cleanup(target)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
