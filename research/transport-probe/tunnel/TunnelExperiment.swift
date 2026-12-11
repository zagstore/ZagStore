import Foundation

struct TunnelExperiment: Codable, Equatable {
    enum Route: String, Codable, CaseIterable {
        case baseline, excludeDefault
    }
    enum MTU: String, Codable, CaseIterable {
        case fixed1500, system
    }
    var route: Route = .baseline
    var mtu: MTU = .fixed1500

    var providerConfiguration: [String: String] {
        ["routeMode": route.rawValue, "mtuMode": mtu.rawValue]
    }

    init() {}
    init?(configuration: [String: Any]?) {
        let config = configuration ?? [:]
        if let value = config["routeMode"] {
            guard let text = value as? String, let mode = Route(rawValue: text) else { return nil }
            route = mode
        }
        if let value = config["mtuMode"] {
            guard let text = value as? String, let mode = MTU(rawValue: text) else { return nil }
            mtu = mode
        }
    }
}

struct TunnelDiagnostics: Codable, Equatable {
    static let request = Data("zag-probe-tunnel-stats-v1".utf8)
    let experiment: TunnelExperiment
    private(set) var batches: UInt64 = 0
    private(set) var received: UInt64 = 0
    private(set) var reflected: UInt64 = 0
    private(set) var dropped: UInt64 = 0
    private(set) var reflectedBytes: UInt64 = 0
    private(set) var rejectedWrites: UInt64 = 0

    mutating func record(received count: Int, reflected accepted: Int,
                         bytes: Int, writeSucceeded: Bool) {
        precondition(count >= accepted && accepted >= 0 && bytes >= 0)
        batches &+= 1
        received &+= UInt64(count)
        reflected &+= UInt64(accepted)
        dropped &+= UInt64(count - accepted)
        reflectedBytes &+= UInt64(bytes)
        if accepted > 0 && !writeSucceeded { rejectedWrites &+= 1 }
    }
}
