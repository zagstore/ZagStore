// Research-only authenticated probe candidates. Never use a discovered remote host.
struct ProbeInterface {
    let name: String
    let address: String
    let isIPv6: Bool
}

struct ProbeEndpoint: Equatable {
    let label: String
    let endpoint: String
}

enum ProbeEndpoints {
    static func candidates(port: Int, entries: [ProbeInterface], scopeIndex: (String) -> UInt32) -> [ProbeEndpoint] {
        guard let port = UInt16(exactly: port), port != 0 else { return [] }
        var result: [ProbeEndpoint] = []
        func add(_ label: String, _ endpoint: String) {
            if !result.contains(where: { $0.endpoint == endpoint }) {
                result.append(ProbeEndpoint(label: label, endpoint: endpoint))
            }
        }
        add("IPv4 loopback", "127.0.0.1:\(port)")
        add("IPv6 loopback", "[::1]:\(port)")
        for name in ["lo0", "en0"] {
            if name == "en0", let wifi = entries.first(where: { $0.name == name && !$0.isIPv6 }) {
                add("Own Wi-Fi IPv4 (en0)", "\(wifi.address):\(port)")
            }
            if let entry = entries.first(where: { $0.name == name && $0.isIPv6 && $0.address.lowercased().hasPrefix("fe80:") }) {
                let scope = scopeIndex(name)
                let bare = entry.address.split(separator: "%", maxSplits: 1).first.map(String.init) ?? ""
                if scope != 0 && !bare.isEmpty {
                    add("Own link-local IPv6 (\(name))", "[\(bare)%\(scope)]:\(port)")
                }
            }
        }
        if entries.contains(where: { $0.name.hasPrefix("utun") && !$0.isIPv6 && $0.address.hasPrefix("10.7.") }) {
            add("LocalDevVPN control", "10.7.0.1:\(port)")
        }
        return result
    }
}
