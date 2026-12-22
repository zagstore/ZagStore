#!/bin/bash
# No Keychain imports. Keys exist only in this private throwaway directory.
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -subj /CN=ProbeFixture -days 1 \
    -keyout "$dir/test.pem" -out "$dir/public.pem" >/dev/null 2>&1
openssl pkcs12 -export -inkey "$dir/test.pem" -in "$dir/public.pem" -passout pass:fixture -out "$dir/test.p12"
openssl pkcs8 -topk8 -nocrypt -in "$dir/test.pem" -outform DER -out "$dir/test.der"
cat >"$dir/main.swift" <<'SWIFT'
import Foundation

func expect(_ data: Data, _ ext: String, _ flagged: Bool, _ name: String) {
    let actual = CredentialCheck.classify(data, extension: ext)
    guard (actual != nil) == flagged else { print("FAIL: \(name)"); exit(1) }
    print("PASS: \(name)")
}
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
func fixture(_ name: String) throws -> Data { try Data(contentsOf: dir.appendingPathComponent(name)) }
let cert = try fixture("public.pem"), key = try fixture("test.pem")
expect(cert + cert, "pem", false, "public CA bundle")
expect(cert + key, "pem", true, "mixed public and private PEM")
expect(key, "", true, "unlabelled PEM")
expect(Data(repeating: 0, count: 5 << 20) + key, "dylib", true, "key embedded after 5 MiB")
expect(try fixture("test.p12"), "", true, "renamed PKCS#12")
expect(try fixture("test.der"), "bin", true, "PKCS#8 private key")
expect(Data("PRIVATE KEY\0HostPrivateKey\0LCCertificatePassword\0-----BEGIN PRIVATE KEY-----\0-----END PRIVATE KEY-----".utf8), "", false, "compiled search literals")
expect(Data("incomplete".utf8), "pem", true, "unknown PEM")
expect(Data("{}".utf8), "pfx", true, "archive extension")
for field in ["LCCertificateData", "LCCertificatePassword", "AppleIDPassword", "HostPrivateKey", "DevicePrivateKey", "appleIDToken", "anisetteProvisioning"] {
    let data = try PropertyListSerialization.data(fromPropertyList: ["nested": [[field: Data("fixture".utf8)]]], format: .binary, options: 0)
    expect(data, "plist", true, "synthetic \(field) field")
}
expect(Data(#"{"accountIdentifier":"fixture","token":"dummy","expiresAt":1}"#.utf8), "json", true, "account session")
expect(Data(#"{"LCCertificateTeamId":"fixture","token":"unrelated"}"#.utf8), "json", false, "public team metadata")
let folder = dir.appendingPathComponent("scan")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("test.pem"))
try cert.write(to: folder.appendingPathComponent("public.pem"))
let clean = CredentialScan.inspect(folder)
guard clean.checked == 1, clean.findings.isEmpty, clean.gaps.isEmpty else { exit(1) }
print("PASS: public file scanned and symlink skipped")
try (Data(repeating: 0, count: 9 << 20) + key).write(to: folder.appendingPathComponent("large"))
let mixed = CredentialScan.inspect(folder)
guard mixed.checked == 2, mixed.findings == ["Private key block"], mixed.gaps.isEmpty else { exit(1) }
print("PASS: large-file scan reports a category only")
for path in CommandLine.arguments.dropFirst(2) {
    let file = URL(fileURLWithPath: path)
    expect(try Data(contentsOf: file), file.pathExtension, false, "known clean device fixture")
}
SWIFT
swiftc -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$dir/modules}" ZagContainers/TestGuest/CredentialCheck.swift "$dir/main.swift" -o "$dir/check"
"$dir/check" "$dir" "$@"
