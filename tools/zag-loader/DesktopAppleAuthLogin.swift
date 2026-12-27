import Foundation
import ZagAppleAuth

// `zag-desktop-anisette login`: apple-auth's complete GrandSlam sign-in
// (lookup, SRP init/complete, trusted-device/SMS code, Xcode app token) with
// the saved native ADI state and the same identity as the other modes. This is
// the flow physically validated by the differential harness on 25 Dec 2026.
//
// Line protocol (JSON, one object per line):
//   in : {"email","password","state"(base64)}
//   out: {"event":"code","retry":Bool,"method":"trusted_device"|"sms","phones":[{id,display_number}]}
//        reply {"code"} | {"resend":true} | {"method":"trusted_device"} | {"method":"sms","phone":Int} | {"cancel":true}
//   out: {"event":"phones","phones":[...],"recovery":Bool}   (SMS number selection or delivery recovery)
//        reply {"phone":Int} (0 = trusted devices, recovery only) | {"cancel":true}
//   then exactly one result:
//        {"result":"session","session":{account_id,token,expires_at_ms},"trace"}
//        {"result":"rejected","apple_code":Int,"trace"} | {"result":"cancelled"|"failed","trace"[,"blocked"]}
// Resend and method changes restart the sign-in (Apple sends a new code); at
// most four sign-in attempts per run.
// The token goes only to desktop.py over this pipe. Nothing is logged; the ADI
// state is never provisioned, resynchronised or written back.

/// Refuses every redirect, as main.swift's RequestDelegate does.
private final class AuthenticationDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class AuthenticationTransport: @unchecked Sendable {
    private(set) var trace: [String] = []
    private(set) var blocked: String?
    func note(_ entry: String) { trace.append(entry) }

    private static func operation(_ body: Data?) -> String {
        guard let body, let plist = try? PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any],
              let request = plist["Request"] as? [String: Any], let op = request["o"] as? String,
              op.count <= 24, op.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return "gs" }
        return op
    }

    func request(_ url: URL, method: String, headers: [String: String], body: Data?) -> (Int, Data, [[String]])? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "https",
              parts.host == "gsa.apple.com", parts.port == nil, parts.user == nil, parts.password == nil,
              parts.fragment == nil else { blocked = "endpoint"; return nil }
        let path = parts.percentEncodedPath
        // Provisioning or resync would change the ADI profile: refused.
        guard !path.hasPrefix("/grandslam/MidService") else { blocked = "provisioning"; return nil }
        guard path.hasPrefix("/grandslam/GsService2") || path.hasPrefix("/auth") else { blocked = "path"; return nil }
        let label = path == "/grandslam/GsService2/lookup" ? "lookup"
            : path == "/grandslam/GsService2" ? Self.operation(body)
            : path.contains("securitycode") ? "verify-code" : "verify"
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.allHTTPHeaderFields = headers
        request.httpBody = method == "GET" ? nil : body
        // Fresh ephemeral session per request (single-use connection), system
        // TLS trust, no cookies, no redirects: as ProvisioningTransport.
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 25
        let delegate = AuthenticationDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let done = DispatchSemaphore(value: 0)
        var result: (Int, Data, [[String]])?
        session.dataTask(with: request) { data, response, _ in
            defer { done.signal() }
            guard let response = response as? HTTPURLResponse, let data, data.count <= 1024 * 1024 else { return }
            result = (response.statusCode, data,
                      response.allHeaderFields.map { [String(describing: $0.key), String(describing: $0.value)] })
        }.resume()
        session.finishTasksAndInvalidate()
        guard done.wait(timeout: .now() + 28) == .success, let result else {
            trace.append("\(label) no-response"); return nil
        }
        trace.append("\(label) \(result.0)")
        return result
    }
}

private func emit(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

private func readObject() -> [String: Any]? {
    guard let line = readLine(strippingNewline: true), line.utf8.count <= 2 * 1024 * 1024 else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
}

private final class CodePrompt {
    var attempts = 0
    var method = "trusted_device"
    var phones: [[String: Any]] = []
    /// Set when a callback asked for another attempt: (method, phone).
    var restart: (aauth_verification_method, Int64)?
}

private func phoneRows(_ json: UnsafePointer<CChar>) -> [[String: Any]] {
    guard let rows = (try? JSONSerialization.jsonObject(with: Data(String(cString: json).utf8))) as? [[String: Any]] else { return [] }
    return rows.prefix(20).compactMap { row in
        guard let id = (row["id"] as? NSNumber)?.int64Value, id > 0,
              let display = row["display_number"] as? String, display.count <= 40 else { return nil }
        var out: [String: Any] = ["id": id, "display_number": display]
        if let status = row["sms_delivery_status"] as? String, status.count <= 40 { out["sms_delivery_status"] = status }
        if let allows = row["allows_trusted_device"] as? Bool { out["allows_trusted_device"] = allows }
        return out
    }
}

/// Phone selection (and SMS delivery recovery). Nonzero cancels.
private let phoneCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafeMutablePointer<Int64>?) -> Int32 = {
    context, json, selected in
    guard let context, let json, let selected else { return 1 }
    let prompt = Unmanaged<CodePrompt>.fromOpaque(context).takeUnretainedValue()
    let rows = phoneRows(json)
    // Delivery recovery passes each number's delivery status; first selection does not.
    let recovery = rows.contains { $0["sms_delivery_status"] != nil }
    guard !rows.isEmpty else { return 1 }
    prompt.phones = rows.map { ["id": $0["id"]!, "display_number": $0["display_number"]!] }
    emit(["event": "phones", "phones": rows, "recovery": recovery])
    guard let reply = readObject(), let phone = (reply["phone"] as? NSNumber)?.int64Value else { return 1 }
    if phone == 0 {
        guard recovery else { prompt.restart = (AAUTH_VERIFY_TRUSTED_DEVICE, 0); return 1 }
        selected.pointee = 0          // apple-auth switches to trusted devices when Apple allows it
        prompt.method = "trusted_device"
        return 0
    }
    guard rows.contains(where: { ($0["id"] as? Int64) == phone }) else { return 1 }
    selected.pointee = phone
    prompt.method = "sms"
    return 0
}

private let authenticationTransportCallback: @convention(c) (
    UnsafeMutableRawPointer?, UnsafePointer<aauth_http_request>?, UnsafeMutablePointer<aauth_http_response>?
) -> Int32 = { context, request, response in
    guard let context, let request, let response, let rawURL = request.pointee.url,
          let url = URL(string: String(cString: rawURL)), let method = request.pointee.method else { return 1 }
    let raw = request.pointee
    let transport = Unmanaged<AuthenticationTransport>.fromOpaque(context).takeUnretainedValue()
    let headers = raw.headers_json.flatMap {
        (try? JSONSerialization.jsonObject(with: Data(String(cString: $0).utf8))) as? [String: String]
    } ?? [:]
    let body = raw.body.map { Data(bytes: $0, count: raw.body_size) }
    guard let (status, bytes, responseHeaders) = transport.request(url, method: String(cString: method), headers: headers, body: body),
          let encoded = try? JSONSerialization.data(withJSONObject: responseHeaders) else { return 1 }
    response.pointee.status = status
    guard copy(bytes, into: &response.pointee.body), copy(encoded, into: &response.pointee.headers_json) else { return 1 }
    return 0
}

/// Asks desktop.py (and so the user) for Apple's code; nonzero cancels.
private let codeCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<CChar>?, Int, UnsafeMutablePointer<Int>?) -> Int32 = {
    context, output, capacity, written in
    guard let context, let output, let written else { return 1 }
    let prompt = Unmanaged<CodePrompt>.fromOpaque(context).takeUnretainedValue()
    emit(["event": "code", "retry": prompt.attempts > 0, "method": prompt.method, "phones": prompt.phones])
    prompt.attempts += 1
    guard let reply = readObject() else { return 1 }
    if reply["resend"] as? Bool == true {
        prompt.restart = prompt.method == "sms" ? (AAUTH_VERIFY_SMS, (prompt.phones.count == 1 ? prompt.phones[0]["id"] as? Int64 : nil) ?? 0)
                                                : (AAUTH_VERIFY_TRUSTED_DEVICE, 0)
        return 1
    }
    if reply["method"] as? String == "trusted_device" { prompt.restart = (AAUTH_VERIFY_TRUSTED_DEVICE, 0); return 1 }
    if reply["method"] as? String == "sms" {
        let phone = (reply["phone"] as? NSNumber)?.int64Value ?? 0
        guard phone >= 0 else { return 1 }
        prompt.restart = (AAUTH_VERIFY_SMS, phone)
        return 1
    }
    guard let code = reply["code"] as? String, code.count == 6,
          code.allSatisfy({ $0.isASCII && $0.isNumber }), code.utf8.count < capacity else { return 1 }
    _ = code.withCString { strcpy(output, $0) }
    written.pointee = code.utf8.count
    return 0
}

func runAppleAuthLogin() -> Bool {
    guard let input = readObject(), let email = input["email"] as? String, !email.isEmpty, email.count <= 320,
          let password = input["password"] as? String, !password.isEmpty,
          let encoded = input["state"] as? String, let state = Data(base64Encoded: encoded), !state.isEmpty,
          state.count <= 1024 * 1024 else { return false }
    let transport = AuthenticationTransport()
    let prompt = CodePrompt()
    var options = aauth_client_options(
        transport: authenticationTransportCallback,
        observer: nil,
        clock: nil,
        context: Unmanaged.passUnretained(transport).toOpaque()
    )

    var client: OpaquePointer?

    let created = withUnsafePointer(to: &options) {
        createCompatibleMacClient(
            options: $0, state: state, client: &client
        )
    }
    guard created == AAUTH_OK, let client else { emit(["result": "failed", "trace": ""]); return true }
    defer { aauth_client_free(client) }

    var method = AAUTH_VERIFY_AUTOMATIC
    var phone: Int64 = 0
    var account: OpaquePointer?
    var status = AAUTH_OK
    for attempt in 0..<4 {
        prompt.restart = nil
        prompt.method = method == AAUTH_VERIFY_SMS ? "sms" : "trusted_device"
        var verification = aauth_verification_options(method: method, phone_number_id: phone, code: codeCallback,
                                                      select_phone: phoneCallback,
                                                      context: Unmanaged.passUnretained(prompt).toOpaque())
        status = email.withCString { e in password.withCString { p in
            aauth_client_login_ex(client, e, p, &verification, UInt32(AAUTH_LOGIN_RECOVER_SMS_DELIVERY), &account)
        } }
        guard status != AAUTH_OK, let (next, nextPhone) = prompt.restart, attempt < 3 else { break }
        transport.note("restart")
        (method, phone) = (next, nextPhone)
    }
    var result: [String: Any] = [:]
    if status == AAUTH_OK, let account {
        defer { aauth_account_session_free(account) }   // never saved by the helper
        var buffer = aauth_client_buffer()
        defer { aauth_client_buffer_free(&buffer) }
        if aauth_client_developer_session(client, account, &buffer) == AAUTH_OK, let bytes = buffer.data,
           let session = (try? JSONSerialization.jsonObject(with: Data(bytes: bytes, count: buffer.size))) as? [String: Any],
           session["account_id"] is String, session["token"] is String, session["expires_at_ms"] is NSNumber {
            result = ["result": "session", "session": session]
        } else {
            result = ["result": "failed"]
        }
    } else if prompt.restart != nil {
        result = ["result": "cancelled"]
    } else if let message = aauth_client_last_error().map({ String(cString: $0) }),
              let range = message.range(of: #"code -?\d+"#, options: .regularExpression),
              let code = Int(message[range].dropFirst(5)) {
        result = ["result": "rejected", "apple_code": code]
    } else {
        result = ["result": prompt.attempts > 0 ? "cancelled" : "failed"]
    }
    result["trace"] = transport.trace.joined(separator: " > ")
    if let blocked = transport.blocked { result["blocked"] = blocked }
    emit(result)
    return true
}
