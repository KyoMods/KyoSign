import Foundation
import SwiftUI

/// Checks GitHub Releases for KyoSign updates, downloads the latest IPA, re-signs it with the
/// current signing keys (keeping KyoSign's own bundle ID), and installs it over itself.
@MainActor @Observable
final class Updater {
    struct Release: Equatable {
        let tag: String
        let version: String
        let notes: String
        let ipaURL: URL
        let pageURL: URL?
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(Int)
        case signing(SigningStep)
        case installing
        case failed(String)

        var busy: Bool {
            switch self {
            case .checking, .downloading, .signing, .installing: true
            default: false
            }
        }
    }

    private static let repo = "KyoMods/KyoSign"
    private(set) var state = State.idle
    @ObservationIgnored private var activeSigned: SignedApp?
    @ObservationIgnored private var activeFile: URL?
    @ObservationIgnored private var downloadObservation: NSKeyValueObservation?
    @ObservationIgnored private let background = BackgroundTime()

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
    }

    func check() async {
        guard !state.busy else { return }
        state = .checking
        do {
            let url = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("KyoSign/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            if code == 404 {
                state = .upToDate
                return
            }
            if code == 403 {
                if http?.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
                    throw APIError(errorDescription: "GitHub API rate limit reached (403). Try again later.")
                }
                throw APIError(errorDescription: "GitHub denied access (403). Check the repo or try again later.")
            }
            guard (200..<300).contains(code) else {
                throw APIError(errorDescription: "GitHub returned error \(code).")
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else {
                throw APIError(errorDescription: "Invalid release response from GitHub.")
            }
            let version = Self.normalize(tag)
            guard Self.isNewer(version, than: Self.currentVersion) else {
                state = .upToDate
                return
            }
            let assets = json["assets"] as? [[String: Any]] ?? []
            guard let ipaAsset = assets.first(where: { ($0["name"] as? String)?.lowercased().hasSuffix(".ipa") == true }),
                  let downloadString = ipaAsset["browser_download_url"] as? String,
                  let ipaURL = URL(string: downloadString) else {
                throw APIError(errorDescription: "Release \(tag) has no .ipa asset.")
            }
            let pageURL = (json["html_url"] as? String).flatMap { URL(string: $0) }
            let notes = json["body"] as? String ?? ""
            state = .available(Release(tag: tag, version: version, notes: notes, ipaURL: ipaURL, pageURL: pageURL))
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func installUpdate(_ release: Release, keys: SigningKeys, installer: Installer) async {
        guard !state.busy else { return }
        background.begin()
        Installer.warmUp()
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
        }

        state = .downloading(0)
        do {
            let file = try await download(release.ipaURL)
            downloadObservation = nil
            activeFile = file
            state = .signing(.unpack)
            guard let signed = try await Signer.sign(
                file,
                keys: keys,
                allowSelfUpdate: true,
                keepExtensions: { _ in false },
                progress: { step in self.state = .signing(step) }
            ) else {
                releaseActive()
                state = .idle
                return
            }
            activeSigned = signed
            state = .installing
            installer.install(signed) { [weak self] in
                guard let self else { return }
                self.state = .idle
                self.releaseActive()
            }
        } catch {
            downloadObservation = nil
            releaseActive()
            state = .failed(error.localizedDescription)
        }
    }

    private func releaseActive() {
        activeSigned = nil
        if let activeFile {
            IncomingFile.release(activeFile)
            self.activeFile = nil
        }
        background.end()
    }

    private func download(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.downloadTask(with: url) { temp, response, failure in
                if let failure {
                    continuation.resume(throwing: failure)
                    return
                }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard let temp, (200..<300).contains(code) else {
                    continuation.resume(throwing: APIError(errorDescription: "Download failed (error \(code))."))
                    return
                }
                do {
                    let moved = try IncomingFile.move(temp, name: "KyoSign-update.ipa")
                    continuation.resume(returning: moved)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            var reported = -1
            downloadObservation = task.progress.observe(\.fractionCompleted) { progress, _ in
                guard progress.totalUnitCount > 0 else { return }
                let percent = Int(progress.fractionCompleted * 100)
                guard percent != reported else { return }
                reported = percent
                Task { @MainActor in
                    if case .downloading = self.state {
                        self.state = .downloading(percent)
                    }
                }
            }
            task.resume()
        }
    }

    private static func normalize(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
    }

    private static func isNewer(_ candidate: String, than current: String) -> Bool {
        candidate.compare(current, options: .numeric) == .orderedDescending
    }
}
