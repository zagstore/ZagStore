// Local-only IPv4 reflection. No remote endpoint, DNS or default route.
// Restrict to the two configured addresses and TCP/UDP, with no fragments.
enum LocalPacketReflection {
    static let local: [UInt8] = [10, 7, 0, 0]
    static let peer: [UInt8] = [10, 7, 0, 1]

    static func reflected(_ packet: [UInt8]) -> [UInt8]? {
        guard packet.count >= 20, packet[0] >> 4 == 4 else { return nil }
        let headerLength = Int(packet[0] & 15) * 4
        let totalLength = Int(packet[2]) * 256 + Int(packet[3])
        guard headerLength >= 20, headerLength <= totalLength,
              totalLength == packet.count,
              packet[6] & 0xBF == 0, packet[7] == 0,
              (packet[9] == 6 && totalLength >= headerLength + 20) ||
              (packet[9] == 17 && totalLength >= headerLength + 8),
              Array(packet[12..<16]) == local,
              Array(packet[16..<20]) == peer else { return nil }
        var result = packet
        result.replaceSubrange(12..<16, with: peer)
        result.replaceSubrange(16..<20, with: local)
        // Address sums are unchanged, so IPv4 and transport checksums remain valid.
        return result
    }
}
