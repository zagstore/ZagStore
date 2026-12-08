import Foundation

// Offline: a URLProtocol stub answers like gsa.apple.com, 200 for the first
// two requests on a connection and 503 text/html after. Nothing leaves the host.
@main
enum DesktopAnisetteTransportTests {
    static var failures = 0
    static func check(_ condition: Bool, _ name: String) {
        print(condition ? "PASS: \(name)" : "FAIL: \(name)")
        if !condition { failures += 1 }
    }

    static let provisioning: [(String, String)] = [
        ("GET", "https://gsa.apple.com/grandslam/GsService2/lookup"),
        ("POST", "https://gsa.apple.com/grandslam/MidService/startMachineProvisioning"),
        ("POST", "https://gsa.apple.com/grandslam/MidService/finishMachineProvisioning"),
    ]

    static func run(_ transport: ProvisioningTransport) -> [Int] {
        provisioning.map { transport.request(URL(string: $0.1)!, method: $0.0, headers: [:], body: Data("<plist/>".utf8))?.0 ?? -1 }
    }

    static func main() {
        let shared = ProvisioningTransport(allowed: true, configure: { EdgeStub.attach($0, connection: "shared") })
        check(run(shared) == [200, 200, 503], "control: finish provisioning on a reused connection gets 503")

        EdgeStub.reset()
        let fresh = ProvisioningTransport(allowed: true, configure: { EdgeStub.attach($0, connection: UUID().uuidString) })
        check(run(fresh) == [200, 200, 200] && EdgeStub.connections == 3,
              "lookup, start and finish provisioning each use their own connection")
        check(fresh.trace.count == 3 && zip(fresh.trace, ProvisioningTransport.operations).allSatisfy { $0.hasPrefix("\($1) 200 (") },
              "the trace names lookup, start and finish provisioning with their status: \(fresh.trace)")
        check(shared.trace.last?.hasPrefix("finish-provisioning 503 (text/html") == true,
              "a 503 is traced with its operation and content type: \(shared.trace.last ?? "")")
        check(ProvisioningTransport.entry(operation: "start-provisioning", status: 503, contentType: "text/html; charset=utf-8",
                                          retryAfter: "120", bytes: 190, connection: ["new", "http/1.1", "tx 1", "55 ms"])
              == "start-provisioning 503 (text/html, retry-after 120, 190 B, new, http/1.1, tx 1, 55 ms)"
              && ProvisioningTransport.plain("x\"<script>") == nil,
              "trace entries keep only sanitized facts")

        EdgeStub.reset()
        EdgeStub.failEverything = true
        let unavailable = ProvisioningTransport(allowed: true, configure: { EdgeStub.attach($0, connection: UUID().uuidString) })
        let status = unavailable.request(URL(string: provisioning[0].1)!, method: "GET", headers: [:], body: nil)?.0
        check(status == 503 && EdgeStub.requests == 1, "a 503 on a fresh connection is returned, not retried")

        print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}

final class EdgeStub: URLProtocol {
    private static let lock = NSLock()
    private static var served: [String: Int] = [:]
    static var failEverything = false
    static var connections: Int { lock.withLock { served.count } }
    static var requests: Int { lock.withLock { served.values.reduce(0, +) } }
    static func reset() { lock.withLock { served = [:]; failEverything = false } }
    static func attach(_ configuration: URLSessionConfiguration, connection: String) {
        configuration.protocolClasses = [EdgeStub.self]
        configuration.httpAdditionalHeaders = ["X-Zag-Test-Connection": connection]
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let connection = request.value(forHTTPHeaderField: "X-Zag-Test-Connection") ?? "missing"
        let n = Self.lock.withLock { Self.served[connection, default: 0] += 1; return Self.served[connection]! }
        let ok = n <= 2 && connection != "missing" && !Self.failEverything
        let response = HTTPURLResponse(url: request.url!, statusCode: ok ? 200 : 503, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": ok ? "text/x-xml-plist" : "text/html"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((ok ? "<plist/>" : "<html>503</html>").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
