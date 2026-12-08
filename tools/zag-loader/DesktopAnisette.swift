import Foundation
import ZagAppleAuth

// Keep the identity consistent with ZagAppleAuthPlatform.macLegacy.
let identity = [
    "X-MMe-Client-Info": "<MacBookPro13,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>",
    "User-Agent": "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0",
]

/// One request's session delegate: refuses redirects and records whether the
/// request reused a connection, its protocol, duration and transaction count,
/// as Zag Store's ZagAppleAuthTransport does.
private final class RequestDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private(set) var facts: [String] = []
    let metricsReady = DispatchSemaphore(value: 0)

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        if let last = metrics.transactionMetrics.last {
            facts.append(last.isReusedConnection ? "reused" : "new")
            if let name = last.networkProtocolName, name.count <= 16,
               name.allSatisfy({ $0.isLetter || $0.isNumber || "/.-".contains($0) }) { facts.append(name) }
        }
        facts.append("tx \(metrics.transactionMetrics.count)")
        facts.append("\(Int((metrics.taskInterval.duration * 1000).rounded())) ms")
        metricsReady.signal()
    }
}

final class ProvisioningTransport: NSObject, @unchecked Sendable {
    let allowed: Bool
    private(set) var count = 0
    private(set) var networkHint: String?
    /// Each attempted request: operation, status, content type, size,
    /// Retry-After and connection facts. Nothing from a body or header beyond those.
    private(set) var trace: [String] = []
    static let operations = ["lookup", "start-provisioning", "finish-provisioning"]
    /// Test hook: adjusts each per-request session configuration.
    private let configure: ((URLSessionConfiguration) -> Void)?
    init(allowed: Bool, configure: ((URLSessionConfiguration) -> Void)? = nil) {
        self.allowed = allowed
        self.configure = configure
    }

    /// A fresh session, and so a fresh connection (HTTP/1.1 or HTTP/2), for
    /// each attempt. gsa.apple.com answers only two requests per connection and
    /// the third with HTTP 503 text/html, so a shared session failed
    /// provisioning at finish. Matches Zag Store's ZagAppleAuthTransport.
    private func makeSession(delegate: RequestDelegate) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 25
        configure?(config)
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    /// A short, plain header value, or nil.
    static func plain(_ value: String?) -> String? {
        guard let text = value?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces),
              !text.isEmpty, text.count <= 40,
              text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || " ,:/+.-".contains($0)) }) else { return nil }
        return text
    }

    /// "start-provisioning 503 (text/html, 190 B, new, http/1.1, tx 1, 55 ms)"
    static func entry(operation: String, status: Int, contentType: String?, retryAfter: String?,
                      bytes: Int, connection: [String]) -> String {
        var meta: [String] = []
        if let type = plain(contentType) { meta.append(type) }
        if let wait = plain(retryAfter) { meta.append("retry-after \(wait)") }
        meta.append("\(bytes) B")
        meta += connection
        return "\(operation) \(status) (\(meta.joined(separator: ", ")))"
    }

    func request(_ url: URL, method: String, headers: [String: String], body: Data?) -> (Int, Data, [[String]])? {
        guard allowed, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == "gsa.apple.com", parts.port == nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        let sequence = [
            ("GET", ["/grandslam/GsService2/lookup"]),
            ("POST", ["/grandslam/MidService/startProvisioning", "/grandslam/MidService/startMachineProvisioning"]),
            ("POST", ["/grandslam/MidService/finishProvisioning", "/grandslam/MidService/finishMachineProvisioning"]),
        ]
        guard count < sequence.count, sequence[count].0 == method,
              sequence[count].1.contains(parts.percentEncodedPath) else { return nil }
        let operation = Self.operations[count]
        count += 1
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.allHTTPHeaderFields = headers
        request.httpBody = method == "GET" ? nil : body
        // Only the read-only discovery GET can be retried. Never replay an
        // uncertain provisioning POST or change providers/account identity.
        let maximumAttempts = method == "GET" ? 2 : 1
        for attempt in 0..<maximumAttempts {
            let pending = Response()
            let semaphore = DispatchSemaphore(value: 0)
            let delegate = RequestDelegate()
            let session = makeSession(delegate: delegate)
            let task = session.dataTask(with: request) { data, response, error in
                defer { semaphore.signal() }
                if let error {
                    pending.failure = DesktopNetworkError.transportMessage(error)
                    if let urlError = error as? URLError {
                        pending.retryable = [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(urlError.code)
                    }
                    return
                }
                guard let response = response as? HTTPURLResponse, let data,
                      data.count <= 1024 * 1024 else {
                    pending.failure = "Apple returned an invalid provisioning response."
                    return
                }
                if response.statusCode != 200 {
                    pending.failure = DesktopNetworkError.httpMessage(response.statusCode, release: false)
                    // A 503 on a fresh connection is Apple's answer: not retried.
                    pending.retryable = [502, 504].contains(response.statusCode)
                }
                let headers = response.allHeaderFields.map { [String(describing: $0.key), String(describing: $0.value)] }
                pending.value = (response.statusCode, data, headers)
                pending.described = (response.value(forHTTPHeaderField: "Content-Type"),
                                     response.value(forHTTPHeaderField: "Retry-After"))
            }
            task.resume()
            session.finishTasksAndInvalidate()
            guard semaphore.wait(timeout: .now() + 28) == .success else {
                task.cancel()
                networkHint = "Apple provisioning timed out. Reconnect and retry."
                // Cancellation does not establish whether a request reached Apple.
                return nil
            }
            networkHint = pending.failure
            if let value = pending.value {
                _ = delegate.metricsReady.wait(timeout: .now() + 1)
                trace.append(Self.entry(operation: operation, status: value.0, contentType: pending.described?.0,
                                        retryAfter: pending.described?.1, bytes: value.1.count, connection: delegate.facts))
            }
            if pending.retryable && attempt + 1 < maximumAttempts {
                Thread.sleep(forTimeInterval: 1)
                continue
            }
            return pending.value
        }
        return nil
    }
}

private final class Response: @unchecked Sendable {
    // Written by the completion handler and read only after the semaphore is signaled.
    var value: (Int, Data, [[String]])?
    var failure: String?
    var retryable = false
    var described: (String?, String?)?
}

func copy(_ data: Data, into buffer: inout aauth_client_buffer) -> Bool {
    guard aauth_client_buffer_alloc(data.count, &buffer) == AAUTH_OK else { return false }
    if let target = buffer.data { data.copyBytes(to: target, count: data.count) }
    return true
}

let transportCallback: @convention(c) (
    UnsafeMutableRawPointer?, UnsafePointer<aauth_http_request>?, UnsafeMutablePointer<aauth_http_response>?
) -> Int32 = { context, request, response in
    guard let context, let request, let response, let rawURL = request.pointee.url,
          let url = URL(string: String(cString: rawURL)), let method = request.pointee.method else { return 1 }
    let raw = request.pointee
    let transport = Unmanaged<ProvisioningTransport>.fromOpaque(context).takeUnretainedValue()
    let headers = raw.headers_json.flatMap {
        (try? JSONSerialization.jsonObject(with: Data(String(cString: $0).utf8))) as? [String: String]
    } ?? [:]
    let body = raw.body.map { Data(bytes: $0, count: raw.body_size) }
    guard let (status, bytes, responseHeaders) = transport.request(url, method: String(cString: method), headers: headers, body: body),
          let encoded = try? JSONSerialization.data(withJSONObject: responseHeaders) else { return 1 }
    response.pointee.status = status
    guard copy(bytes, into: &response.pointee.body),
          copy(encoded, into: &response.pointee.headers_json) else { return 1 }
    return 0
}

func output(_ object: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: object)
    FileHandle.standardOutput.write(data)
}

func run() throws -> Bool {
    guard CommandLine.arguments.count == 2,
          ["identity", "headers", "provision"].contains(CommandLine.arguments[1]) else { return false }
    let mode = CommandLine.arguments[1]
    let transport = ProvisioningTransport(allowed: mode == "provision")
    let state = FileHandle.standardInput.readDataToEndOfFile()
    guard state.count <= 1024 * 1024 else { return false }
    let overrides = String(decoding: try JSONSerialization.data(withJSONObject: identity), as: UTF8.self)
    var options = aauth_client_options(transport: transportCallback, observer: nil, clock: nil,
                                       context: Unmanaged.passUnretained(transport).toOpaque())
    var client: OpaquePointer?
    let result = withUnsafePointer(to: &options) { options in
        overrides.withCString { overrides in
            "".withCString { serial in
                state.withUnsafeBytes { state in
                    var config = aauth_client_config(directory: nil, options: options, platform: AAUTH_DEVICE_MAC,
                        mac_device: nil, iphone_device: nil, serial_number: serial, headers: nil, headers_json: overrides,
                        state: state.isEmpty ? nil : state.bindMemory(to: UInt8.self).baseAddress, state_size: state.count)
                    return aauth_client_create(&config, &client)
                }
            }
        }
    }
    guard result == AAUTH_OK, let client else { return false }
    defer { aauth_client_free(client) }
    if mode == "identity" {
        try output(["identity": identity])
        return true
    }
    let status = aauth_client_provision(client)
    guard status == AAUTH_OK else {
        var failure: [String: Any] = ["status": status.rawValue, "requests": transport.count]
        if let hint = transport.networkHint { failure["network_hint"] = hint }
        if !transport.trace.isEmpty { failure["trace"] = transport.trace.joined(separator: " > ") }
        try output(failure)
        return true
    }
    var headers = aauth_client_buffer()
    var snapshot = aauth_client_buffer()
    defer {
        aauth_client_buffer_free(&headers)
        aauth_client_buffer_free(&snapshot)
    }
    guard aauth_client_headers(client, &headers) == AAUTH_OK, let headerBytes = headers.data,
          aauth_client_state(client, &snapshot) == AAUTH_OK, let stateBytes = snapshot.data,
          let values = try JSONSerialization.jsonObject(with: Data(bytes: headerBytes, count: headers.size)) as? [String: String]
    else { return false }
    var provisioned: [String: Any] = ["headers": values, "state": Data(bytes: stateBytes, count: snapshot.size).base64EncodedString()]
    if !transport.trace.isEmpty { provisioned["trace"] = transport.trace.joined(separator: " > ") }
    try output(provisioned)
    return true
}

do {
    if try !run() { exit(1) }
} catch {
    exit(1)
}
