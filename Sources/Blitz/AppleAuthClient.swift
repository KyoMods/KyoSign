import CAppleAuth
import Foundation

// Swift wrapper over apple-auth/apple-auth v0.1.6 (MIT) for local on-device
// ADI/Anisette provisioning, GrandSlam SRP authentication, 2FA (trusted device + SMS),
// and Xcode developer session headers.

struct LocalAuthError: Error, LocalizedError, Sendable {
    let code: Int32
    let message: String
    var errorDescription: String? { message }

    init(_ message: String, code: Int32 = -1) {
        self.message = message
        self.code = code
    }
}

enum LocalAuthVerificationMethod: Int32, Sendable {
    case automatic = 0
    case trustedDevice = 1
    case sms = 2
}

struct LocalAuthPhone: Codable, Sendable, Equatable, Identifiable {
    let id: Int64
    let displayNumber: String
    let smsDeliveryStatus: Int?
    let allowsTrustedDevice: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case displayNumber = "display_number"
        case smsDeliveryStatus = "sms_delivery_status"
        case allowsTrustedDevice = "allows_trusted_device"
    }
}

struct LocalAuthVerification: Sendable {
    var method: LocalAuthVerificationMethod
    var phoneNumberID: Int64
    var selectPhone: (@Sendable ([LocalAuthPhone]) async throws -> Int64)?
    var code: @Sendable () async throws -> String

    init(
        method: LocalAuthVerificationMethod = .automatic,
        phoneNumberID: Int64 = 0,
        selectPhone: (@Sendable ([LocalAuthPhone]) async throws -> Int64)? = nil,
        code: @escaping @Sendable () async throws -> String
    ) {
        self.method = method
        self.phoneNumberID = phoneNumberID
        self.selectPhone = selectPhone
        self.code = code
    }
}

struct LocalAuthAccount: Sendable {
    let accountID: String
    let plist: Data

    init(plist: Data) throws {
        guard plist.count <= 16 * 1024 * 1024,
              let fields = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let account = fields["adsid"] as? String, !account.isEmpty,
              let tokens = fields["t"] as? [String: Any],
              let pet = tokens["com.apple.gs.idms.pet"] as? [String: Any],
              let token = pet["token"] as? String, !token.isEmpty,
              (fields["status-code"] as? Int ?? 200) == 200 else {
            throw LocalAuthError("Invalid saved Apple ID session.")
        }
        self.accountID = account
        self.plist = plist
    }
}

struct LocalAuthDeveloperSession: Codable, Sendable {
    let accountID: String
    let token: String
    let expiresAtMilliseconds: Int64

    var isExpired: Bool {
        guard expiresAtMilliseconds > 0 else { return false }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        // Refresh slightly before hard expiry (60 s margin).
        return nowMs + 60_000 >= expiresAtMilliseconds
    }

    enum CodingKeys: String, CodingKey {
        case accountID = "account_id"
        case token
        case expiresAtMilliseconds = "expires_at_ms"
    }
}

private func checkClient(_ status: aauth_status) throws {
    if status != AAUTH_OK {
        let message = aauth_client_last_error().map { String(cString: $0) } ?? "Native auth error"
        throw LocalAuthError(message, code: Int32(status.rawValue))
    }
}

private func readClientBuffer(_ body: (UnsafeMutablePointer<aauth_client_buffer>) -> aauth_status) throws -> Data {
    var buffer = aauth_client_buffer(data: nil, size: 0)
    defer { aauth_client_buffer_free(&buffer) }
    try checkClient(body(&buffer))
    guard let bytes = buffer.data, buffer.size > 0 else { return Data() }
    return Data(bytes: bytes, count: buffer.size)
}

private func withAccountHandle<T>(_ plist: Data, _ body: (OpaquePointer) throws -> T) throws -> T {
    var handle: OpaquePointer?
    try plist.withUnsafeBytes { raw in
        try checkClient(aauth_account_session_from_plist(
            raw.bindMemory(to: UInt8.self).baseAddress,
            raw.count,
            &handle
        ))
    }
    guard let handle else { throw LocalAuthError("Account session returned no handle.") }
    defer { aauth_account_session_free(handle) }
    return try body(handle)
}

private final class CStrings {
    private var values: [UnsafeMutablePointer<CChar>?] = []

    init(_ strings: [String?]) throws {
        for string in strings {
            guard let string else { values.append(nil); continue }
            guard !string.contains("\0"), let copy = strdup(string) else {
                values.forEach { free($0) }
                values.removeAll()
                throw LocalAuthError("Invalid string for native auth.")
            }
            values.append(copy)
        }
    }

    subscript(_ index: Int) -> UnsafePointer<CChar>? {
        values[index].map { UnsafePointer($0) }
    }

    deinit {
        values.forEach { free($0) }
    }
}

final class LocalAuthDevice: @unchecked Sendable {
    let directory: URL
    private let queue = DispatchQueue(label: "kyosign.apple-auth.device")
    private let bridge: AuthBridge
    private var handle: OpaquePointer?

    /// Opens an existing device directory or initializes a new synthetic Mac identity.
    init(directory: URL, forceNewMac: Bool = false) throws {
        guard directory.isFileURL else {
            throw LocalAuthError("Auth state directory must be a local file URL.")
        }
        let normalized = directory.standardizedFileURL
        try FileManager.default.createDirectory(at: normalized, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = normalized
        try? mutableURL.setResourceValues(values)

        let hasIdentity = FileManager.default.fileExists(atPath: normalized.appending(path: "identity.json").path)
        let platform: aauth_device_platform = (!hasIdentity || forceNewMac) ? AAUTH_DEVICE_MAC : AAUTH_DEVICE_AUTOMATIC

        let bridge = AuthBridge()
        let strings = try CStrings([normalized.path])
        var options = aauth_client_options(
            transport: authTransportCallback,
            observer: nil,
            clock: authClockCallback,
            context: Unmanaged.passUnretained(bridge).toOpaque()
        )
        var native: OpaquePointer?
        do {
            try withUnsafePointer(to: &options) { optionsPtr in
                var config = aauth_client_config(
                    directory: strings[0],
                    options: optionsPtr,
                    platform: platform,
                    mac_device: nil,
                    iphone_device: nil,
                    serial_number: nil,
                    headers: nil,
                    headers_json: nil,
                    state: nil,
                    state_size: 0
                )
                try checkClient(aauth_client_create(&config, &native))
            }
            guard native != nil else { throw LocalAuthError("Device initialization returned no client.") }
        } catch {
            if let native { aauth_client_free(native) }
            bridge.close()
            throw error
        }

        self.directory = normalized
        self.bridge = bridge
        self.handle = native
    }

    static func open(directory: URL) throws -> LocalAuthDevice {
        guard FileManager.default.fileExists(atPath: directory.appending(path: "identity.json").path) else {
            throw LocalAuthError("No saved Apple ID identity found on this iPhone.")
        }
        return try LocalAuthDevice(directory: directory, forceNewMac: false)
    }

    deinit {
        if let handle { aauth_client_free(handle) }
        bridge.close()
    }

    private func perform<Value: Sendable>(
        allowClosed: Bool = false,
        _ body: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        guard AuthCallbackContext.deviceID != bridge.deviceID else {
            throw LocalAuthError("Native auth callback cannot re-enter the same device.")
        }
        let op = AuthNativeOperation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    self.bridge.operation = op
                    self.bridge.failure = nil
                    defer {
                        self.bridge.operation = nil
                        self.bridge.failure = nil
                    }
                    do {
                        try op.checkCancellation()
                        guard allowClosed || self.handle != nil else {
                            throw LocalAuthError("Auth device is closed.")
                        }
                        let value = try body()
                        try op.checkCancellation()
                        continuation.resume(returning: value)
                    } catch {
                        do {
                            try op.checkCancellation()
                            continuation.resume(throwing: self.bridge.failure ?? error)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        } onCancel: {
            op.cancel()
        }
    }

    func close() async {
        try? await perform(allowClosed: true) {
            if let handle = self.handle {
                aauth_client_free(handle)
                self.handle = nil
            }
            self.bridge.close()
        }
    }

    func login(
        email: String,
        password: String,
        verification: LocalAuthVerification
    ) async throws -> LocalAuthAccount {
        guard !email.contains("\0"), !password.contains("\0") else {
            throw LocalAuthError("Credentials contain an invalid character.")
        }
        return try await perform {
            self.bridge.verification = verification
            defer { self.bridge.verification = nil }

            var options = aauth_verification_options(
                method: aauth_verification_method(rawValue: UInt32(verification.method.rawValue)),
                phone_number_id: verification.phoneNumberID,
                code: authCodeCallback,
                select_phone: verification.selectPhone == nil ? nil : authPhoneCallback,
                context: Unmanaged.passUnretained(self.bridge).toOpaque()
            )
            var session: OpaquePointer?
            try checkClient(aauth_client_login(self.handle, email, password, &options, &session))
            guard let session else { throw LocalAuthError("Apple login returned no session.") }
            defer { aauth_account_session_free(session) }

            try self.bridge.activeOperation().checkCancellation()
            let plist = try readClientBuffer { aauth_account_session_plist(session, $0) }
            let account = try LocalAuthAccount(plist: plist)
            try plist.withUnsafeBytes { bytes in
                try checkClient(aauth_client_set_session_data(
                    self.handle,
                    AAUTH_SESSION_ACCOUNT,
                    bytes.bindMemory(to: UInt8.self).baseAddress,
                    bytes.count
                ))
            }
            return account
        }
    }

    func loadSession() async throws -> LocalAuthAccount? {
        try await perform {
            let data = try readClientBuffer {
                aauth_client_session_data(self.handle, AAUTH_SESSION_ACCOUNT, $0)
            }
            guard !data.isEmpty else { return nil }
            return try LocalAuthAccount(plist: data)
        }
    }

    func developerSession(account: LocalAuthAccount) async throws -> LocalAuthDeveloperSession {
        try await perform {
            try withAccountHandle(account.plist) { accountHandle in
                let data = try readClientBuffer {
                    aauth_client_developer_session(self.handle, accountHandle, $0)
                }
                return try JSONDecoder().decode(LocalAuthDeveloperSession.self, from: data)
            }
        }
    }

    func developerHeaders(session: LocalAuthDeveloperSession) async throws -> [String: String] {
        guard !session.accountID.contains("\0"), !session.token.contains("\0") else {
            throw LocalAuthError("Invalid Developer Session.")
        }
        return try await perform {
            let data = try readClientBuffer {
                aauth_client_developer_headers(
                    self.handle,
                    session.accountID,
                    session.token,
                    session.expiresAtMilliseconds,
                    $0
                )
            }
            return try JSONDecoder().decode([String: String].self, from: data)
        }
    }
}

// MARK: - Native Callbacks & Ephemeral HTTPS Transport

private enum AuthCallbackContext {
    @TaskLocal static var deviceID: UUID?
}

private final class AuthResultCell<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var result: Result<Value, Error>?

    func finish(_ value: Result<Value, Error>) {
        lock.lock()
        let first = result == nil
        if first { result = value }
        lock.unlock()
        if first { ready.signal() }
    }

    func wait() throws -> Value {
        ready.wait()
        lock.lock()
        let value = result!
        lock.unlock()
        return try value.get()
    }
}

private final class AuthNativeOperation: @unchecked Sendable {
    private let lock = NSLock()
    private var canceled = false
    private var task: Task<Void, Never>?
    private var cancelWait: (@Sendable () -> Void)?

    func checkCancellation() throws {
        lock.lock()
        let isCanceled = canceled
        lock.unlock()
        if isCanceled { throw CancellationError() }
    }

    func install(_ task: Task<Void, Never>, cancel: @escaping @Sendable () -> Void) {
        lock.lock()
        self.task = task
        self.cancelWait = cancel
        let isCanceled = canceled
        lock.unlock()
        if isCanceled {
            task.cancel()
            cancel()
        }
    }

    func clear() {
        lock.lock()
        task = nil
        cancelWait = nil
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        canceled = true
        let activeTask = task
        let notify = cancelWait
        lock.unlock()
        notify?()
        activeTask?.cancel()
    }

    func blocking<Value: Sendable>(_ body: @escaping @Sendable () async throws -> Value) throws -> Value {
        try checkCancellation()
        let cell = AuthResultCell<Value>()
        let task = Task.detached {
            do { cell.finish(.success(try await body())) }
            catch { cell.finish(.failure(error)) }
        }
        install(task) {
            cell.finish(.failure(CancellationError()))
        }
        defer { clear() }
        return try cell.wait()
    }
}

private final class AuthNetworkTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var canceled = false
    private var task: URLSessionTask?

    func start(_ task: URLSessionTask) {
        lock.lock()
        self.task = task
        let shouldCancel = canceled
        lock.unlock()
        if shouldCancel { task.cancel() }
        task.resume()
    }

    func cancel() {
        lock.lock()
        canceled = true
        let current = task
        lock.unlock()
        current?.cancel()
    }
}

private final class AuthHTTPClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Response: Sendable {
        let status: Int
        let body: Data
        let headers: [(name: String, value: String)]
    }

    private static let cookieSeparator = try! NSRegularExpression(pattern: #",(?=\s*[^;,=\s]+\s*=)"#)
    private static let maximumBytes = 16 * 1024 * 1024

    private final class Pending {
        let continuation: CheckedContinuation<Response, Error>
        var response: HTTPURLResponse?
        var body = Data()
        init(_ continuation: CheckedContinuation<Response, Error>) { self.continuation = continuation }
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    private let configuration: URLSessionConfiguration
    private lazy var session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)

    override init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 90
        self.configuration = config
        super.init()
    }

    func close() {
        session.invalidateAndCancel()
    }

    func send(_ request: URLRequest) async throws -> Response {
        guard request.url?.scheme == "https" else {
            throw LocalAuthError("Only HTTPS is supported.")
        }
        let ticket = AuthNetworkTicket()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                lock.lock()
                pending[task.taskIdentifier] = Pending(continuation)
                lock.unlock()
                ticket.start(task)
            }
        } onCancel: {
            ticket.cancel()
        }
    }

    private func finish(_ task: URLSessionTask, _ result: Result<Response, Error>) {
        lock.lock()
        let entry = pending.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        entry?.continuation.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              http.expectedContentLength <= Int64(Self.maximumBytes) else {
            finish(dataTask, .failure(LocalAuthError("Invalid or oversized HTTP response.")))
            completionHandler(.cancel)
            return
        }
        lock.lock()
        pending[dataTask.taskIdentifier]?.response = http
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let entry = pending[dataTask.taskIdentifier]
        let oversized = (entry?.body.count ?? 0) + data.count > Self.maximumBytes
        if !oversized { entry?.body.append(data) }
        lock.unlock()
        if oversized {
            finish(dataTask, .failure(LocalAuthError("HTTP response exceeded 16 MiB.")))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(task, .failure(error))
            return
        }
        lock.lock()
        let entry = pending.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let entry, let http = entry.response else {
            entry?.continuation.resume(throwing: LocalAuthError("Missing HTTP response."))
            return
        }
        var headers: [(name: String, value: String)] = []
        var totalSize = 0
        for (rawKey, rawValue) in http.allHeaderFields {
            let name = String(describing: rawKey)
            let text = String(describing: rawValue)
            totalSize += name.utf8.count + text.utf8.count
            if totalSize > 64 * 1024 {
                entry.continuation.resume(throwing: LocalAuthError("HTTP headers exceeded 64 KiB."))
                return
            }
            if name.lowercased() == "set-cookie" {
                let split = Self.cookieSeparator.stringByReplacingMatches(
                    in: text,
                    range: NSRange(text.startIndex..., in: text),
                    withTemplate: "\n"
                )
                for cookie in split.split(separator: "\n") {
                    headers.append((name, cookie.trimmingCharacters(in: .whitespaces)))
                }
            } else {
                headers.append((name, text))
            }
        }
        entry.continuation.resume(returning: Response(status: http.statusCode, body: entry.body, headers: headers))
    }
}

private final class AuthBridge: @unchecked Sendable {
    let deviceID = UUID()
    let http = AuthHTTPClient()
    // Accessed strictly on LocalAuthDevice's serial queue.
    var operation: AuthNativeOperation?
    var verification: LocalAuthVerification?
    var failure: Error?

    func close() {
        http.close()
    }

    func activeOperation() throws -> AuthNativeOperation {
        guard let operation else { throw LocalAuthError("Auth callback outside active operation.") }
        return operation
    }
}

private let authTransportCallback: aauth_transport_callback = { context, input, output in
    guard let context, let input, let output,
          let urlText = input.pointee.url,
          let method = input.pointee.method,
          let headerText = input.pointee.headers_json else { return -1 }

    let bridge = Unmanaged<AuthBridge>.fromOpaque(context).takeUnretainedValue()
    do {
        guard let url = URL(string: String(cString: urlText)), url.scheme == "https" else {
            throw LocalAuthError("Invalid HTTPS request URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = String(cString: method)
        request.allHTTPHeaderFields = try JSONDecoder().decode(
            [String: String].self,
            from: Data(String(cString: headerText).utf8)
        )
        if let body = input.pointee.body, input.pointee.body_size > 0 {
            request.httpBody = Data(bytes: body, count: input.pointee.body_size)
        }
        let capturedRequest = request
        let deviceID = bridge.deviceID
        let http = bridge.http
        let response = try bridge.activeOperation().blocking {
            try await AuthCallbackContext.$deviceID.withValue(deviceID) {
                try await http.send(capturedRequest)
            }
        }
        guard (100...599).contains(response.status), response.body.count <= 16 * 1024 * 1024 else {
            throw LocalAuthError("Invalid HTTP response.")
        }
        let headerPairs = try JSONSerialization.data(withJSONObject: response.headers.map { [$0.name, $0.value] })
        guard headerPairs.count <= 64 * 1024 else {
            throw LocalAuthError("HTTP headers exceeded 64 KiB.")
        }
        try checkClient(aauth_client_buffer_alloc(response.body.count, &output.pointee.body))
        try checkClient(aauth_client_buffer_alloc(headerPairs.count, &output.pointee.headers_json))
        if let bodyPtr = output.pointee.body.data, !response.body.isEmpty {
            response.body.copyBytes(to: bodyPtr, count: response.body.count)
        }
        if let headerPtr = output.pointee.headers_json.data, !headerPairs.isEmpty {
            headerPairs.copyBytes(to: headerPtr, count: headerPairs.count)
        }
        output.pointee.status = response.status
        return 0
    } catch {
        bridge.failure = error
        return -1
    }
}

private let authClockCallback: aauth_clock_callback = { _ in
    let seconds = Date().timeIntervalSince1970
    return seconds.isFinite && seconds >= 0 && seconds < Double(Int64.max) ? Int64(seconds) : 0
}

private let authCodeCallback: aauth_two_factor_callback = { context, output, capacity, written in
    guard let context, let output, let written else { return -1 }
    let bridge = Unmanaged<AuthBridge>.fromOpaque(context).takeUnretainedValue()
    do {
        guard let verification = bridge.verification else {
            throw LocalAuthError("Missing two-factor verification handler.")
        }
        let deviceID = bridge.deviceID
        let code = try bridge.activeOperation().blocking {
            try await AuthCallbackContext.$deviceID.withValue(deviceID) {
                try await verification.code()
            }
        }
        let bytes = Array(code.utf8)
        guard bytes.count <= capacity else {
            throw LocalAuthError("Verification code is too long.")
        }
        for (index, byte) in bytes.enumerated() {
            output[index] = CChar(bitPattern: byte)
        }
        written.pointee = bytes.count
        return 0
    } catch {
        bridge.failure = error
        return -1
    }
}

private let authPhoneCallback: aauth_phone_selection_callback = { context, input, selected in
    guard let context, let input, let selected else { return -1 }
    let bridge = Unmanaged<AuthBridge>.fromOpaque(context).takeUnretainedValue()
    do {
        guard let selectPhone = bridge.verification?.selectPhone else {
            throw LocalAuthError("Missing SMS phone selection handler.")
        }
        let phones = try JSONDecoder().decode(
            [LocalAuthPhone].self,
            from: Data(String(cString: input).utf8)
        )
        let deviceID = bridge.deviceID
        selected.pointee = try bridge.activeOperation().blocking {
            try await AuthCallbackContext.$deviceID.withValue(deviceID) {
                try await selectPhone(phones)
            }
        }
        return 0
    } catch {
        bridge.failure = error
        return -1
    }
}
