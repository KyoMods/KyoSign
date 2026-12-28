import CZsign
import Foundation

/// Apple Developer Portal client (`developerservices2.apple.com/services/QH65B2/...`)
/// authenticated via fresh local `apple-auth` Developer Services headers.
struct ApplePortalAPI: Sendable {
    struct Team: Sendable {
        let id: String
        let name: String
    }

    struct Device: Sendable {
        let name: String
        let udid: String
    }

    struct Certificate: Sendable {
        let certificateID: String
        let serialNumber: String
        let platform: String
        let expirationDate: Date?
        let certContent: Data?
    }

    private struct SavedIdentity: Codable {
        let keyPEM: String
        let certBase64: String
        let p12Base64: String
        let p12Password: String
        let team: String
    }

    let stateID: String
    let email: String

    private static let base = "https://developerservices2.apple.com/services/QH65B2/"
    private static let clientID = "XABBG36SBA"
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config)
    }()

    init(session: AppleIDSession) {
        self.stateID = session.stateID
        self.email = session.email
    }

    init(keys: SigningKeys) throws {
        guard let stateID = keys.apple_state_id, !stateID.isEmpty,
              AppleAuth.hasLocalIdentity(stateID: stateID) else {
            throw APIError(errorDescription: "Sign in again in Settings → Signing & Accounts to activate on-device Anisette.")
        }
        self.stateID = stateID
        self.email = keys.apple_email ?? keys.displayName
    }

    // MARK: - Teams & Devices

    func listTeams() async throws -> [Team] {
        let resp = try await post("listTeams.action", body: [:])
        let raw = (resp["teams"] as? [[String: Any]]) ?? []
        return raw.compactMap { dict in
            guard let id = dict["teamId"] as? String, !id.isEmpty else { return nil }
            let name = (dict["name"] as? String) ?? id
            return Team(id: id, name: name)
        }
    }

    func listDevices(teamID: String) async throws -> [Device] {
        let resp = try await post("ios/listDevices.action", body: ["teamId": teamID])
        let raw = (resp["devices"] as? [[String: Any]]) ?? []
        return raw.compactMap { dict in
            guard let udid = dict["deviceNumber"] as? String, !udid.isEmpty else { return nil }
            let name = (dict["name"] as? String) ?? "iPhone"
            return Device(name: name, udid: udid)
        }
    }

    func ensureDeviceRegistered(teamID: String, udid: String, name: String = "iPhone") async throws {
        let existing = try await listDevices(teamID: teamID)
        if existing.contains(where: { $0.udid.caseInsensitiveCompare(udid) == .orderedSame }) {
            return
        }
        do {
            _ = try await post("ios/addDevice.action", body: [
                "teamId": teamID,
                "deviceNumber": udid,
                "name": name,
            ])
        } catch let error as PortalError where error.code == 35 {
            // Device already registered on this team.
            return
        }
    }

    // MARK: - Development Certificates

    func listDevelopmentCertificates(teamID: String) async throws -> [Certificate] {
        let resp = try await post("ios/listAllDevelopmentCerts.action", body: ["teamId": teamID])
        let raw = (resp["certificates"] as? [[String: Any]]) ?? []
        return raw.compactMap { dict in
            let content = dict["certContent"] as? Data
            let certID = (dict["certificateId"] as? String) ?? ""
            let serial = (dict["serialNumber"] as? String) ?? ""
            guard content != nil || !certID.isEmpty || !serial.isEmpty else { return nil }
            var platform = (dict["certificatePlatform"] as? String) ?? ""
            if platform.isEmpty, let type = dict["certificateType"] as? [String: Any] {
                platform = (type["platform"] as? String) ?? ""
            }
            let normalized = platform.lowercased()
            guard normalized.isEmpty || normalized == "ios" else { return nil }
            return Certificate(
                certificateID: certID,
                serialNumber: serial,
                platform: normalized,
                expirationDate: dict["expirationDate"] as? Date,
                certContent: content
            )
        }
    }

    func revokeDevelopmentCertificate(teamID: String, serialNumber: String) async throws {
        _ = try await post("ios/revokeDevelopmentCert.action", body: [
            "teamId": teamID,
            "serialNumber": serialNumber,
        ])
    }

    /// Reuses this account's existing development certificate when still active on Apple,
    /// otherwise submits a CSR (revoking oldest cert on 7460 limit, up to 5 attempts) and saves `.p12`.
    func ensureSigningIdentity(teamID: String) async throws -> SigningIdentity {
        let identityStore = KeychainItem<SavedIdentity>(account: "apple-id-identity.\(email.lowercased())")
        let existing = try await listDevelopmentCertificates(teamID: teamID)

        if let saved = identityStore.load(),
           let certData = Data(base64Encoded: saved.certBase64),
           existing.contains(where: { $0.certContent == certData }) {
            return SigningIdentity(
                p12: saved.p12Base64,
                p12_password: saved.p12Password,
                cert: saved.certBase64,
                team: saved.team.isEmpty ? teamID : saved.team
            )
        }

        var keyPEMPtr: UnsafeMutablePointer<CChar>?
        var csrPEMPtr: UnsafeMutablePointer<CChar>?
        let made = czsign_make_csr(&keyPEMPtr, &csrPEMPtr)
        defer { free(keyPEMPtr); free(csrPEMPtr) }
        guard made == 0, let keyPEMPtr, let csrPEMPtr else {
            throw APIError(errorDescription: "Could not generate signing key.")
        }
        let keyPEM = String(cString: keyPEMPtr)
        let csrPEM = String(cString: csrPEMPtr)
        let machineID = Self.persistentMachineID(for: email)

        let previousSerials = Set(existing.map(\.serialNumber))
        var revokedSerials = Set<String>()
        var issuedCert: Data?

        for _ in 0..<5 {
            do {
                issuedCert = try await submitCSRAndFetchCertificate(
                    teamID: teamID,
                    csrPEM: csrPEM,
                    machineID: machineID,
                    previousSerials: previousSerials
                )
                break
            } catch let error as PortalError where error.code == 7460 {
                let certs = try await listDevelopmentCertificates(teamID: teamID)
                let victim = certs
                    .filter { !$0.serialNumber.isEmpty && !revokedSerials.contains($0.serialNumber) }
                    .sorted { ($0.expirationDate ?? .distantFuture) < ($1.expirationDate ?? .distantFuture) }
                    .first
                guard let victim else {
                    throw APIError(errorDescription: "Apple's 2-certificate limit was reached and no old certificate could be revoked.")
                }
                revokedSerials.insert(victim.serialNumber)
                try await revokeDevelopmentCertificate(teamID: teamID, serialNumber: victim.serialNumber)
            }
        }

        guard let certDER = issuedCert else {
            throw APIError(errorDescription: "Apple did not issue a development certificate. Try again.")
        }

        let password = UUID().uuidString
        var p12Ptr: UnsafeMutablePointer<UInt8>?
        var p12Size = 0
        var parsedTeam = [CChar](repeating: 0, count: 64)
        let packed = certDER.withUnsafeBytes { bytes in
            czsign_make_p12(
                keyPEM,
                bytes.bindMemory(to: UInt8.self).baseAddress,
                certDER.count,
                password,
                &p12Ptr,
                &p12Size,
                &parsedTeam,
                Int32(parsedTeam.count)
            )
        }
        defer { free(p12Ptr) }
        guard packed == 0, let p12Ptr, p12Size > 0 else {
            throw APIError(errorDescription: "Failed to create signing .p12 from Apple's certificate.")
        }

        let team = String(decoding: parsedTeam.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let finalTeam = team.isEmpty ? teamID : team
        let p12Base64 = Data(bytes: p12Ptr, count: p12Size).base64EncodedString()
        let certBase64 = certDER.base64EncodedString()

        try? identityStore.save(SavedIdentity(
            keyPEM: keyPEM,
            certBase64: certBase64,
            p12Base64: p12Base64,
            p12Password: password,
            team: finalTeam
        ))

        return SigningIdentity(p12: p12Base64, p12_password: password, cert: certBase64, team: finalTeam)
    }

    private func submitCSRAndFetchCertificate(
        teamID: String,
        csrPEM: String,
        machineID: String,
        previousSerials: Set<String>
    ) async throws -> Data {
        let resp = try await post("ios/submitDevelopmentCSR.action", body: [
            "teamId": teamID,
            "csrContent": csrPEM,
            "machineId": machineID,
            "machineName": "KyoSign",
        ])

        if let certRequest = resp["certRequest"] as? [String: Any],
           let content = certRequest["certContent"] as? Data, !content.isEmpty {
            return content
        }
        if let cert = resp["certificate"] as? [String: Any],
           let content = cert["certContent"] as? Data, !content.isEmpty {
            return content
        }

        let requestID = ((resp["certRequest"] as? [String: Any])?["certRequestId"] as? String) ?? ""
        for attempt in 0..<4 {
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(1500))
            }
            let certs = try await listDevelopmentCertificates(teamID: teamID)
            if !requestID.isEmpty,
               let match = certs.first(where: { $0.certificateID == requestID && $0.certContent != nil }),
               let content = match.certContent {
                return content
            }
            if let fresh = certs.first(where: { !previousSerials.contains($0.serialNumber) && $0.certContent != nil }),
               let content = fresh.certContent {
                return content
            }
        }
        throw APIError(errorDescription: "Apple did not return the new development certificate.")
    }

    // MARK: - App IDs & Provisioning Profiles

    func makeProfile(teamID: String, bundleID: String, appName: String, udid: String) async throws -> Data {
        if !udid.isEmpty {
            try await ensureDeviceRegistered(teamID: teamID, udid: udid)
        }
        let appIdID = try await ensureAppID(teamID: teamID, bundleID: bundleID, name: appName)
        let resp = try await post("ios/downloadTeamProvisioningProfile.action", body: [
            "teamId": teamID,
            "appIdId": appIdID,
        ])
        guard let profileDict = resp["provisioningProfile"] as? [String: Any],
              let encoded = profileDict["encodedProfile"] as? Data, !encoded.isEmpty else {
            throw APIError(errorDescription: "Apple did not return a provisioning profile for \(bundleID).")
        }
        return encoded
    }

    private func ensureAppID(teamID: String, bundleID: String, name: String) async throws -> String {
        if let match = try await findAppID(teamID: teamID, bundleID: bundleID) {
            return match
        }
        let normalizedName = Self.normalizeAppName(name, fallback: bundleID)
        do {
            let addResp = try await post("ios/addAppId.action", body: [
                "teamId": teamID,
                "identifier": bundleID,
                "name": normalizedName,
            ])
            if let appID = addResp["appId"] as? [String: Any],
               let appIdId = appID["appIdId"] as? String {
                return appIdId
            }
        } catch let error as PortalError where error.code == 35 {
            if let existing = try await findAppID(teamID: teamID, bundleID: bundleID) {
                return existing
            }
        }
        throw APIError(errorDescription: "Could not register App ID \(bundleID).")
    }

    private func findAppID(teamID: String, bundleID: String) async throws -> String? {
        let listResp = try await post("ios/listAppIds.action", body: ["teamId": teamID])
        let appIDs = (listResp["appIds"] as? [[String: Any]]) ?? []
        return appIDs.first(where: { ($0["identifier"] as? String) == bundleID })?["appIdId"] as? String
    }

    private static func normalizeAppName(_ raw: String, fallback: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .-_")
        var cleaned = String(raw.map { allowed.contains($0) ? $0 : " " })
            .split(separator: " ")
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { cleaned = fallback }
        if cleaned.count > 48 { cleaned = String(cleaned.prefix(48)) }
        return cleaned.isEmpty ? "KyoSign App" : cleaned
    }

    private static func persistentMachineID(for email: String) -> String {
        let key = "apple.machineID.\(email.lowercased())"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty {
            return saved
        }
        let generated = UUID().uuidString.uppercased()
        UserDefaults.standard.set(generated, forKey: key)
        return generated
    }

    // MARK: - Transport

    private struct PortalError: LocalizedError {
        let code: Int
        let errorDescription: String?
    }

    private func post(_ action: String, body: [String: Any], retried: Bool = false) async throws -> [String: Any] {
        guard let url = URL(string: "\(Self.base)\(action)?clientId=\(Self.clientID)") else {
            throw APIError(errorDescription: "Invalid Apple Developer Portal endpoint.")
        }
        let headers = try await AppleAuth.developerHeaders(stateID: stateID, forceRefresh: retried)

        var payload = body
        payload["clientId"] = Self.clientID
        payload["protocolVersion"] = "QH65B2"
        payload["requestId"] = UUID().uuidString.uppercased()
        payload["userLocale"] = ["en_US"]

        let plistData = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = plistData
        request.timeoutInterval = 45
        for (key, value) in headers {
            let lower = key.lowercased()
            if lower == "content-type" || lower == "accept" { continue }
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Accept")

        let (data, response) = try await Self.session.data(for: request)
        let httpResponse = response as? HTTPURLResponse
        let httpCode = httpResponse?.statusCode ?? 0
        let rawBody = String(data: data, encoding: .utf8) ?? "<binary \(data.count) bytes>"
        let fullRaw: String
        if (200..<300).contains(httpCode) {
            fullRaw = "HTTP \(httpCode) (\(action))\n\n\(rawBody)"
        } else {
            let reqHeaders = (request.allHTTPHeaderFields ?? [:])
                .sorted { $0.key.lowercased() < $1.key.lowercased() }
                .map { key, value in
                    let lower = key.lowercased()
                    let sensitive = lower == "x-apple-gs-token"
                        || lower == "x-apple-i-md"
                        || lower == "x-apple-i-md-m"
                        || lower == "x-apple-i-md-lu"
                        || lower == "x-mme-device-id"
                        || lower == "x-apple-i-identity-id"
                        || lower == "x-apple-i-srl-no"
                    return "\(key): \(sensitive ? "<len \(value.count)>" : value)"
                }
                .joined(separator: "\n")
            let respHeaders = (httpResponse?.allHeaderFields ?? [:])
                .map { "\($0.key): \($0.value)" }
                .sorted { $0.lowercased() < $1.lowercased() }
                .joined(separator: "\n")
            fullRaw = """
            HTTP \(httpCode) (\(action))
            URL: \(url.absoluteString)
            BodyBytes: \(plistData.count)

            [Sent Headers]
            \(reqHeaders)

            [Response Headers]
            \(respHeaders)

            [Body]
            \(rawBody)
            """
        }

        guard (200..<300).contains(httpCode) else {
            if httpCode == 401 || httpCode == 403 {
                if !retried {
                    await AppleAuth.invalidateDeveloperSession(stateID: stateID)
                    return try await post(action, body: body, retried: true)
                }
                throw AppleDetailedError(
                    message: "Apple rejected the session (HTTP \(httpCode)). Sign in again in Settings → Signing & Accounts.",
                    rawResponse: fullRaw
                )
            }
            throw AppleDetailedError(
                message: "Apple Developer Portal returned HTTP \(httpCode).",
                rawResponse: fullRaw
            )
        }
        guard let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            throw AppleDetailedError(
                message: "Unexpected response from Apple Developer Portal.",
                rawResponse: fullRaw
            )
        }

        let resultCode = (dict["resultCode"] as? NSNumber)?.intValue ?? 0
        if resultCode != 0 {
            let userString = (dict["userString"] as? String) ?? ""
            let resultString = (dict["resultString"] as? String) ?? ""
            let msg = !userString.isEmpty ? userString : (!resultString.isEmpty ? resultString : "Apple Developer Portal error (\(resultCode)).")
            if resultCode == 1100 {
                if !retried {
                    await AppleAuth.invalidateDeveloperSession(stateID: stateID)
                    return try await post(action, body: body, retried: true)
                }
                throw AppleDetailedError(
                    message: "Apple ID session expired. Sign in again in Settings → Signing & Accounts.",
                    rawResponse: fullRaw
                )
            }
            if resultCode == 7460 || resultCode == 35 {
                throw PortalError(code: resultCode, errorDescription: msg)
            }
            throw AppleDetailedError(message: msg, rawResponse: fullRaw)
        }
        return dict
    }
}
