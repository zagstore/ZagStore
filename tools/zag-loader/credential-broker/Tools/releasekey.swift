// Zag release key tool (Ed25519). The private key never enters the repository.
//   releasekey new <private-key-file> <public-key-file>
//   releasekey sign-caller <private-key-file> <App.app>      (after the final codesign of the app)
//   releasekey sign-successor <private-key-file> <broker>   (a new broker that must inherit the vault)
import CryptoKit
import Foundation
import Security

/// Architectures in a Mach-O file (thin or universal): "arm64", "x86_64".
func machArchitectures(_ path: String) -> [String] {
    guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
    defer { try? handle.close() }
    let header = handle.readData(ofLength: 4096)
    guard header.count >= 8 else { return [] }
    func word(_ offset: Int, big: Bool) -> UInt32 {
        guard offset + 4 <= header.count else { return 0 }
        let value = header.subdata(in: offset..<offset + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        return big ? UInt32(bigEndian: value) : UInt32(littleEndian: value)
    }
    func name(_ type: UInt32) -> String? { type == 0x0100000c ? "arm64" : type == 0x01000007 ? "x86_64" : nil }
    switch word(0, big: true) {
    case 0xcafebabe:
        let count = Int(word(4, big: true))
        guard count <= 8 else { return [] }
        return (0..<count).compactMap { name(word(8 + 20 * $0, big: true)) }
    case 0xcffaedfe:
        return name(word(4, big: false)).map { [$0] } ?? []
    default:
        return []
    }
}

func hashes(_ path: String, universal: Bool) -> String {
    var parts: [String] = []
    var executable = path
    if path.hasSuffix(".app"), let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"),
       let name = info["CFBundleExecutable"] as? String { executable = path + "/Contents/MacOS/" + name }
    let present = machArchitectures(executable)
    guard !present.isEmpty, !universal || Set(present) == ["arm64", "x86_64"] else {
        fail("\(path): \(universal ? "must be universal (arm64 + x86_64)" : "no arm64 or x86_64 code")")
    }
    for arch in ["arm64", "x86_64"] where present.contains(arch) {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPathAndAttributes(URL(fileURLWithPath: path) as CFURL, [],
                  [kSecCodeAttributeArchitecture as String: arch] as CFDictionary, &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), nil) == errSecSuccess
        else { fail("\(path): not a validly signed binary or app") }
        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        guard let details = info as? [String: Any], let unique = details[kSecCodeInfoUnique as String] as? Data,
              let flags = details[kSecCodeInfoFlags as String] as? UInt32, flags & 0x10000 != 0
        else { fail("\(path): must be signed with the hardened runtime (--options runtime)") }
        parts.append(arch + ":" + unique.map { String(format: "%02x", $0) }.joined())
    }
    return parts.joined(separator: ";")
}
func fail(_ message: String) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(1) }
func key(_ path: String) -> Curve25519.Signing.PrivateKey {
    guard let data = FileManager.default.contents(atPath: path), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data)
    else { fail("Cannot read the release private key") }
    return key
}
let a = CommandLine.arguments
if a.count == 4 && a[1] == "new" {
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath: a[2], contents: key.rawRepresentation, attributes: [.posixPermissions: 0o600])
    else { fail("Cannot write the private key") }
    try! (key.publicKey.rawRepresentation.base64EncodedString() + "\n").write(toFile: a[3], atomically: true, encoding: .utf8)
} else if a.count == 4 && a[1] == "sign-caller" {
    let signature = try! key(a[2]).signature(for: Data("zag-caller-v1|\(hashes(a[3], universal: false))".utf8))
    let directory = a[3] + "/Contents/Resources/ZagRelease.lproj"
    try! FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try! (signature.base64EncodedString() + "\n").write(toFile: directory + "/locversion.plist", atomically: true, encoding: .utf8)
} else if a.count == 4 && a[1] == "sign-successor" {
    let signature = try! key(a[2]).signature(for: Data("zag-broker-successor-v2|\(hashes(a[3], universal: true))".utf8))
    try! signature.write(to: URL(fileURLWithPath: a[3] + ".successor-signature"))
} else { fail("usage: releasekey new <private> <public> | sign-caller <private> <App.app> | sign-successor <private> <broker>") }
