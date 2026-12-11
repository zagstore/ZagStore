import Foundation

func packet(proto: UInt8 = 6, length: Int = 40) -> [UInt8] {
    var p = [UInt8](repeating: 0, count: length)
    p[0] = 0x45
    p[2] = UInt8(length >> 8)
    p[3] = UInt8(length & 255)
    p[6] = 0x40
    p[9] = proto
    p.replaceSubrange(12..<16, with: LocalPacketReflection.local)
    p.replaceSubrange(16..<20, with: LocalPacketReflection.peer)
    return p
}
let tcp = packet()
let udp = packet(proto: 17, length: 28)
for p in [tcp, udp] {
    guard let reflected = LocalPacketReflection.reflected(p) else { fatalError("valid packet rejected") }
    precondition(Array(reflected[12..<16]) == LocalPacketReflection.peer)
    precondition(Array(reflected[16..<20]) == LocalPacketReflection.local)
    precondition(reflected[0..<12] == p[0..<12] && reflected[20...] == p[20...])
    precondition(LocalPacketReflection.reflected(reflected) == nil)
}
var other = tcp
other[19] = 2
precondition(LocalPacketReflection.reflected(other) == nil)
var fragment = tcp
fragment[6] = 0x20
precondition(LocalPacketReflection.reflected(fragment) == nil)
fragment[6] = 0
fragment[7] = 1
precondition(LocalPacketReflection.reflected(fragment) == nil)
precondition(LocalPacketReflection.reflected(packet(proto: 1)) == nil)
precondition(LocalPacketReflection.reflected(Array(tcp.dropLast())) == nil)
precondition(LocalPacketReflection.reflected(packet(length: 39)) == nil)
precondition(LocalPacketReflection.reflected(packet(proto: 17, length: 27)) == nil)
precondition(LocalPacketReflection.reflected([]) == nil)
print("PASS: local-only packet reflection, direction, checksums unchanged, malformed and unrelated traffic rejected")
