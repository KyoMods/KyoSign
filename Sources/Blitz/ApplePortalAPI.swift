import CZsign
import Foundation
import UIKit

/// Apple Developer Portal client (`developerservices2.apple.com/services/QH65B2/...`)
/// for free and paid Apple ID accounts authenticated via `AppleAuth` + Anisette v3.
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
        let serialNumber: String
        let certContent: Data
        let name: String
    }

    let adsid: String
    let xcodeToken: String
    let anisetteURL: String

    private static let base = "https://developerservices2.apple.com/services/QH65B2/"

    init(session: AppleIDSession) {
        self.adsid = session.adsid
        self.xcodeToken = session.xcodeToken
        self.anisetteURL = session.anisetteURL
    }

    init(keys: SigningKeys) throws {
        guard let adsid = keys.apple_adsid, !adsid.isEmpty,
              let token = keys.apple_token, !token.isEmpty else {
            throw APIError(errorDescription: "Apple ID session expired. Sign in again in Settings → Accounts.")
        }
        self.adsid = adsid
        self.xcodeToken = token
        self.anisetteURL = keys.anisette_url ?? AnisetteStore.presets[0].url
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
        _ = try await post("ios/addDevice.action", body: [
            "teamId": teamID,
            "deviceNumber": udid,
            "name": name,
        ])
    }

    // MARK: - Development Certificates

    func listDevelopmentCertificates(teamID: String) async throws -> [Certificate] {
        let resp = try await post("ios/listAllDevelopmentCerts.action", body: ["teamId": teamID])
        let raw = (resp["certificates"] as? [[String: Any]]) ?? []
        return raw.compactMap { dict in
            guard let serial = dict["serialNumber"] as? String,
                  let content = dict["certContent"] as? Data else { return nil }
            let name = (dict["name"] as? String) ?? "iOS Development"
            return Certificate(serialNumber: serial, certContent: content, name: name)
        }
    }

    func revokeDevelopmentCertificate(teamID: String, serialNumber: String) async throws {
        _ = try await post("ios/revokeDevelopmentCert.action", body: [
            "teamId": teamID,
            "serialNumber": serialNumber,
        ])
    }

    /// Creates a fresh CSR, submits it to Apple's Developer Portal, and packs a `.p12`.
    /// If Apple reports maximum certificates reached (code 7460), revokes the oldest dev cert and retries once.
    func createSigningIdentity(teamID: String) async throws -> SigningIdentity {
        var keyPEM: UnsafeMutablePointer<CChar>?
        var csrPEM: UnsafeMutablePointer<CChar>?
        let made = czsign_make_csr(&keyPEM, &csrPEM)
        defer { free(keyPEM); free(csrPEM) }
        guard made == 0, let keyPEM, let csrPEM else {
            throw APIError(errorDescription: "Could not generate signing key.")
        }
        let csrString = String(cString: csrPEM)

        let certDER: Data
        do {
            certDER = try await submitCSR(teamID: teamID, csrPEM: csrString)
        } catch let error as PortalError where error.code == 7460 {
            // Maximum number of development certificates reached — revoke one and retry.
            let existing = try await listDevelopmentCertificates(teamID: teamID)
            if let oldest = existing.first {
                try await revokeDevelopmentCertificate(teamID: teamID, serialNumber: oldest.serialNumber)
                certDER = try await submitCSR(teamID: teamID, csrPEM: csrString)
            } else {
                throw error
            }
        }

        let password = UUID().uuidString
        var p12Ptr: UnsafeMutablePointer<UInt8>?
        var p12Size = 0
        var parsedTeam = [CChar](repeating: 0, count: 64)
        let packed = certDER.withUnsafeBytes { bytes in
            czsign_make_p12(keyPEM, bytes.bindMemory(to: UInt8.self).baseAddress, certDER.count,
                            password, &p12Ptr, &p12Size, &parsedTeam, Int32(parsedTeam.count))
        }
        defer { free(p12Ptr) }
        guard packed == 0, let p12Ptr, p12Size > 0 else {
            throw APIError(errorDescription: "Failed to create signing .p12 from Apple's certificate.")
        }

        let team = String(decoding: parsedTeam.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return SigningIdentity(
            p12: Data(bytes: p12Ptr, count: p12Size).base64EncodedString(),
            p12_password: password,
            cert: certDER.base64EncodedString(),
            team: team.isEmpty ? teamID : team
        )
    }

    private func submitCSR(teamID: String, csrPEM: String) async throws -> Data {
        let machineID = UUID().uuidString.uppercased()
        let resp = try await post("ios/submitDevelopmentCSR.action", body: [
            "teamId": teamID,
            "csrContent": csrPEM,
            "machineId": machineID,
            "machineName": "KyoSign",
        ])

        if let certRequest = resp["certRequest"] as? [String: Any],
           let content = certRequest["certContent"] as? Data {
            return content
        }
        if let cert = resp["certificate"] as? [String: Any],
           let content = cert["certContent"] as? Data {
            return content
        }
        // Fallback: list certificates and take the newest one.
        let certs = try await listDevelopmentCertificates(teamID: teamID)
        if let latest = certs.last {
            return latest.certContent
        }
        throw APIError(errorDescription: "Apple did not return the new development certificate.")
    }

    // MARK: - App IDs & Provisioning Profiles

    func makeProfile(teamID: String, bundleID: String, udid: String) async throws -> Data {
        if !udid.isEmpty {
            try? await ensureDeviceRegistered(teamID: teamID, udid: udid)
        }
        let appIdID = try await ensureAppID(teamID: teamID, bundleID: bundleID)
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

    private func ensureAppID(teamID: String, bundleID: String) async throws -> String {
        let listResp = try await post("ios/listAppIds.action", body: ["teamId": teamID])
        let appIDs = (listResp["appIds"] as? [[String: Any]]) ?? []
        if let match = appIDs.first(where: { ($0["identifier"] as? String) == bundleID }),
           let appIdId = match["appIdId"] as? String {
            return appIdId
        }

        let cleanName = bundleID
            .replacingOccurrences(of: ".", with: " ")
            .filter { $0.isLetter || $0.isNumber || $0 == " " }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let addResp = try await post("ios/addAppId.action", body: [
            "teamId": teamID,
            "identifier": bundleID,
            "name": cleanName.isEmpty ? "KyoSign App" : String(cleanName.prefix(48)),
        ])
        if let appID = addResp["appId"] as? [String: Any],
           let appIdId = appID["appIdId"] as? String {
            return appIdId
        }
        throw APIError(errorDescription: "Could not register App ID \(bundleID).")
    }

    // MARK: - Transport

    private struct PortalError: LocalizedError {
        let code: Int
        let errorDescription: String?
    }

    private func post(_ action: String, body: [String: Any]) async throws -> [String: Any] {
        guard let url = URL(string: Self.base + action) else {
            throw APIError(errorDescription: "Invalid Apple Developer Portal endpoint.")
        }
        let anisette = try await AnisetteStore.fetchHeaders(from: anisetteURL)

        var payload = body
        payload["clientId"] = "XABBG36SBA"
        payload["protocolVersion"] = "QH65B2"
        payload["requestId"] = UUID().uuidString.uppercased()
        payload["userLocale"] = ["en_US"]

        let plistData = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = plistData
        request.timeoutInterval = 25
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Accept")
        request.setValue("Xcode", forHTTPHeaderField: "User-Agent")
        request.setValue("15.4 (15F31d)", forHTTPHeaderField: "X-Xcode-Version")
        request.setValue("com.apple.gs.xcode.auth", forHTTPHeaderField: "X-Apple-App-Info")
        request.setValue(xcodeToken, forHTTPHeaderField: "X-Apple-GS-Token")
        request.setValue(adsid, forHTTPHeaderField: "X-Apple-I-Identity-Id")
        for (key, value) in anisette {
            if key == "X-MMe-Client-Info" {
                request.setValue(value.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;"), forHTTPHeaderField: key)
            } else {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let rawBody = String(data: data, encoding: .utf8) ?? "<binary \(data.count) bytes>"
        let fullRaw = "HTTP \(httpCode) (\(action))\n\n\(rawBody)"
        guard (200..<300).contains(httpCode) else {
            throw AppleDetailedError(message: "Apple Developer Portal returned HTTP \(httpCode).", rawResponse: fullRaw)
        }
        guard let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            throw AppleDetailedError(message: "Unexpected response from Apple Developer Portal.", rawResponse: fullRaw)
        }

        if let resultCode = dict["resultCode"] as? Int, resultCode != 0 {
            let msg = (dict["userString"] as? String)
                ?? (dict["resultString"] as? String)
                ?? "Apple Developer Portal error (\(resultCode))."
            if resultCode == 1100 {
                throw AppleDetailedError(
                    message: "Apple ID session expired. Sign in again in Settings → Accounts.",
                    rawResponse: fullRaw
                )
            }
            if resultCode == 7460 {
                throw PortalError(code: resultCode, errorDescription: msg)
            }
            throw AppleDetailedError(message: msg, rawResponse: fullRaw)
        }
        return dict
    }
}
