import Foundation

/// Error carrying both a concise user-facing message and optional raw Apple response details.
struct AppleDetailedError: LocalizedError {
    let message: String
    let rawResponse: String
    var errorDescription: String? { message }
}

/// Authenticated Apple ID session backed by a per-account local `apple-auth` state directory.
struct AppleIDSession: Sendable {
    let email: String
    let adsid: String
    let xcodeToken: String
    let stateID: String
    let expiresAtMilliseconds: Int64
}

/// High-level Apple ID authenticator powered by local on-device ADI/Anisette (`apple-auth`).
/// Zero external Anisette servers required.
enum AppleAuth {
    private static let coordinator = DeveloperSessionCoordinator()

    private actor DeveloperSessionCoordinator {
        private var cache: [String: LocalAuthDeveloperSession] = [:]
        private var inFlight: [String: Task<[String: String], Error>] = [:]

        private static func store(for stateID: String) -> KeychainItem<LocalAuthDeveloperSession> {
            KeychainItem<LocalAuthDeveloperSession>(account: "apple-dev-session.\(stateID)")
        }

        func save(_ session: LocalAuthDeveloperSession, for stateID: String) {
            cache[stateID] = session
            try? Self.store(for: stateID).save(session)
        }

        func invalidate(stateID: String) {
            cache.removeValue(forKey: stateID)
            Self.store(for: stateID).delete()
        }

        func headers(stateID: String, forceRefresh: Bool) async throws -> [String: String] {
            if forceRefresh {
                invalidate(stateID: stateID)
            }
            if let existing = inFlight[stateID], !forceRefresh {
                return try await existing.value
            }
            let dir = AppleAuth.accountDirectory(for: stateID)
            let cachedSession: LocalAuthDeveloperSession? = {
                if forceRefresh { return nil }
                if let mem = cache[stateID], !mem.isExpired { return mem }
                if let disk = Self.store(for: stateID).load(), !disk.isExpired {
                    cache[stateID] = disk
                    return disk
                }
                return nil
            }()

            let task = Task<[String: String], Error> {
                let device = try LocalAuthDevice.open(directory: dir)
                do {
                    let devSession: LocalAuthDeveloperSession
                    if let cachedSession {
                        devSession = cachedSession
                    } else {
                        guard let account = try await device.loadSession() else {
                            await device.close()
                            throw APIError(errorDescription: "Apple ID session expired. Sign in again in Settings → Signing & Accounts.")
                        }
                        let minted = try await device.developerSession(account: account)
                        self.save(minted, for: stateID)
                        devSession = minted
                    }
                    let result = try await device.developerHeaders(session: devSession)
                    await device.close()
                    return result
                } catch {
                    await device.close()
                    throw AppleAuth.friendlyError(error)
                }
            }
            inFlight[stateID] = task
            defer {
                if inFlight[stateID] == task {
                    inFlight[stateID] = nil
                }
            }
            return try await task.value
        }
    }

    private static var rootDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "apple-auth", directoryHint: .isDirectory)
    }

    static func accountDirectory(for stateID: String) -> URL {
        rootDirectory.appending(path: stateID, directoryHint: .isDirectory)
    }

    /// Removes the local ADI/Anisette identity and saved session for an account.
    static func deleteState(for stateID: String) {
        let dir = accountDirectory(for: stateID)
        try? FileManager.default.removeItem(at: dir)
        KeychainItem<LocalAuthDeveloperSession>(account: "apple-dev-session.\(stateID)").delete()
        Task { await coordinator.invalidate(stateID: stateID) }
    }

    static func invalidateDeveloperSession(stateID: String) async {
        await coordinator.invalidate(stateID: stateID)
    }

    /// Checks whether a saved local `apple-auth` identity exists on disk.
    static func hasLocalIdentity(stateID: String) -> Bool {
        let identity = accountDirectory(for: stateID).appending(path: "identity.json")
        return FileManager.default.fileExists(atPath: identity.path)
    }

    /// Authenticates an Apple ID using local on-device Anisette (no external server).
    /// Automatically resets the account's local ADI once and retries if Apple rejects it with `-80045` / `-80046`.
    static func authenticate(
        email: String,
        password: String,
        stateID: String = UUID().uuidString,
        requestCode: @escaping @Sendable () async -> String?,
        selectPhone: (@Sendable ([LocalAuthPhone]) async -> Int64?)? = nil
    ) async throws -> AppleIDSession {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedEmail.isEmpty, !password.isEmpty else {
            throw APIError(errorDescription: "Enter your Apple ID and password.")
        }

        let selectHandler: (@Sendable ([LocalAuthPhone]) async throws -> Int64)?
        if let selectPhone {
            selectHandler = { phones in
                guard let chosen = await selectPhone(phones) else {
                    throw LocalAuthError("SMS verification cancelled.")
                }
                return chosen
            }
        } else {
            selectHandler = nil
        }

        let verification = LocalAuthVerification(
            method: .automatic,
            selectPhone: selectHandler,
            code: {
                guard let code = await requestCode()?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !code.isEmpty else {
                    throw LocalAuthError("Two-factor authentication cancelled.")
                }
                return code
            }
        )

        do {
            return try await performLogin(
                email: normalizedEmail,
                password: password,
                stateID: stateID,
                verification: verification
            )
        } catch {
            if isAnisetteRejection(error) {
                deleteState(for: stateID)
                do {
                    return try await performLogin(
                        email: normalizedEmail,
                        password: password,
                        stateID: stateID,
                        verification: verification
                    )
                } catch let retryError {
                    let mapped = friendlyError(retryError)
                    throw AppleDetailedError(
                        message: mapped.localizedDescription,
                        rawResponse: "Apple rejected local Anisette (-80045/-80046), reset and retried once.\n\n\(retryError.localizedDescription)"
                    )
                }
            }
            if error is AppleDetailedError {
                throw error
            }
            let mapped = friendlyError(error)
            if mapped is AppleDetailedError {
                throw mapped
            }
            throw AppleDetailedError(
                message: mapped.localizedDescription,
                rawResponse: formatError(error)
            )
        }
    }

    /// Opens an existing saved Apple ID account directory and returns fresh Developer Services headers,
    /// caching the Xcode developer token until expiry and serializing access per `stateID`.
    static func developerHeaders(stateID: String, forceRefresh: Bool = false) async throws -> [String: String] {
        try await coordinator.headers(stateID: stateID, forceRefresh: forceRefresh)
    }

    private static func performLogin(
        email: String,
        password: String,
        stateID: String,
        verification: LocalAuthVerification
    ) async throws -> AppleIDSession {
        deleteState(for: stateID)
        let dir = accountDirectory(for: stateID)
        let device = try LocalAuthDevice(directory: dir, forceNewMac: true)
        do {
            let account = try await device.login(email: email, password: password, verification: verification)
            let devSession = try await device.developerSession(account: account)
            await coordinator.save(devSession, for: stateID)
            await device.close()
            return AppleIDSession(
                email: email,
                adsid: account.accountID,
                xcodeToken: devSession.token,
                stateID: stateID,
                expiresAtMilliseconds: devSession.expiresAtMilliseconds
            )
        } catch {
            await device.close()
            throw error
        }
    }

    private static func friendlyError(_ error: Error) -> Error {
        if error is AppleDetailedError { return error }
        let text = error.localizedDescription
        if text.contains("-22411") {
            return AppleDetailedError(
                message: "Apple rejected the developer token (-22411). Re-sign in under Settings → Signing & Accounts, or accept any pending terms at developer.apple.com.",
                rawResponse: formatError(error)
            )
        }
        return error
    }

    private static func isAnisetteRejection(_ error: Error) -> Bool {
        if let local = error as? LocalAuthError, local.code == -80045 || local.code == -80046 {
            return true
        }
        let text = error.localizedDescription
        return text.contains("-80045") || text.contains("-80046")
    }

    private static func formatError(_ error: Error) -> String {
        if let local = error as? LocalAuthError {
            return "LocalAuthError (code \(local.code))\n\n\(local.message)"
        }
        return String(describing: error)
    }
}
