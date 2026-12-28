import CZsign
import Foundation
import UIKit

/// Per-app signing overrides inspired by Feather, persisted with installed apps for refresh.
struct SigningOptions: Codable, Equatable, Sendable {
    enum OrientationLock: String, Codable, CaseIterable, Identifiable, Sendable {
        case system = "Default"
        case portrait = "Portrait"
        case landscape = "Landscape"
        var id: String { rawValue }
    }

    var displayName = ""
    var bundleID = ""
    var version = ""
    var minOSVersion = ""
    var keepExtensions = UserDefaults.standard.bool(forKey: InstallQueue.keepExtensions)
    var fileSharing = false
    var documentBrowser = false
    var proMotion = false
    var gameMode = false
    var ipadFullscreen = false
    var removeWatchApp = false
    var removeSupportedDevices = false
    var orientationLock: OrientationLock = .system
    var weakInject = true
    var injectExtensions = false
    /// Absolute file paths to staged or persisted `.dylib` files.
    var dylibPaths: [String] = []

    var normalizedDisplayName: String { displayName.trimmed }
    var normalizedBundleID: String { bundleID.trimmed }
    var normalizedVersion: String { version.trimmed }
    var normalizedMinOS: String { minOSVersion.trimmed }

    /// Lightweight copy suitable for persisting inside `SignedAppsStore` (filenames resolved from app dir).
    func strippingDylibPaths() -> SigningOptions {
        var copy = self
        copy.dylibPaths = []
        return copy
    }
}

/// Metadata preview read straight from an IPA's `Info.plist` without unpacking it.
struct IPAPreview: Sendable {
    let title: String
    let bundleID: String
    let version: String
    let minOSVersion: String
    let extensionNames: [String]
    let icon: UIImage?

    static func read(from ipa: URL) -> IPAPreview? {
        let scoped = ipa.startAccessingSecurityScopedResource()
        defer { if scoped { ipa.stopAccessingSecurityScopedResource() } }

        var buffer: UnsafeMutableRawPointer?
        let length = czsign_read_app_file(ipa.path, "Info.plist", &buffer)
        guard length >= 0, let buffer else { return nil }
        let data = Data(bytesNoCopy: buffer, count: length, deallocator: .free)
        guard let info = PropertyList.dictionary(data),
              let bundleID = info["CFBundleIdentifier"] as? String else { return nil }

        let title = info["CFBundleDisplayName"] as? String
            ?? info["CFBundleName"] as? String
            ?? bundleID
        let version = info["CFBundleShortVersionString"] as? String
            ?? info["CFBundleVersion"] as? String
            ?? "1.0"
        let minOS = info["MinimumOSVersion"] as? String ?? ""

        var extBuf: UnsafeMutablePointer<CChar>?
        let extCount = czsign_list_extensions(ipa.path, &extBuf)
        defer { free(extBuf) }
        let extensions: [String] = (extCount > 0 && extBuf != nil)
            ? String(cString: extBuf!).split(separator: "\n").map {
                URL(filePath: String($0)).deletingPathExtension().lastPathComponent
            }
            : []

        let iconData = Signer.previewIcon(in: ipa, info: info)
        return IPAPreview(
            title: title,
            bundleID: bundleID,
            version: version,
            minOSVersion: minOS,
            extensionNames: extensions,
            icon: iconData.flatMap(UIImage.init(data:))
        )
    }
}
