let entries = [
    ProbeInterface(name: "lo0", address: "fe80::1%lo0", isIPv6: true),
    ProbeInterface(name: "en0", address: "192.168.1.20", isIPv6: false),
    ProbeInterface(name: "en0", address: "fe80::1234%en0", isIPv6: true),
    ProbeInterface(name: "pdp_ip0", address: "10.0.0.5", isIPv6: false),
    ProbeInterface(name: "utun4", address: "10.7.0.0", isIPv6: false),
]
let expected = ["127.0.0.1:49152", "[::1]:49152", "[fe80::1%1]:49152", "192.168.1.20:49152", "[fe80::1234%4]:49152", "10.7.0.1:49152"]
let scope: (String) -> UInt32 = { $0 == "lo0" ? 1 : 4 }
precondition(ProbeEndpoints.candidates(port: 49152, entries: entries, scopeIndex: scope).map(\.endpoint) == expected)
precondition(ProbeEndpoints.candidates(port: 49152, entries: entries.filter { !$0.name.hasPrefix("utun") }, scopeIndex: scope).map(\.endpoint) == Array(expected.dropLast()))
precondition(ProbeEndpoints.candidates(port: 49152, entries: entries, scopeIndex: { _ in 0 }).map(\.endpoint) == [expected[0], expected[1], expected[3], expected[5]])
precondition(ProbeEndpoints.candidates(port: 49152, entries: [], scopeIndex: scope).map(\.endpoint) == Array(expected.prefix(2)))
for port in [-1, 0, 65536, Int.max] { precondition(ProbeEndpoints.candidates(port: port, entries: entries, scopeIndex: scope).isEmpty) }
print("PASS: candidate ordering, scoped IPv6, VPN on/off, missing interfaces, invalid ports")
