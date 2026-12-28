import CZsign
import Security
import SwiftUI

/// What signing setup collects, and the steps that use it. Shared by the first-launch setup
/// and Settings, so both behave the same.
@MainActor @Observable
final class SetupModel {
    enum Mode: String, CaseIterable, Identifiable {
        case imported = ".p12"
        case appleID = "Apple ID"
        case apiKey = "API Key"
        var id: String { rawValue }
    }

    var mode: Mode = .imported

    // Imported .p12 + .mobileprovision
    var p12Data: Data?
    var p12Name = ""
    var p12Password = ""
    var profileData: Data?
    var profileName = ""
    var certName = ""

    // Apple ID (local on-device ADI/Anisette via apple-auth)
    var appleEmail = ""
    var applePassword = ""
    private(set) var appleStatus: String?
    var needsTwoFactor = false
    var twoFactorCode = ""
    var needsPhoneSelection = false
    private(set) var phoneOptions: [LocalAuthPhone] = []
    @ObservationIgnored private var twoFactorContinuation: CheckedContinuation<String?, Never>?
    @ObservationIgnored private var phoneContinuation: CheckedContinuation<Int64?, Never>?

    // App Store Connect API Key
    var issuer = UserDefaults.standard.string(forKey: "setup.issuer") ?? "" {
        didSet { UserDefaults.standard.set(issuer, forKey: "setup.issuer"); verified = false }
    }
    var keyID = UserDefaults.standard.string(forKey: "setup.keyID") ?? "" {
        didSet { UserDefaults.standard.set(keyID, forKey: "setup.keyID"); verified = false }
    }
    var udid = UserDefaults.standard.string(forKey: "setup.udid") ?? "" {
        didSet { UserDefaults.standard.set(udid, forKey: "setup.udid") }
    }
    /// The .p8 contents. Kept in memory only until setup saves it to the Keychain.
    var p8 = "" { didSet { verified = false } }
    var p8Name = ""
    private(set) var devices: [(name: String, udid: String)] = []
    /// Apple accepted the key.
    private(set) var verified = false
    private(set) var busy = false
    var error: String?
    var errorDetails: String?

    var hasImportedCert: Bool { p12Data != nil && profileData != nil }
    var hasAppleID: Bool { !appleEmail.trimmed.isEmpty && !applePassword.isEmpty }
    var hasAPIKey: Bool { !issuer.trimmed.isEmpty && !keyID.trimmed.isEmpty && !p8.isEmpty }
    var hasUDID: Bool { udid.trimmed.count >= 24 }

    func submitTwoFactorCode() {
        let code = twoFactorCode.trimmed
        twoFactorCode = ""
        needsTwoFactor = false
        twoFactorContinuation?.resume(returning: code.isEmpty ? nil : code)
        twoFactorContinuation = nil
    }

    func cancelTwoFactor() {
        twoFactorCode = ""
        needsTwoFactor = false
        twoFactorContinuation?.resume(returning: nil)
        twoFactorContinuation = nil
    }

    func selectPhone(_ phone: LocalAuthPhone) {
        needsPhoneSelection = false
        phoneOptions = []
        phoneContinuation?.resume(returning: phone.id)
        phoneContinuation = nil
    }

    func cancelPhoneSelection() {
        needsPhoneSelection = false
        phoneOptions = []
        phoneContinuation?.resume(returning: nil)
        phoneContinuation = nil
    }

    private func promptTwoFactorCode() async -> String? {
        twoFactorCode = ""
        needsTwoFactor = true
        return await withCheckedContinuation { continuation in
            twoFactorContinuation = continuation
        }
    }

    private func promptPhoneSelection(_ phones: [LocalAuthPhone]) async -> Int64? {
        phoneOptions = phones
        needsPhoneSelection = true
        return await withCheckedContinuation { continuation in
            phoneContinuation = continuation
        }
    }

    /// Signs into an Apple ID (free or paid) via local on-device ADI/Anisette (`apple-auth`),
    /// supports trusted-device and SMS 2FA, reads UDID automatically over LocalDevVPN when paired,
    /// and reuses or creates a development certificate.
    func signInAppleID(localDev: LocalDevVPN? = nil) async -> SigningKeys? {
        var ready: SigningKeys?
        let stateID = UUID().uuidString
        let owner = self
        await run {
            appleStatus = "Authenticating with Apple…"
            defer { appleStatus = nil }
            let session: AppleIDSession
            do {
                session = try await AppleAuth.authenticate(
                    email: appleEmail.trimmed,
                    password: applePassword,
                    stateID: stateID,
                    requestCode: { await owner.promptTwoFactorCode() },
                    selectPhone: { phones in await owner.promptPhoneSelection(phones) }
                )
            } catch {
                AppleAuth.deleteState(for: stateID)
                throw error
            }

            let portal = ApplePortalAPI(session: session)
            appleStatus = "Loading developer team…"
            let teams: [ApplePortalAPI.Team]
            do {
                teams = try await portal.listTeams()
            } catch {
                AppleAuth.deleteState(for: stateID)
                throw error
            }
            guard let team = teams.first else {
                AppleAuth.deleteState(for: stateID)
                throw APIError(errorDescription: "No Apple Developer team found for this Apple ID.")
            }

            var targetUDID = udid.trimmed
            if targetUDID.isEmpty, let localDev, localDev.hasRPPairing {
                appleStatus = "Reading iPhone UDID…"
                if let detected = await localDev.readDeviceUDID() {
                    targetUDID = detected
                    udid = detected
                }
            }
            if targetUDID.isEmpty {
                appleStatus = "Checking devices…"
                let existingDevices = (try? await portal.listDevices(teamID: team.id)) ?? []
                if let first = existingDevices.first {
                    targetUDID = first.udid
                    udid = first.udid
                }
            } else {
                appleStatus = "Registering iPhone…"
                try? await portal.ensureDeviceRegistered(teamID: team.id, udid: targetUDID)
            }

            appleStatus = "Setting up signing certificate…"
            let identity = try await portal.ensureSigningIdentity(teamID: team.id)

            let keys = SigningKeys(
                key_id: "",
                issuer_id: "",
                p8: "",
                p12: identity.p12,
                p12_password: identity.p12_password,
                cert: identity.cert,
                team: identity.team,
                udid: targetUDID,
                name: session.email,
                profile: nil,
                apple_email: session.email,
                apple_adsid: session.adsid,
                apple_token: session.xcodeToken,
                anisette_url: nil,
                apple_state_id: session.stateID
            )
            try SigningKeys.stored.save(keys)
            applePassword = ""
            ready = keys
        }
        return ready
    }

    func readP12(_ result: Result<URL, Error>) {
        let url: URL
        switch result {
        case .success(let value): url = value
        case .failure(let failure):
            error = failure.localizedDescription
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            error = "Couldn't read that .p12 file."
            return
        }
        p12Data = data
        p12Name = url.lastPathComponent
        error = nil
    }

    func readProfile(_ result: Result<URL, Error>) {
        let url: URL
        switch result {
        case .success(let value): url = value
        case .failure(let failure):
            error = failure.localizedDescription
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), PropertyList.embedded(in: data) != nil else {
            error = "That isn't a valid .mobileprovision file."
            return
        }
        profileData = data
        profileName = url.lastPathComponent
        error = nil
    }

    /// Validates the imported .p12 + password + .mobileprovision and saves them to the Keychain.
    func importCertificate() -> SigningKeys? {
        error = nil
        guard let p12Data, let profileData else {
            error = "Choose both a .p12 certificate and a .mobileprovision file."
            return nil
        }
        var p12Team = [CChar](repeating: 0, count: 64)
        let status = p12Data.withUnsafeBytes { bytes in
            czsign_verify_p12(bytes.bindMemory(to: UInt8.self).baseAddress, p12Data.count,
                              p12Password, &p12Team, Int32(p12Team.count))
        }
        guard status == 0 else {
            error = status == 2
                ? "Wrong password for the .p12 file."
                : "That isn't a valid .p12 file."
            return nil
        }
        guard let plist = PropertyList.embedded(in: profileData) else {
            error = "That isn't a valid .mobileprovision file."
            return nil
        }
        let parsedTeam = String(decoding: p12Team.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let team = (plist["TeamIdentifier"] as? [String])?.first ?? parsedTeam
        let cert = (plist["DeveloperCertificates"] as? [Data])?.first?.base64EncodedString() ?? ""
        let label = certName.trimmed.isEmpty ? nil : certName.trimmed
        let keys = SigningKeys(
            key_id: "", issuer_id: "", p8: "",
            p12: p12Data.base64EncodedString(),
            p12_password: p12Password,
            cert: cert,
            team: team,
            udid: "",
            name: label,
            profile: profileData.base64EncodedString()
        )
        do {
            try SigningKeys.stored.save(keys)
            return keys
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func readKey(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            error = "Couldn't read that file."
            return
        }
        guard text.contains("BEGIN PRIVATE KEY") else {
            error = "That isn't a .p8 private key."
            return
        }
        p8 = text
        p8Name = url.lastPathComponent
        error = nil
        // Apple names the download AuthKey_<Key ID>.p8.
        let stem = url.deletingPathExtension().lastPathComponent
        if stem.hasPrefix("AuthKey_") { keyID = String(stem.dropFirst(8)) }
    }

    private var partial: SigningKeys {
        SigningKeys(key_id: keyID.trimmed, issuer_id: issuer.trimmed, p8: p8,
                    p12: "", p12_password: "", cert: "", team: "", udid: udid.trimmed)
    }

    @discardableResult
    private func run(_ work: () async throws -> Void) async -> Bool {
        busy = true
        error = nil
        errorDetails = nil
        defer { busy = false }
        do {
            try await work()
            return true
        } catch let detailed as AppleDetailedError {
            self.error = detailed.message
            self.errorDetails = detailed.rawResponse
            return false
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    /// Checks the key with Apple, and learns the account's devices on the way.
    @discardableResult
    func verify() async -> Bool {
        await run {
            do {
                devices = try await AppleAPI(keys: partial).devices()
            } catch {
                throw APIError(errorDescription: Self.explain(error))
            }
            verified = true
            // One iPhone on the account is almost certainly this one.
            if udid.isEmpty, devices.count == 1 { udid = devices[0].udid }
        }
    }

    private static func explain(_ error: Error) -> String {
        let text = error.localizedDescription
        if text.hasPrefix("Apple 401") { return "Apple didn't accept the key. Check the Issuer ID and Key ID match the .p8 file." }
        if text.hasPrefix("Apple 403") { return "That key can't manage certificates. Make a Team Key with the Admin role." }
        if text.contains("PEM") || text.contains("CryptoKit") { return "The .p8 file couldn't be read as a key." }
        return text
    }

    /// Makes or reuses this phone's certificate and saves everything to the Keychain.
    func finish() async -> SigningKeys? {
        var ready: SigningKeys?
        await run {
            // Reuse this phone's certificate if the account still has it.
            var identity = SigningIdentity.stored.load()
            if let saved = identity, try await !AppleAPI(keys: partial).hasCertificate(saved.cert) {
                identity = nil
            }
            if identity == nil {
                let made = try await newIdentity()
                try SigningIdentity.stored.save(made)
                identity = made
            }
            guard let identity else { return }
            let keys = SigningKeys(
                key_id: keyID.trimmed, issuer_id: issuer.trimmed, p8: p8,
                p12: identity.p12, p12_password: identity.p12_password,
                cert: identity.cert, team: identity.team, udid: udid.trimmed)
            try SigningKeys.stored.save(keys)
            ready = keys
        }
        return ready
    }

    private func newIdentity() async throws -> SigningIdentity {
        var keyPEM: UnsafeMutablePointer<CChar>?, csrPEM: UnsafeMutablePointer<CChar>?
        let made = czsign_make_csr(&keyPEM, &csrPEM)
        defer { free(keyPEM); free(csrPEM) }
        guard made == 0, let keyPEM, let csrPEM else {
            throw APIError(errorDescription: "Could not make a signing key.")
        }
        let certificate: Data
        do {
            certificate = try await AppleAPI(keys: partial).makeCertificate(csr: String(cString: csrPEM))
        } catch let failure as APIError where failure.errorDescription?.hasPrefix("Apple 409") == true {
            throw APIError(errorDescription: "Apple already has a development certificate made with an API key, and its private key isn't on this iPhone. Revoke it under Certificates below, then try again. Apps signed with it may stop opening.")
        }

        let password = UUID().uuidString
        var p12: UnsafeMutablePointer<UInt8>?
        var size = 0
        var team = [CChar](repeating: 0, count: 64)
        let packed = certificate.withUnsafeBytes { bytes in
            czsign_make_p12(keyPEM, bytes.bindMemory(to: UInt8.self).baseAddress, certificate.count,
                            password, &p12, &size, &team, Int32(team.count))
        }
        defer { free(p12) }
        guard packed == 0, let p12 else {
            throw APIError(errorDescription: "Apple's certificate didn't match the new key.")
        }
        return SigningIdentity(
            p12: Data(bytes: p12, count: size).base64EncodedString(), p12_password: password,
            cert: certificate.base64EncodedString(),
            team: String(decoding: team.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
