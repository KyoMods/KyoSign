import CIdevice
import dnssd
import Foundation
import Network
import SwiftUI
import UserNotifications

/// Manages LocalDevVPN connectivity, SideStore-style On-Device Pairing Server
/// (`_remotepairing-pairable-host._tcp` via `pairable_host_prepare` + `DNSServiceRegister` +
/// `pairable_host_accept_fd`), `.rppairing` / `.mobiledevicepairing` import, and RSD tunnel checks.
@MainActor @Observable
final class LocalDevVPN {
    enum TunnelStatus: Equatable {
        case unknown
        case checking
        case connected
        case verified
        case unreachable(String)
    }

    enum ServerState: Equatable {
        case idle
        case advertising(port: UInt16)
        case pinReady(pin: String)
        case paired
        case failed(String)

        var active: Bool {
            switch self {
            case .advertising, .pinReady: true
            default: false
            }
        }
    }

    struct PairingFile: Codable, Equatable {
        let data: Data
        let filename: String
        let udid: String
        let hostID: String
        let hasEscrowBag: Bool
        let importedAt: Date
    }

    static let defaultHost = "10.7.0.1"
    static let defaultPort = 62078
    static let defaultRPPort = 49152

    private static let pairingStore = KeychainItem<PairingFile>(account: "localdev-pairing")
    private static let rpPairingStore = KeychainItem<Data>(account: "localdev-rppairing")
    private static let rpPairingNameKey = "localdev.rpPairingName"
    private static let hostKey = "localdev.host"
    private static let portKey = "localdev.port"
    private static let rpPortKey = "localdev.rpPort"

    var host: String {
        didSet { UserDefaults.standard.set(host, forKey: Self.hostKey) }
    }
    var port: String {
        didSet { UserDefaults.standard.set(port, forKey: Self.portKey) }
    }
    /// Optional manual override for RemotePairing port; leave empty to auto-discover via DNS-SD.
    var rpPortOverride: String {
        didSet { UserDefaults.standard.set(rpPortOverride, forKey: Self.rpPortKey) }
    }

    private(set) var pairing: PairingFile?
    private(set) var rpPairingData: Data?
    private(set) var rpPairingName: String?
    private(set) var status: TunnelStatus = .unknown
    private(set) var checking = false
    private(set) var serverState: ServerState = .idle
    private(set) var testingTunnel = false
    private(set) var lastResolvedRPPort: UInt16?
    var error: String?

    var isPaired: Bool { rpPairingData != nil || pairing != nil }
    var hasRPPairing: Bool { rpPairingData != nil }
    var isOnline: Bool { status == .connected || status == .verified }
    var isChecking: Bool { checking || status == .checking }

    var activePairingLabel: String? {
        if let rpPairingData, !rpPairingData.isEmpty {
            return rpPairingName ?? "RPPairing"
        }
        return pairing?.filename
    }

    var portNumber: UInt16 {
        UInt16(port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? UInt16(Self.defaultPort)
    }

    @ObservationIgnored private var serverTask: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var stopFlag: StopFlag?
    @ObservationIgnored private let background = BackgroundTime()

    init() {
        host = UserDefaults.standard.string(forKey: Self.hostKey) ?? Self.defaultHost
        port = UserDefaults.standard.string(forKey: Self.portKey) ?? String(Self.defaultPort)
        rpPortOverride = UserDefaults.standard.string(forKey: Self.rpPortKey) ?? ""
        pairing = Self.pairingStore.load()
        rpPairingData = Self.rpPairingStore.load()
        rpPairingName = UserDefaults.standard.string(forKey: Self.rpPairingNameKey)
    }

    func resetDefaults() {
        host = Self.defaultHost
        port = String(Self.defaultPort)
        rpPortOverride = ""
    }

    // MARK: - SideStore-style On-Device Pairing Server

    /// Starts advertising this iPhone as a pairable host (`_remotepairing-pairable-host._tcp`)
    /// so iOS Settings → Developer / Remote Devices sees "KyoSign", connects to our local TCP
    /// server, shows a 6-digit PIN, and writes a fresh `.rppairing` file directly to Keychain.
    func startPairingServer() {
        stopPairingServer()
        error = nil
        requestNotificationPermission()
        background.begin()

        let flag = StopFlag()
        stopFlag = flag
        serverState = .advertising(port: 0)

        serverTask = Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = Self.runPairingServer(
                stopFlag: flag,
                onAdvertising: { port in
                    Task { @MainActor [weak self] in
                        self?.serverState = .advertising(port: port)
                    }
                },
                onPIN: { pin in
                    Task { @MainActor [weak self] in
                        self?.serverState = .pinReady(pin: pin)
                        self?.notify(title: "KyoSign Pairing Code: \(pin)", body: "Enter \(pin) in Settings to finish pairing.")
                    }
                }
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.background.end()
                self.stopFlag = nil
                self.serverTask = nil
                switch outcome {
                case .success(let data):
                    do {
                        try Self.rpPairingStore.save(data)
                        self.rpPairingData = data
                        self.rpPairingName = "On-Device RPPairing"
                        UserDefaults.standard.set(self.rpPairingName, forKey: Self.rpPairingNameKey)
                        self.serverState = .paired
                        self.notify(title: "KyoSign Paired", body: "On-device pairing succeeded. Return to KyoSign.")
                        Task { await self.verifyRPPairingTunnel() }
                    } catch {
                        self.serverState = .failed(error.localizedDescription)
                    }
                case .failure(let err):
                    if !flag.isStopped {
                        self.serverState = .failed(err.localizedDescription)
                    } else {
                        self.serverState = .idle
                    }
                }
            }
        }
    }

    func stopPairingServer() {
        stopFlag?.stop()
        serverTask?.cancel()
        serverTask = nil
        stopFlag = nil
        background.end()
        if serverState.active {
            serverState = .idle
        }
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Pairing File Import & Removal

    func removePairing() {
        Self.pairingStore.delete()
        Self.rpPairingStore.delete()
        UserDefaults.standard.removeObject(forKey: Self.rpPairingNameKey)
        pairing = nil
        rpPairingData = nil
        rpPairingName = nil
        error = nil
        if status == .verified { status = .connected }
        if serverState == .paired { serverState = .idle }
    }

    /// Parses and validates either an `.rppairing` file (via `idevice`) or a classic
    /// `.mobiledevicepairing` / `.plist` file, stores it in Keychain, and verifies the tunnel.
    func importPairing(_ result: Result<URL, Error>) {
        error = nil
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
            error = "Couldn't read that pairing file."
            return
        }

        // 1) Try modern RemotePairing (.rppairing) via idevice's native parser.
        var errBuf = [CChar](repeating: 0, count: 256)
        let rpRC: Int32 = data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return cidevice_validate_rppairing(base, data.count, &errBuf, errBuf.count)
        }
        if rpRC == 0 {
            do {
                try Self.rpPairingStore.save(data)
                rpPairingData = data
                rpPairingName = url.lastPathComponent
                UserDefaults.standard.set(rpPairingName, forKey: Self.rpPairingNameKey)
                Task { await verifyRPPairingTunnel() }
            } catch {
                self.error = error.localizedDescription
            }
            return
        }

        if url.pathExtension.lowercased() == "rppairing" {
            let reason = String(decoding: errBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            error = reason.isEmpty ? "That isn't a valid .rppairing file." : "Invalid .rppairing: \(reason)"
            return
        }

        // 2) Fallback: classic lockdownd `.mobiledevicepairing` / `.plist`.
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              plist["DeviceCertificate"] != nil,
              plist["HostCertificate"] != nil,
              plist["HostPrivateKey"] != nil else {
            error = "That isn't a valid .rppairing or .mobiledevicepairing file."
            return
        }

        let parsed = PairingFile(
            data: data,
            filename: url.lastPathComponent,
            udid: (plist["UDID"] as? String) ?? "",
            hostID: (plist["HostID"] as? String) ?? "",
            hasEscrowBag: plist["EscrowBag"] != nil,
            importedAt: .now
        )
        do {
            try Self.pairingStore.save(parsed)
            pairing = parsed
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: - Tunnel Verification

    func checkTunnel() async {
        if let existing = checkTask {
            await existing.value
            return
        }
        let task = Task { @MainActor in
            error = nil
            let targetHost = cleanHost
            guard !targetHost.isEmpty, let nwPort = NWEndpoint.Port(rawValue: portNumber) else {
                status = .unreachable("Invalid address.")
                return
            }
            checking = true
            defer { checking = false }
            // Keep an already-online tunnel marked online while re-probing so Apple ID signing
            // screens don't momentarily drop to "No Certificate Selected".
            if !isOnline {
                status = .checking
            }
            switch await Self.probeTCP(host: targetHost, port: nwPort) {
            case .success:
                if status != .verified {
                    status = .connected
                }
                if rpPairingData != nil {
                    await verifyRPPairingTunnel()
                }
            case .failure:
                status = .unreachable("Turn on LocalDevVPN.")
            }
        }
        checkTask = task
        await task.value
        checkTask = nil
    }

    func verifyRPPairingTunnel() async {
        guard let rpData = rpPairingData, !testingTunnel else { return }
        error = nil
        testingTunnel = true
        defer { testingTunnel = false }

        let targetHost = cleanHost
        let port = await resolveRPPort()
        lastResolvedRPPort = port

        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            var errBuf = [CChar](repeating: 0, count: 512)
            let rc: Int32 = targetHost.withCString { cHost in
                "KyoSign".withCString { cName in
                    rpData.withUnsafeBytes { raw in
                        cidevice_test_rppairing_tunnel(
                            cHost, port, cName,
                            raw.bindMemory(to: UInt8.self).baseAddress, rpData.count,
                            &errBuf, errBuf.count
                        )
                    }
                }
            }
            if rc == 0 { return .success(()) }
            let message = String(decoding: errBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            return .failure(APIError(errorDescription: message.isEmpty ? "Tunnel verification failed (code \(rc))." : message))
        }.value

        switch result {
        case .success:
            status = .verified
        case .failure(let err):
            let raw = err.localizedDescription
            if raw.contains("ConnectionReset") || raw.contains("code: 54") {
                error = "Connection reset on port \(port). Make sure LocalDevVPN is on and your .rppairing matches this iPhone."
            } else {
                error = raw
            }
        }
    }

    /// Reads this iPhone's `UniqueDeviceID` directly from `lockdownd` over LocalDevVPN (no profile needed).
    func readDeviceUDID() async -> String? {
        guard let rpData = rpPairingData, !rpData.isEmpty else { return nil }
        let targetHost = cleanHost
        let port = await resolveRPPort()
        lastResolvedRPPort = port

        return await Task.detached(priority: .userInitiated) {
            var udidPtr: UnsafeMutablePointer<CChar>?
            var errBuf = [CChar](repeating: 0, count: 512)
            let rc: Int32 = targetHost.withCString { cHost in
                "KyoSign".withCString { cName in
                    rpData.withUnsafeBytes { raw in
                        cidevice_read_device_udid_rppairing(
                            cHost, port, cName,
                            raw.bindMemory(to: UInt8.self).baseAddress, rpData.count,
                            &udidPtr,
                            &errBuf, errBuf.count
                        )
                    }
                }
            }
            defer { free(udidPtr) }
            guard rc == 0, let udidPtr else { return nil }
            let udid = String(cString: udidPtr).trimmingCharacters(in: .whitespacesAndNewlines)
            return udid.isEmpty ? nil : udid
        }.value
    }

    /// Materializes a `SignedPackage` to a temporary `.ipa` and installs it directly onto this
    /// iPhone over LocalDevVPN via `idevice` (AFC + installation_proxy).
    func installIPA(_ package: SignedPackage) async throws {
        guard let rpData = rpPairingData, !rpData.isEmpty else {
            throw APIError(errorDescription: "Pair this iPhone in Settings → LocalDevVPN first.")
        }
        let targetHost = cleanHost
        let port = await resolveRPPort()
        lastResolvedRPPort = port

        try await Task.detached(priority: .userInitiated) {
            let tempURL = FileManager.default.temporaryDirectory
                .appending(path: "kyosign-install-\(UUID().uuidString).ipa")
            defer { try? FileManager.default.removeItem(at: tempURL) }

            FileManager.default.createFile(atPath: tempURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: tempURL)
            do {
                var offset: UInt64 = 0
                let chunkSize = 4 * 1024 * 1024
                while offset < package.size {
                    guard let chunk = package.read(at: offset, count: chunkSize), !chunk.isEmpty else {
                        throw APIError(errorDescription: "Failed to read signed IPA for LocalDevVPN install.")
                    }
                    try handle.write(contentsOf: chunk)
                    offset += UInt64(chunk.count)
                }
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }

            var errBuf = [CChar](repeating: 0, count: 512)
            let rc: Int32 = targetHost.withCString { cHost in
                "KyoSign".withCString { cName in
                    tempURL.path.withCString { cPath in
                        rpData.withUnsafeBytes { raw in
                            cidevice_install_ipa_rppairing(
                                cHost, port, cName,
                                raw.bindMemory(to: UInt8.self).baseAddress, rpData.count,
                                cPath,
                                &errBuf, errBuf.count
                            )
                        }
                    }
                }
            }
            if rc != 0 {
                let msg = String(decoding: errBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                throw APIError(errorDescription: msg.isEmpty ? "LocalDevVPN install failed (code \(rc))." : msg)
            }
        }.value
    }

    private var cleanHost: String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultHost : trimmed
    }

    private func resolveRPPort() async -> UInt16 {
        if let manual = UInt16(rpPortOverride.trimmingCharacters(in: .whitespacesAndNewlines)), manual > 0 {
            return manual
        }
        let localHost = ProcessInfo.processInfo.hostName.lowercased()
        if let discovered = await Self.discoverPortViaDNSSD(preferredHost: localHost) {
            return discovered
        }
        return UInt16(Self.defaultRPPort)
    }

    // MARK: - Low-level Server & DNS-SD Helpers

    nonisolated private static func runPairingServer(
        stopFlag: StopFlag,
        onAdvertising: @escaping @Sendable (UInt16) -> Void,
        onPIN: @escaping @Sendable (String) -> Void
    ) -> Result<Data, Error> {
        var hostHandle: UnsafeMutableRawPointer?
        var serviceIDPtr: UnsafeMutablePointer<CChar>?
        var txtXMLPtr: UnsafeMutablePointer<UInt8>?
        var txtXMLLen = 0
        var errBuf = [CChar](repeating: 0, count: 512)

        let prepRC = "KyoSign".withCString { cName in
            "Mac17,7".withCString { cModel in
                cidevice_host_prepare(cName, cModel, false, &hostHandle, &serviceIDPtr, &txtXMLPtr, &txtXMLLen, &errBuf, errBuf.count)
            }
        }
        defer {
            if let hostHandle { cidevice_host_free(hostHandle) }
            free(serviceIDPtr)
            free(txtXMLPtr)
        }
        guard prepRC == 0, let hostHandle, let serviceIDPtr, let txtXMLPtr, txtXMLLen > 0 else {
            let msg = String(decoding: errBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            return .failure(APIError(errorDescription: msg.isEmpty ? "Failed to prepare pairing server." : msg))
        }

        let serviceID = String(cString: serviceIDPtr)
        let txtData = Data(bytes: txtXMLPtr, count: txtXMLLen)

        // Bind a TCP listening socket on port 0.
        let listenFD = socket(AF_INET, SOCK_STREAM, 0)
        guard listenFD >= 0 else {
            return .failure(APIError(errorDescription: "Could not create listening socket."))
        }
        defer { close(listenFD) }

        var one: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))

        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sin.sin_family = sa_family_t(AF_INET)
        sin.sin_port = 0
        sin.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bindRC = withUnsafePointer(to: &sin) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(listenFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0, listen(listenFD, 4) == 0 else {
            return .failure(APIError(errorDescription: "Could not bind listening socket."))
        }

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(listenFD, sa, &boundLen)
            }
        }
        let listenPort = UInt16(bigEndian: boundAddr.sin_port)

        // Build Bonjour TXT record from XML plist dictionary returned by idevice.
        var txtRecord = TXTRecordRef()
        TXTRecordCreate(&txtRecord, 0, nil)
        defer { TXTRecordDeallocate(&txtRecord) }

        if let dict = (try? PropertyListSerialization.propertyList(from: txtData, format: nil)) as? [String: Any] {
            for (key, value) in dict {
                let rawBytes: Data?
                if let s = value as? String {
                    rawBytes = Data(s.utf8)
                } else if let d = value as? Data {
                    rawBytes = d
                } else if let n = value as? NSNumber {
                    rawBytes = Data(n.stringValue.utf8)
                } else {
                    rawBytes = nil
                }
                if let rawBytes, rawBytes.count <= 255 {
                    key.withCString { cKey in
                        rawBytes.withUnsafeBytes { buf in
                            _ = TXTRecordSetValue(&txtRecord, cKey, UInt8(rawBytes.count), buf.baseAddress)
                        }
                    }
                }
            }
        }

        var regRef: DNSServiceRef?
        let regErr = serviceID.withCString { cID in
            "_remotepairing-pairable-host._tcp".withCString { cType in
                DNSServiceRegister(
                    &regRef,
                    0,
                    0,
                    cID,
                    cType,
                    nil,
                    nil,
                    listenPort.bigEndian,
                    TXTRecordGetLength(&txtRecord),
                    TXTRecordGetBytesPtr(&txtRecord),
                    nil,
                    nil
                )
            }
        }
        guard regErr == kDNSServiceErr_NoError, let regRef else {
            return .failure(APIError(errorDescription: "Failed to advertise Bonjour pairing service (error \(regErr))."))
        }
        defer { DNSServiceRefDeallocate(regRef) }

        onAdvertising(listenPort)

        // Poll for an incoming connection from iOS Settings (checking stopFlag every 200ms).
        var clientFD: Int32 = -1
        while !stopFlag.isStopped {
            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, 200)
            if ready > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                var peerAddr = sockaddr_storage()
                var peerLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
                clientFD = withUnsafeMutablePointer(to: &peerAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        accept(listenFD, sa, &peerLen)
                    }
                }
                if clientFD >= 0 { break }
            }
        }

        if stopFlag.isStopped || clientFD < 0 {
            return .failure(APIError(errorDescription: "Pairing cancelled."))
        }
        defer { close(clientFD) }

        // Run idevice pairable_host_accept_fd handshake on the accepted socket.
        let pinBox = PinBox(onPIN)
        let pinCtx = Unmanaged.passRetained(pinBox).toOpaque()
        defer { Unmanaged<PinBox>.fromOpaque(pinCtx).release() }

        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen = 0
        errBuf = [CChar](repeating: 0, count: 512)
        let accRC = cidevice_host_accept_fd(
            hostHandle,
            clientFD,
            hostPINCallback,
            pinCtx,
            &outPtr,
            &outLen,
            &errBuf,
            errBuf.count
        )
        defer { free(outPtr) }

        if accRC == 0, let outPtr, outLen > 0 {
            return .success(Data(bytes: outPtr, count: outLen))
        }
        let msg = String(decoding: errBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return .failure(APIError(errorDescription: msg.isEmpty ? "Pairing handshake failed (code \(accRC))." : msg))
    }

    /// Pure mDNS/DNS-SD discovery + resolution for `_remotepairing._tcp`.
    nonisolated private static func discoverPortViaDNSSD(preferredHost: String) async -> UInt16? {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "LocalDevVPN.dnssd")
            let params = NWParameters()
            params.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: nil), using: params)
            let lock = NSLock()
            nonisolated(unsafe) var finished = false
            nonisolated(unsafe) var fallbackPort: UInt16?

            @Sendable func finish(_ port: UInt16?) {
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                browser.cancel()
                continuation.resume(returning: port)
            }

            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    guard case .service(let name, let type, let domain, _) = result.endpoint else { continue }
                    resolveServiceDNSSD(name: name, type: type, domain: domain, queue: queue) { hostTarget, port in
                        guard let port, port > 0 else { return }
                        let normalized = (hostTarget ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                        let preferred = preferredHost.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                        if !preferred.isEmpty && (normalized == preferred || normalized.hasPrefix(preferred + ".")) {
                            finish(port)
                        } else {
                            lock.lock()
                            if fallbackPort == nil { fallbackPort = port }
                            lock.unlock()
                        }
                    }
                }
            }

            browser.stateUpdateHandler = { state in
                if case .failed = state { finish(nil) }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2.0) {
                lock.lock()
                let chosen = fallbackPort
                lock.unlock()
                finish(chosen)
            }
        }
    }

    nonisolated private static func resolveServiceDNSSD(
        name: String,
        type: String,
        domain: String,
        queue: DispatchQueue,
        completion: @escaping @Sendable (String?, UInt16?) -> Void
    ) {
        final class Box: @unchecked Sendable {
            let completion: @Sendable (String?, UInt16?) -> Void
            var ref: DNSServiceRef?
            var done = false
            init(_ completion: @escaping @Sendable (String?, UInt16?) -> Void) { self.completion = completion }
        }
        let box = Box(completion)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        let ctxBits = UInt(bitPattern: ctx)
        var serviceRef: DNSServiceRef?
        let err = DNSServiceResolve(
            &serviceRef,
            0,
            0,
            name,
            type,
            domain,
            { _, _, _, errorCode, _, hosttarget, port, _, _, context in
                guard let context else { return }
                let b = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
                guard !b.done else { return }
                b.done = true
                if errorCode == kDNSServiceErr_NoError {
                    let host = hosttarget.map { String(cString: $0) }
                    b.completion(host, UInt16(bigEndian: port))
                } else {
                    b.completion(nil, nil)
                }
                if let ref = b.ref {
                    DNSServiceRefDeallocate(ref)
                    b.ref = nil
                }
                Unmanaged<Box>.fromOpaque(context).release()
            },
            ctx
        )
        if err != kDNSServiceErr_NoError || serviceRef == nil {
            Unmanaged<Box>.fromOpaque(ctx).release()
            completion(nil, nil)
            return
        }
        box.ref = serviceRef
        DNSServiceSetDispatchQueue(serviceRef, queue)
        queue.asyncAfter(deadline: .now() + 1.5) {
            guard !box.done else { return }
            box.done = true
            if let ref = box.ref {
                DNSServiceRefDeallocate(ref)
                box.ref = nil
            }
            if let ptr = UnsafeMutableRawPointer(bitPattern: ctxBits) {
                Unmanaged<Box>.fromOpaque(ptr).release()
            }
            box.completion(nil, nil)
        }
    }

    nonisolated private static func probeTCP(host: String, port: NWEndpoint.Port) async -> Result<Void, Error> {
        await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
            let lock = NSLock()
            nonisolated(unsafe) var finished = false
            @Sendable func complete(_ result: Result<Void, Error>) {
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                connection.cancel()
                continuation.resume(returning: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: complete(.success(()))
                case .failed(let error): complete(.failure(error))
                case .cancelled: complete(.failure(APIError(errorDescription: "Cancelled.")))
                default: break
                }
            }
            let queue = DispatchQueue(label: "LocalDevVPN.probe")
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2.5) {
                complete(.failure(APIError(errorDescription: "Timed out.")))
            }
        }
    }
}

private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var isStopped: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true } }
}

private final class PinBox: @unchecked Sendable {
    let onPIN: @Sendable (String) -> Void
    init(_ onPIN: @escaping @Sendable (String) -> Void) { self.onPIN = onPIN }
}

private func hostPINCallback(_ pin: UnsafePointer<CChar>?, _ ctx: UnsafeMutableRawPointer?) {
    guard let pin, let ctx else { return }
    let box = Unmanaged<PinBox>.fromOpaque(ctx).takeUnretainedValue()
    box.onPIN(String(cString: pin))
}
