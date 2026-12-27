import CryptoKit
import CZsign
import Foundation

/// Error carrying both a concise user-facing message and the full raw Apple response for inspection.
struct AppleDetailedError: LocalizedError {
    let message: String
    let rawResponse: String
    var errorDescription: String? { message }
}

/// Authenticated Apple ID session obtained through Apple GSA (SRP-6a + 2FA) + Anisette v3.
struct AppleIDSession: Sendable {
    let email: String
    let adsid: String
    let xcodeToken: String
    let anisetteURL: String
}

/// Performs Apple ID authentication via Grand Slam Auth (SRP-6a 2048-bit SHA-256 + 2FA)
/// and exchanges the session for a `com.apple.gs.xcode.auth` token.
enum AppleAuth {
    private static let gsaURL = URL(string: "https://gsa.apple.com/grandslam/GsService2")!
    private static let trustedDeviceURL = URL(string: "https://gsa.apple.com/auth/verify/trusteddevice")!
    private static let securityCodeURL = URL(string: "https://gsa.apple.com/auth/verify/trusteddevice/securitycode")!
    private static let xcodeApp = "com.apple.gs.xcode.auth"

    /// Authenticates an Apple ID. If 2FA is required, invokes `requestCode` to ask the user
    /// for the 6-digit verification code from their trusted device.
    static func authenticate(
        email: String,
        password: String,
        anisetteURL: String,
        requestCode: @escaping @Sendable () async -> String?
    ) async throws -> AppleIDSession {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedEmail.isEmpty, !password.isEmpty else {
            throw APIError(errorDescription: "Enter your Apple ID and password.")
        }

        var result = try await srpLogin(email: normalizedEmail, password: password, anisetteURL: anisetteURL)

        if result.authType == "trustedDeviceSecondaryAuth" {
            let identityToken = Data("\(result.adsid):\(result.idmsToken)".utf8).base64EncodedString()
            let headers = try await AnisetteStore.fetchHeaders(from: anisetteURL)

            // Ask Apple to push the 6-digit 2FA prompt to the user's trusted devices.
            try await sendTrustedDeviceRequest(url: trustedDeviceURL, identityToken: identityToken,
                                               anisette: headers, code: nil)

            guard let code = await requestCode()?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !code.isEmpty else {
                throw APIError(errorDescription: "Two-factor authentication cancelled.")
            }

            // Submit the 6-digit code.
            let verifyHeaders = try await AnisetteStore.fetchHeaders(from: anisetteURL)
            try await sendTrustedDeviceRequest(url: securityCodeURL, identityToken: identityToken,
                                               anisette: verifyHeaders, code: code)

            // Re-authenticate after 2FA to receive an authorized session.
            result = try await srpLogin(email: normalizedEmail, password: password, anisetteURL: anisetteURL)
        } else if let authType = result.authType, !authType.isEmpty {
            throw APIError(errorDescription: "Unsupported Apple ID two-factor method (\(authType)). Enable trusted device 2FA.")
        }

        let xcodeToken = try await fetchXcodeToken(
            adsid: result.adsid,
            idmsToken: result.idmsToken,
            sk: result.sk,
            cookie: result.cookie,
            anisetteURL: anisetteURL
        )

        return AppleIDSession(
            email: normalizedEmail,
            adsid: result.adsid,
            xcodeToken: xcodeToken,
            anisetteURL: anisetteURL
        )
    }

    // MARK: - SRP-6a Login

    private struct SRPLoginResult {
        let adsid: String
        let idmsToken: String
        let sk: Data
        let cookie: Data
        let authType: String?
    }

    private static func srpLogin(email: String, password: String, anisetteURL: String) async throws -> SRPLoginResult {
        let anisette = try await AnisetteStore.fetchBundle(from: anisetteURL)
        let cpd = makeCPD(from: anisette.headers)

        var ctx: UnsafeMutableRawPointer?
        var aPtr: UnsafeMutablePointer<UInt8>?
        var aLen = 0
        guard czsign_srp_start(&ctx, &aPtr, &aLen) == 0, let ctx, let aPtr, aLen > 0 else {
            throw APIError(errorDescription: "Failed to initialize SRP-6a session.")
        }
        defer {
            czsign_srp_free(ctx)
            free(aPtr)
        }
        let aData = Data(bytes: aPtr, count: aLen)

        // Step 1: init
        let (initResponse, initRaw) = try await postGSA(parameters: [
            "A2k": aData,
            "cpd": cpd,
            "o": "init",
            "ps": ["s2k", "s2k_fo"],
            "u": email,
        ], anisette: anisette)

        try checkGSAStatus(initResponse, raw: initRaw)

        guard let sp = initResponse["sp"] as? String,
              let bData = initResponse["B"] as? Data,
              let salt = initResponse["s"] as? Data,
              let iterations = initResponse["i"] as? Int,
              let cookie = initResponse["c"] as? String else {
            throw APIError(errorDescription: "Unexpected SRP challenge from Apple.")
        }

        // Step 2: compute M1 and session key K
        var m1Ptr: UnsafeMutablePointer<UInt8>?
        var m1Len = 0
        var kPtr: UnsafeMutablePointer<UInt8>?
        var kLen = 0
        let isS2kFo: Int32 = (sp == "s2k_fo") ? 1 : 0

        let srpRC: Int32 = bData.withUnsafeBytes { bRaw in
            salt.withUnsafeBytes { sRaw in
                czsign_srp_finish(
                    ctx,
                    email,
                    password,
                    bRaw.bindMemory(to: UInt8.self).baseAddress, bData.count,
                    sRaw.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    Int32(iterations),
                    isS2kFo,
                    &m1Ptr, &m1Len,
                    &kPtr, &kLen
                )
            }
        }
        defer {
            free(m1Ptr)
            free(kPtr)
        }
        guard srpRC == 0, let m1Ptr, m1Len > 0, let kPtr, kLen > 0 else {
            throw APIError(errorDescription: "Failed to compute SRP proof.")
        }

        let m1Data = Data(bytes: m1Ptr, count: m1Len)
        let sessionKey = Data(bytes: kPtr, count: kLen)

        // Step 3: complete
        let (completeResponse, completeRaw) = try await postGSA(parameters: [
            "M1": m1Data,
            "c": cookie,
            "cpd": cpd,
            "o": "complete",
            "u": email,
        ], anisette: anisette)

        let status = try checkGSAStatus(completeResponse, raw: completeRaw)
        let authType = status["au"] as? String

        guard let spdEncrypted = completeResponse["spd"] as? Data else {
            throw APIError(errorDescription: "Apple did not return encrypted session data.")
        }

        var plainPtr: UnsafeMutablePointer<UInt8>?
        var plainLen = 0
        let decRC: Int32 = sessionKey.withUnsafeBytes { kRaw in
            spdEncrypted.withUnsafeBytes { sRaw in
                czsign_gsa_decrypt_spd(
                    kRaw.bindMemory(to: UInt8.self).baseAddress, sessionKey.count,
                    sRaw.bindMemory(to: UInt8.self).baseAddress, spdEncrypted.count,
                    &plainPtr, &plainLen
                )
            }
        }
        defer { free(plainPtr) }
        guard decRC == 0, let plainPtr, plainLen > 0 else {
            throw APIError(errorDescription: "Failed to decrypt Apple session data.")
        }

        let spdData = Data(bytes: plainPtr, count: plainLen)
        guard let spd = (try? PropertyListSerialization.propertyList(from: spdData, format: nil)) as? [String: Any],
              let adsid = spd["adsid"] as? String,
              let idmsToken = spd["GsIdmsToken"] as? String else {
            throw APIError(errorDescription: "Invalid session payload from Apple.")
        }

        let sk = (spd["sk"] as? Data) ?? Data()
        let spdCookie = (spd["c"] as? Data) ?? Data()
        let effectiveAuthType: String?
        if let authType, !authType.isEmpty {
            effectiveAuthType = authType
        } else if (spd["status-code"] as? Int) == 409 {
            effectiveAuthType = "trustedDeviceSecondaryAuth"
        } else {
            effectiveAuthType = nil
        }

        return SRPLoginResult(adsid: adsid, idmsToken: idmsToken, sk: sk, cookie: spdCookie, authType: effectiveAuthType)
    }

    // MARK: - App Token (com.apple.gs.xcode.auth)

    private static func fetchXcodeToken(
        adsid: String,
        idmsToken: String,
        sk: Data,
        cookie: Data,
        anisetteURL: String
    ) async throws -> String {
        let anisette = try await AnisetteStore.fetchBundle(from: anisetteURL)
        let cpd = makeCPD(from: anisette.headers)

        var hmacInput = Data("apptokens".utf8)
        hmacInput.append(Data(adsid.utf8))
        hmacInput.append(Data(xcodeApp.utf8))
        let checksum = Data(HMAC<SHA256>.authenticationCode(for: hmacInput, using: SymmetricKey(data: sk)))

        let (response, raw) = try await postGSA(parameters: [
            "app": [xcodeApp],
            "c": cookie,
            "checksum": checksum,
            "cpd": cpd,
            "o": "apptokens",
            "t": idmsToken,
            "u": adsid,
        ], anisette: anisette)

        try checkGSAStatus(response, raw: raw)

        guard let encryptedTokens = response["et"] as? Data else {
            throw APIError(errorDescription: "Apple did not return an Xcode auth token.")
        }

        let decrypted = try decryptAppTokens(encryptedTokens, sessionKey: sk)
        guard let plist = (try? PropertyListSerialization.propertyList(from: decrypted, format: nil)) as? [String: Any],
              let tokens = plist["t"] as? [String: Any],
              let xcodeDict = tokens[xcodeApp] as? [String: Any],
              let token = xcodeDict["token"] as? String, !token.isEmpty else {
            throw APIError(errorDescription: "Could not read Xcode auth token from Apple response.")
        }
        return token
    }

    /// Decrypts Apple GSA `et` blob using AES-256-GCM.
    /// Layout: version (3 bytes) || iv (16 bytes) || ciphertext || tag (16 bytes).
    /// Key = HMAC-SHA256(key: sk, data: "apptokens"), AAD = version || iv.
    private static func decryptAppTokens(_ et: Data, sessionKey sk: Data) throws -> Data {
        guard et.count > 3 + 16 + 16 else {
            throw APIError(errorDescription: "Encrypted token payload is too short.")
        }
        let headerLen = 3
        let ivLen = 16
        let tagLen = 16

        let aad = et.subdata(in: 0..<(headerLen + ivLen))
        let iv = et.subdata(in: headerLen..<(headerLen + ivLen))
        let ciphertext = et.subdata(in: (headerLen + ivLen)..<(et.count - tagLen))
        let tag = et.subdata(in: (et.count - tagLen)..<et.count)

        let derivedKey = Data(HMAC<SHA256>.authenticationCode(for: Data("apptokens".utf8), using: SymmetricKey(data: sk)))
        let nonce = try AES.GCM.Nonce(data: iv)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        return try AES.GCM.open(box, using: SymmetricKey(data: derivedKey), authenticating: aad)
    }

    // MARK: - 2FA Trusted Device

    private static func sendTrustedDeviceRequest(
        url: URL,
        identityToken: String,
        anisette: [String: String],
        code: String?
    ) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Accept")
        request.setValue("akd/1.0 CFNetwork/1404.0.5 Darwin/22.3.0", forHTTPHeaderField: "User-Agent")
        request.setValue(identityToken, forHTTPHeaderField: "X-Apple-Identity-Token")
        for (key, value) in anisette {
            if key == "X-MMe-Client-Info" {
                request.setValue(sanitizeClientInfo(value), forHTTPHeaderField: key)
            } else {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        if let code {
            request.setValue(code, forHTTPHeaderField: "security-code")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let rawBody = String(data: data, encoding: .utf8) ?? "<binary \(data.count) bytes>"

        if let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
           let ec = plist["ec"] as? Int, ec != 0 {
            let em = (plist["em"] as? String) ?? "Invalid verification code (\(ec))."
            throw AppleDetailedError(message: em, rawResponse: "HTTP \(statusCode)\nURL: \(url.absoluteString)\n\n\(rawBody)")
        }

        guard (200..<300).contains(statusCode) else {
            throw AppleDetailedError(
                message: "Two-factor verification failed (HTTP \(statusCode)).",
                rawResponse: "HTTP \(statusCode)\nURL: \(url.absoluteString)\n\n\(rawBody)"
            )
        }
    }

    // MARK: - GSA Plist Transport

    private static func makeCPD(from anisette: [String: String]) -> [String: Any] {
        var cpd: [String: Any] = [
            "bootstrap": true,
            "capp": "Xcode",
            "icscrec": true,
            "loc": anisette["X-Apple-Locale"] ?? "en_US",
            "pbe": false,
            "prkgen": true,
            "svct": "iCloud",
        ]
        for (key, value) in anisette {
            cpd[key] = value
        }
        return cpd
    }

    private static func sanitizeClientInfo(_ raw: String) -> String {
        // Apple's GSA edge returns HTTP 503 if Client-Info uses "<macOS;" instead of "<Mac OS X;".
        raw.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;")
    }

    private static func postGSA(parameters: [String: Any], anisette: AnisetteBundle) async throws -> ([String: Any], String) {
        let bodyDict: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": parameters,
        ]
        let body = try PropertyListSerialization.data(fromPropertyList: bodyDict, format: .xml, options: 0)

        var request = URLRequest(url: gsaURL)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 25
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(anisette.userAgent, forHTTPHeaderField: "User-Agent")
        if let clientInfo = anisette.headers["X-MMe-Client-Info"] {
            request.setValue(sanitizeClientInfo(clientInfo), forHTTPHeaderField: "X-MMe-Client-Info")
        }

        let op = (parameters["o"] as? String) ?? "gsa"
        var lastRaw = ""
        var lastCode = 0

        // GrandSlam dislikes keep-alive connections and occasionally returns transient 503s.
        for attempt in 0..<3 {
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request)
            let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            let rawBody = String(data: data, encoding: .utf8) ?? "<binary \(data.count) bytes>"
            lastCode = httpCode
            lastRaw = "HTTP \(httpCode) (\(op))\n\n\(rawBody)"

            if httpCode == 503 && attempt < 2 {
                try? await Task.sleep(for: .milliseconds(500 * (attempt + 1)))
                continue
            }
            guard (200..<300).contains(httpCode) else {
                throw AppleDetailedError(message: "Apple Auth returned HTTP \(httpCode).", rawResponse: lastRaw)
            }
            guard let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  let resp = root["Response"] as? [String: Any] else {
                throw AppleDetailedError(message: "Unexpected response from Apple Auth.", rawResponse: lastRaw)
            }
            return (resp, lastRaw)
        }
        throw AppleDetailedError(message: "Apple Auth returned HTTP \(lastCode).", rawResponse: lastRaw)
    }

    @discardableResult
    private static func checkGSAStatus(_ response: [String: Any], raw: String) throws -> [String: Any] {
        guard let status = response["Status"] as? [String: Any] else { return [:] }
        let ec = (status["ec"] as? Int) ?? 0
        if ec != 0 {
            let em = (status["em"] as? String) ?? "Apple authentication error (\(ec))."
            throw AppleDetailedError(message: em, rawResponse: raw)
        }
        return status
    }
}
