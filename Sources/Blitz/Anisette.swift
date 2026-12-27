import CryptoKit
import Foundation
import SwiftUI

/// Fresh Anisette headers + matching `akd` User-Agent for Apple GSA / Developer Portal.
struct AnisetteBundle: Sendable {
    let headers: [String: String]
    let userAgent: String
}

/// Manages Anisette v3 server selection and per-device `adi.pb` provisioning (like SideStore / xtool).
@MainActor @Observable
final class AnisetteStore {
    struct Preset: Identifiable, Equatable {
        let name: String
        let url: String
        var id: String { url }
    }

    nonisolated static let presets: [Preset] = [
        Preset(name: "jkcoxson (macOS — Recommended)", url: "https://mac-ani.jkcoxson.com"),
        Preset(name: "SideStore Official", url: "https://ani.sidestore.io"),
        Preset(name: "SideStore (.xyz)", url: "https://ani.846969.xyz"),
    ]

    private static let urlKey = "anisette.serverURL"

    var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: Self.urlKey) }
    }

    var isProvisioned: Bool {
        AnisetteV3.storedState()?.serverURL == serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init() {
        serverURL = UserDefaults.standard.string(forKey: Self.urlKey) ?? Self.presets[0].url
    }

    func resetProvisioning() {
        AnisetteV3.reset()
    }

    /// Fetches fresh per-device Anisette v3 headers (auto-provisioning `adi.pb` if needed).
    nonisolated static func fetchBundle(from baseURL: String) async throws -> AnisetteBundle {
        try await AnisetteV3.fetchBundle(from: baseURL)
    }

    /// Convenience wrapper returning just the header dictionary.
    nonisolated static func fetchHeaders(from baseURL: String) async throws -> [String: String] {
        try await AnisetteV3.fetchBundle(from: baseURL).headers
    }
}

// MARK: - Anisette v3 Client (Omnisette v3 WebSocket provisioning + POST /v3/get_headers)

private enum AnisetteV3 {
    struct State: Codable {
        let serverURL: String
        let userID: UUID
        let adiPb: Data
        let routingInfo: UInt64
    }

    private struct ClientInfoResponse: Decodable {
        let client_info: String
        let user_agent: String
    }

    private struct GetHeadersRequest: Encodable {
        let identifier: Data
        let adi_pb: Data
    }

    private struct GetHeadersResponse: Decodable {
        let machineID: Data
        let otp: Data
        let rinfo: String?

        private enum CodingKeys: String, CodingKey {
            case machineID = "X-Apple-I-MD-M"
            case otp = "X-Apple-I-MD"
            case rinfo = "X-Apple-I-MD-RINFO"
        }
    }

    private static let stateStore = KeychainItem<State>(account: "anisette-v3-state")
    private static let lookupURL = URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup")!

    static func storedState() -> State? {
        stateStore.load()
    }

    static func reset() {
        stateStore.delete()
    }

    static func fetchBundle(from rawBaseURL: String) async throws -> AnisetteBundle {
        let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let baseURL = URL(string: trimmed) else {
            throw APIError(errorDescription: "Invalid Anisette server URL.")
        }

        // Try v3 client_info first. If 404, fall back to legacy v1 GET /.
        guard let clientInfo = try await fetchClientInfo(baseURL: baseURL) else {
            return try await fetchLegacyV1(url: baseURL)
        }

        let sanitizedClientInfo = clientInfo.client_info.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;")
        let userAgent = clientInfo.user_agent

        var state = stateStore.load()
        if state?.serverURL != trimmed {
            state = try await provision(
                baseURL: baseURL,
                serverKey: trimmed,
                clientInfo: sanitizedClientInfo,
                userAgent: userAgent
            )
            if let state { try? stateStore.save(state) }
        }
        guard let state else {
            throw APIError(errorDescription: "Failed to provision Anisette v3 state.")
        }

        // Request OTP headers using our provisioned adi.pb; if server rejects it, re-provision once.
        let otp: GetHeadersResponse
        do {
            otp = try await requestOTP(baseURL: baseURL, state: state)
        } catch {
            reset()
            let fresh = try await provision(
                baseURL: baseURL,
                serverKey: trimmed,
                clientInfo: sanitizedClientInfo,
                userAgent: userAgent
            )
            try? stateStore.save(fresh)
            otp = try await requestOTP(baseURL: baseURL, state: fresh)
            return buildBundle(state: fresh, otp: otp, clientInfo: sanitizedClientInfo, userAgent: userAgent)
        }

        return buildBundle(state: state, otp: otp, clientInfo: sanitizedClientInfo, userAgent: userAgent)
    }

    private static func buildBundle(
        state: State,
        otp: GetHeadersResponse,
        clientInfo: String,
        userAgent: String
    ) -> AnisetteBundle {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        fmt.timeZone = TimeZone(secondsFromGMT: 0)

        let localUserID = SHA256.hash(data: Data(state.userID.uuidString.utf8))
            .map { String(format: "%02X", $0) }
            .joined()
        let rinfo = otp.rinfo ?? String(state.routingInfo)

        let headers: [String: String] = [
            "X-Apple-I-MD": otp.otp.base64EncodedString(),
            "X-Apple-I-MD-M": otp.machineID.base64EncodedString(),
            "X-Apple-I-MD-RINFO": rinfo,
            "X-Apple-I-MD-LU": localUserID,
            "X-Mme-Device-Id": state.userID.uuidString,
            "X-MMe-Client-Info": clientInfo,
            "X-Apple-Client-App-Name": "Xcode",
            "X-Apple-I-SRL-NO": "C02000000000",
            "X-Apple-I-Client-Time": fmt.string(from: Date()),
            "X-Apple-I-TimeZone": TimeZone.current.abbreviation() ?? "GMT",
            "X-Apple-Locale": "en_US",
        ]
        return AnisetteBundle(headers: headers, userAgent: userAgent)
    }

    private static func fetchClientInfo(baseURL: URL) async throws -> ClientInfoResponse? {
        var req = URLRequest(url: baseURL.appending(path: "v3/client_info"), cachePolicy: .reloadIgnoringLocalCacheData)
        req.timeoutInterval = 15
        req.setValue("KyoSign/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard (200..<300).contains(code) else {
            throw APIError(errorDescription: "Anisette v3 client_info returned HTTP \(code).")
        }
        return try JSONDecoder().decode(ClientInfoResponse.self, from: data)
    }

    private static func requestOTP(baseURL: URL, state: State) async throws -> GetHeadersResponse {
        var req = URLRequest(url: baseURL.appending(path: "v3/get_headers"), cachePolicy: .reloadIgnoringLocalCacheData)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("KyoSign/1.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONEncoder().encode(GetHeadersRequest(identifier: state.userID.rawBytes, adi_pb: state.adiPb))

        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw APIError(errorDescription: "Anisette v3 get_headers failed (HTTP \(code)): \(body)")
        }
        return try JSONDecoder().decode(GetHeadersResponse.self, from: data)
    }

    private static func provision(
        baseURL: URL,
        serverKey: String,
        clientInfo: String,
        userAgent: String
    ) async throws -> State {
        let userID = UUID()
        let localUserID = SHA256.hash(data: Data(userID.uuidString.utf8))
            .map { String(format: "%02X", $0) }
            .joined()

        let (startURL, finishURL) = try await lookupProvisioningURLs(clientInfo: clientInfo, userAgent: userAgent)

        // Step 1: Apple midStartProvisioning -> spim
        let startResp = try await postProvisioning(
            url: startURL,
            requestBody: [:],
            localUserID: localUserID,
            deviceID: userID.uuidString,
            clientInfo: clientInfo
        )
        guard let spimB64 = startResp["spim"] as? String, let spim = Data(base64Encoded: spimB64) else {
            throw APIError(errorDescription: "Apple midStartProvisioning did not return spim.")
        }

        // Step 2: Open WebSocket to /v3/provisioning_session
        var comps = URLComponents(url: baseURL.appending(path: "v3/provisioning_session"), resolvingAgainstBaseURL: false)!
        comps.scheme = (comps.scheme == "http") ? "ws" : "wss"
        guard let wsURL = comps.url else {
            throw APIError(errorDescription: "Invalid Anisette WebSocket URL.")
        }

        var wsReq = URLRequest(url: wsURL)
        wsReq.setValue("KyoSign/1.0", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let ws = session.webSocketTask(with: wsReq)
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        try await expectWS(ws, result: "GiveIdentifier")
        try await sendWS(ws, ["identifier": userID.rawBytes.base64EncodedString()])

        try await expectWS(ws, result: "GiveStartProvisioningData")
        try await sendWS(ws, ["spim": spim.base64EncodedString()])

        let endMsg = try await expectWS(ws, result: "GiveEndProvisioningData")
        guard let cpimB64 = endMsg["cpim"] as? String, !cpimB64.isEmpty else {
            throw APIError(errorDescription: "Anisette server did not return cpim.")
        }

        // Step 3: Apple midFinishProvisioning -> ptm, tk, X-Apple-I-MD-RINFO
        let finishResp = try await postProvisioning(
            url: finishURL,
            requestBody: ["cpim": cpimB64],
            localUserID: localUserID,
            deviceID: userID.uuidString,
            clientInfo: clientInfo
        )
        guard let ptmB64 = finishResp["ptm"] as? String,
              let tkB64 = finishResp["tk"] as? String,
              let rinfoStr = finishResp["X-Apple-I-MD-RINFO"] as? String,
              let rinfo = UInt64(rinfoStr) else {
            throw APIError(errorDescription: "Apple midFinishProvisioning returned incomplete data.")
        }

        // Step 4: Send ptm + tk to Anisette -> receive adi_pb
        try await sendWS(ws, ["ptm": ptmB64, "tk": tkB64])
        let doneMsg = try await expectWS(ws, result: "ProvisioningSuccess")
        guard let adiPbB64 = doneMsg["adi_pb"] as? String, let adiPb = Data(base64Encoded: adiPbB64) else {
            throw APIError(errorDescription: "Anisette provisioning did not return adi_pb.")
        }

        return State(serverURL: serverKey, userID: userID, adiPb: adiPb, routingInfo: rinfo)
    }

    private static func lookupProvisioningURLs(clientInfo: String, userAgent: String) async throws -> (URL, URL) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: lookupURL)
        req.timeoutInterval = 15
        req.setValue(clientInfo, forHTTPHeaderField: "X-MMe-Client-Info")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: req)
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let urls = plist["urls"] as? [String: String],
              let startStr = urls["midStartProvisioning"], let startURL = URL(string: startStr),
              let finishStr = urls["midFinishProvisioning"], let finishURL = URL(string: finishStr) else {
            return (
                URL(string: "https://gsa.apple.com/grandslam/GsService2/midStartProvisioning")!,
                URL(string: "https://gsa.apple.com/grandslam/GsService2/midFinishProvisioning")!
            )
        }
        return (startURL, finishURL)
    }

    private static func postProvisioning(
        url: URL,
        requestBody: [String: Any],
        localUserID: String,
        deviceID: String,
        clientInfo: String
    ) async throws -> [String: Any] {
        let payload: [String: Any] = [
            "Header": [String: String](),
            "Request": requestBody,
        ]
        let body = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = 20
        req.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        req.setValue("en_US", forHTTPHeaderField: "Accept-Language")
        req.setValue(localUserID, forHTTPHeaderField: "X-Apple-I-MD-LU")
        req.setValue(clientInfo, forHTTPHeaderField: "X-MMe-Client-Info")
        req.setValue(deviceID, forHTTPHeaderField: "X-Mme-Device-Id")
        req.setValue("Xcode", forHTTPHeaderField: "X-Apple-Client-App-Name")
        req.setValue("C02000000000", forHTTPHeaderField: "X-Apple-I-SRL-NO")

        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw APIError(errorDescription: "Apple provisioning returned HTTP \(code).")
        }
        guard let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let resp = root["Response"] as? [String: Any] else {
            throw APIError(errorDescription: "Invalid provisioning response from Apple.")
        }
        if let status = resp["Status"] as? [String: Any], let ec = status["ec"] as? Int, ec != 0 {
            let em = (status["em"] as? String) ?? "Apple provisioning error (\(ec))."
            throw APIError(errorDescription: em)
        }
        return resp
    }

    @discardableResult
    private static func expectWS(_ ws: URLSessionWebSocketTask, result expected: String) async throws -> [String: Any] {
        let message = try await ws.receive()
        let data: Data
        switch message {
        case .data(let d): data = d
        case .string(let s): data = Data(s.utf8)
        @unknown default: data = Data()
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let actual = json["result"] as? String else {
            throw APIError(errorDescription: "Invalid WebSocket message from Anisette server.")
        }
        guard actual == expected else {
            let detail = (json["message"] as? String) ?? actual
            throw APIError(errorDescription: "Anisette provisioning error: \(detail)")
        }
        return json
    }

    private static func sendWS(_ ws: URLSessionWebSocketTask, _ dict: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: dict)
        guard let text = String(data: data, encoding: .utf8) else { return }
        try await ws.send(.string(text))
    }

    private static func fetchLegacyV1(url: URL) async throws -> AnisetteBundle {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        req.timeoutInterval = 15
        req.setValue("KyoSign/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw APIError(errorDescription: "Anisette server returned HTTP \(code).")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw APIError(errorDescription: "Anisette server returned invalid JSON.")
        }
        var headers: [String: String] = [:]
        for (key, value) in json {
            if let s = value as? String {
                headers[key] = (key == "X-MMe-Client-Info") ? s.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;") : s
            } else if let n = value as? NSNumber {
                headers[key] = n.stringValue
            }
        }
        guard headers["X-Apple-I-MD"] != nil, headers["X-Apple-I-MD-M"] != nil else {
            throw APIError(errorDescription: "Anisette response missing X-Apple-I-MD headers.")
        }
        return AnisetteBundle(headers: headers, userAgent: "akd/1.0 CFNetwork/808.1.4")
    }
}

private extension UUID {
    var rawBytes: Data {
        withUnsafeBytes(of: uuid) { Data($0) }
    }
}
