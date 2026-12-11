import Foundation

// Host tests for Zag VPN's configuration, validation and reflection rule.
var failures = 0
var passes = 0
func check(_ condition: Bool, _ name: String, line: Int = #line) {
	if condition { passes += 1 } else { failures += 1; print("FAIL [\(line)]: \(name)") }
}

func packet(src: [UInt8], dst: [UInt8], proto: UInt8 = 6, payload: Int = 20, ihl: UInt8 = 5, flags: UInt8 = 0x40, fragment: UInt8 = 0) -> [UInt8] {
	let header = Int(ihl) * 4
	let total = header + payload
	var p = [UInt8](repeating: 0, count: total)
	p[0] = 0x40 | ihl
	p[2] = UInt8(total >> 8); p[3] = UInt8(total & 0xFF)
	p[6] = flags; p[7] = fragment
	p[8] = 64; p[9] = proto
	p.replaceSubrange(12..<16, with: src)
	p.replaceSubrange(16..<20, with: dst)
	for i in header..<total { p[i] = UInt8(truncatingIfNeeded: i &* 7) }
	return p
}

// MARK: CIDR parsing
check(ZagIPv4CIDR("10.7.0.1/32")?.description == "10.7.0.1/32", "parse /32")
check(ZagIPv4CIDR("10.7.0.1", defaultPrefix: 32)?.prefix == 32, "default prefix")
check(ZagIPv4CIDR("10.7.0.1") == nil, "prefix required without default")
for bad in ["", "10.7.0", "10.7.0.1.2", "10.7.0.256/32", "010.7.0.1/32", "10.7.0.1/33", "10.7.0.1/", "10.7.0.1/032", "a.b.c.d/32", "10.7.0.1/3a", " 10.7. 0.1/32", "10.7.0.-1/32"] {
	check(ZagIPv4CIDR(bad) == nil, "rejects \(bad)")
}
let net = ZagIPv4CIDR("10.7.0.5/24")!
check(net.network == "10.7.0.0" && net.mask == "255.255.255.0" && !net.isCanonical, "network and mask")
check(ZagIPv4CIDR("10.7.0.0/24")!.isCanonical, "canonical base")
check(net.contains(ZagIPv4CIDR("10.7.0.200/32")!.value) && !net.contains(ZagIPv4CIDR("10.7.1.1/32")!.value), "contains")
check(ZagIPv4CIDR("192.168.1.0/24")!.overlaps(ZagIPv4CIDR("192.168.1.77/32")!), "overlap")
check(!ZagIPv4CIDR("192.168.1.0/24")!.overlaps(ZagIPv4CIDR("192.168.2.1/32")!), "no overlap")

// MARK: Standard configuration and provider dictionary
let standard = ZagVPNConfiguration.standard
check(standard.interface.description == "10.7.0.0/32" && standard.device.description == "10.7.0.1/32", "validated baseline addresses")
check(standard.route == .excludeDefault && standard.mtu == .fixed(1500), "validated baseline route and MTU")
check(standard.validate().isValid && standard.validate().warnings.isEmpty, "baseline is valid without warnings")
check(ZagVPNConfiguration(providerConfiguration: standard.providerConfiguration) == standard, "round trip")
check(ZagVPNConfiguration(providerConfiguration: nil) == standard, "nil decodes to baseline")
check(ZagVPNConfiguration(providerConfiguration: ["routeMode": "excludeDefault", "mtuMode": "fixed1500"]) == standard, "v1 dictionary decodes to baseline")
check(ZagVPNConfiguration(providerConfiguration: ["routeMode": "baseline", "mtuMode": "system"])?.route == .deviceRouteOnly, "v1 baseline route")
check(ZagVPNConfiguration(providerConfiguration: ["mtuMode": "fixed9999"]) == nil, "MTU out of range rejected")
check(ZagVPNConfiguration(providerConfiguration: ["routeMode": "nope"]) == nil, "unknown route rejected")
check(ZagVPNConfiguration(providerConfiguration: ["device": 5]) == nil, "non-string rejected")
check(ZagVPNConfiguration(providerConfiguration: ["device": "10.7.0.1"]) == nil, "device without prefix rejected")
var custom = standard
custom.interface = ZagIPv4CIDR("10.8.1.1/32")!
custom.device = ZagIPv4CIDR("10.8.0.9/24")!
custom.mtu = .fixed(1400)
check(ZagVPNConfiguration(providerConfiguration: custom.providerConfiguration) == custom, "custom round trip")

// MARK: Validation
func errors(_ c: ZagVPNConfiguration, _ env: ZagVPNConfiguration.Environment = .init()) -> [ZagVPNConfiguration.Issue.Field] { c.validate(in: env).errors.map(\.field) }
check(custom.validate().isValid, "custom intermediate address valid when allowed")
var strict = custom; strict.allowIntermediateAddresses = false
check(errors(strict).contains(.device), "intermediate address rejected when not allowed")
var same = standard; same.device = ZagIPv4CIDR("10.7.0.0/32")!
check(errors(same).contains(.device), "identical addresses rejected")
var publicAddress = standard; publicAddress.device = ZagIPv4CIDR("8.8.8.8/32")!
check(errors(publicAddress).contains(.device), "public device address rejected")
var loop = standard; loop.interface = ZagIPv4CIDR("127.0.0.2/32")!
check(errors(loop).contains(.interface), "loopback interface rejected")
var wide = standard; wide.device = ZagIPv4CIDR("10.0.0.0/8")!
check(errors(wide).contains(.device), "routes broader than /16 rejected")
var broadcast = standard; broadcast.device = ZagIPv4CIDR("10.7.0.255/24")!
check(errors(broadcast).contains(.device), "broadcast rejected")
var mtu = standard; mtu.mtu = .fixed(1000)
check(errors(mtu).contains(.mtu), "small MTU rejected")
mtu.mtu = .system
check(mtu.validate().isValid && mtu.validate().warnings.contains { $0.field == .mtu }, "system MTU warns")
var lan = standard; lan.device = ZagIPv4CIDR("192.168.1.0/24")!
check(errors(lan, .init(physicalNetworks: [ZagIPv4CIDR("192.168.1.20/24")!])).contains(.general), "overlap with attached network rejected")
check(errors(custom, .init(legacyTransport: true)).contains(.device), "legacy transport needs 10.7.0.1")
check(standard.validate(in: .init(legacyTransport: true)).isValid, "baseline valid on legacy transport")
var route = standard; route.route = .deviceRouteOnly
check(route.validate().isValid && !route.validate().warnings.isEmpty, "device-route-only warns")

// MARK: Reflection
let reflector = ZagVPNReflector(standard)
let local: [UInt8] = [10, 7, 0, 0], peer: [UInt8] = [10, 7, 0, 1]
for proto: UInt8 in [6, 17] {
	let input = packet(src: local, dst: peer, proto: proto)
	let output = reflector.reflect(input)
	check(output?.proto == proto, "reflects proto \(proto)")
	check(output.map { Array($0.packet[12..<16]) == peer && Array($0.packet[16..<20]) == local } == true, "swaps addresses \(proto)")
	check(output.map { Array($0.packet[20...]) == Array(input[20...]) && $0.packet[0..<12] == input[0..<12] } == true, "payload and header otherwise unchanged \(proto)")
	// Byte-identical to the physically validated Probe reflector.
	check(output?.packet == LocalPacketReflection.reflected(input), "matches Probe 0.3.6 reflector \(proto)")
}
check(reflector.reflect(packet(src: local, dst: peer, proto: 1, payload: 8)) == nil, "ICMP dropped")
check(reflector.reflect(packet(src: peer, dst: local)) == nil, "reverse direction dropped")
check(reflector.reflect(packet(src: [10, 7, 0, 9], dst: peer)) == nil, "foreign source dropped")
check(reflector.reflect(packet(src: local, dst: [10, 7, 0, 2])) == nil, "outside /32 dropped")
check(reflector.reflect(packet(src: local, dst: peer, fragment: 1)) == nil, "fragment dropped")
check(reflector.reflect(packet(src: local, dst: peer, flags: 0x20)) == nil, "more-fragments dropped")
check(reflector.reflect(packet(src: local, dst: peer, payload: 10)) == nil, "short TCP dropped")
var truncated = packet(src: local, dst: peer); truncated.removeLast()
check(reflector.reflect(truncated) == nil, "length mismatch dropped")
check(reflector.reflect([0x60] + [UInt8](repeating: 0, count: 39)) == nil, "IPv6 dropped")
check(reflector.reflect(packet(src: local, dst: peer, ihl: 6)) != nil, "options header accepted")
let customReflector = ZagVPNReflector(custom)
check(customReflector.reflect(packet(src: [10, 8, 1, 1], dst: [10, 8, 0, 9])) != nil, "custom device reflected")
check(customReflector.reflect(packet(src: [10, 8, 1, 1], dst: [10, 8, 0, 77])) != nil, "custom device network reflected")
check(customReflector.reflect(packet(src: [10, 8, 1, 1], dst: [10, 8, 1, 9])) == nil, "outside custom network dropped")
check(customReflector.reflect(packet(src: local, dst: peer)) == nil, "standard addresses not reflected by custom config")

// MARK: Statistics
var stats = ZagVPNProviderStatistics()
stats.record(received: [60, 40, 100], reflected: [(60, 6), (40, 17)], writeSucceeded: false, at: Date(timeIntervalSince1970: 5))
check(stats.packetsIn == 3 && stats.packetsReflected == 2 && stats.packetsDropped == 1, "packet counts")
check(stats.bytesIn == 200 && stats.bytesReflected == 100 && stats.tcpPackets == 1 && stats.udpPackets == 1, "byte and protocol counts")
check(stats.rejectedWrites == 1 && stats.lastPacketAt == Date(timeIntervalSince1970: 5), "rejected writes and activity")

print("ZagVPN tunnel tests: \(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
