import Foundation

// Build 16: configuration-aware updates. Compiled with the shipping
// ZagUpdateMetadataV2.swift and ZagInstalledEdition.swift.
var failures = 0
func check(_ ok: Bool, _ label: String) { print(ok ? "PASS:" : "FAIL:", label); if !ok { failures += 1 } }

func payload(_ url: String, sha: String = String(repeating: "a", count: 64), seq: Int = 24, build: String = "16") throws -> ZagUpdateMetadataV2.Payload {
	let json: [String: Any] = ["schema": 2, "appId": "app.zagstore.ios", "channel": "beta", "sequence": seq,
		"version": "1.1.0", "build": build, "minimumIOSVersion": "16.4", "ipaURL": url, "sha256": sha,
		"releaseNotes": "notes", "publishedAt": "2026-12-22T00:00:00Z", "expiresAt": "2026-12-29T00:00:00Z"]
	return try JSONDecoder().decode(ZagUpdateMetadataV2.Payload.self, from: JSONSerialization.data(withJSONObject: json))
}
let base = "https://github.com/zagorskey/zag-store-releases/releases/download/v1.1.0-beta.3/ZagStore-1.1.0-beta.3"
let primary = try payload(base + ".ipa")
func accepts(_ c: ZagUpdateMetadataV2.Payload, _ suffix: String) -> Bool {
	(try? ZagUpdateMetadataV2.validateCompanion(c, primary: primary, suffix: suffix)) != nil
}
let b = String(repeating: "b", count: 64)
for suffix in ["-vpn", "-containers", "-containers-vpn"] {
	check(accepts(try payload(base + suffix + ".ipa", sha: b), suffix), "companion \(suffix) of the same release accepted")
}
check((try? ZagUpdateMetadataV2.validateVPNCompanion(try payload(base + "-vpn.ipa", sha: b), primary: primary)) != nil,
	"Build 15 VPN rule unchanged (validateVPNCompanion)")
check(!accepts(try payload(base + "-vpn.ipa", sha: b), "-containers"), "VPN asset refused as the Containers edition")
check(!accepts(try payload(base + "-containers.ipa", sha: b), "-containers-vpn"), "Containers asset refused as Containers + VPN")
check(!accepts(try payload(base + "-containers.ipa"), "-containers"), "companion with the primary's digest refused")
check(!accepts(try payload(base + "-containers.ipa", sha: b, seq: 25), "-containers"), "different sequence refused")
check(!accepts(try payload(base + "-containers.ipa", sha: b, build: "17"), "-containers"), "different build refused")
check(!accepts(try payload(base + "-beta.ipa", sha: b), "-beta"), "unknown suffix refused")
check(!accepts(try payload(base + ".ipa", sha: b), ""), "empty suffix refused")

check(ZagInstalledEdition.suffix(containers: false, vpn: false) == "", "Standard suffix")
check(ZagInstalledEdition.suffix(containers: false, vpn: true) == "-vpn", "VPN suffix")
check(ZagInstalledEdition.suffix(containers: true, vpn: false) == "-containers", "Containers suffix")
check(ZagInstalledEdition.suffix(containers: true, vpn: true) == "-containers-vpn", "Containers + VPN suffix")

let group = "group.app.zagstore.runtime.ABCDE12345"
check(ZagInstalledEdition.grantsContainers(["get-task-allow": true, "com.apple.security.application-groups": [group]], runtimeGroup: group),
	"development profile with the runtime group keeps Containers")
check(!ZagInstalledEdition.grantsContainers(["get-task-allow": false, "com.apple.security.application-groups": [group]], runtimeGroup: group),
	"distribution profile (no get-task-allow) refused")
check(!ZagInstalledEdition.grantsContainers(["get-task-allow": true, "com.apple.security.application-groups": ["group.zunbengege.top"]], runtimeGroup: group),
	"profile without the runtime group refused")
check(!ZagInstalledEdition.grantsContainers(["get-task-allow": true, "com.apple.security.application-groups": ["group.app.zagstore.runtime.*"]], runtimeGroup: group),
	"wildcard group refused")
check(!ZagInstalledEdition.grantsContainers(nil, runtimeGroup: group), "unreadable profile refused")

// Bundle layout: the real LiveProcess layout, a lookalike and a symlink.
let fm = FileManager.default
let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
func writePlist(_ dict: [String: Any], _ dir: URL) throws {
	try fm.createDirectory(at: dir, withIntermediateDirectories: true)
	try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0).write(to: dir.appendingPathComponent("Info.plist"))
}
func app(_ name: String, ext: [String: Any]?, symlink: Bool = false) throws -> URL {
	let a = tmp.appendingPathComponent(name + ".app")
	try writePlist(["CFBundleIdentifier": "app.zagstore.ios"], a)
	if let ext {
		let lp = a.appendingPathComponent("PlugIns/LiveProcess.appex")
		if symlink {
			let real = tmp.appendingPathComponent(name + "-real.appex"); try writePlist(ext, real)
			try fm.createDirectory(at: a.appendingPathComponent("PlugIns"), withIntermediateDirectories: true)
			try fm.createSymbolicLink(at: lp, withDestinationURL: real)
		} else { try writePlist(ext, lp) }
	}
	return a
}
let good: [String: Any] = ["CFBundleIdentifier": "app.zagstore.ios.LiveProcess", "CFBundleExecutable": "LiveProcess",
	"NSExtension": ["NSExtensionPointIdentifier": "com.apple.ar.viewer"]]
check(ZagInstalledEdition.liveProcess(in: try app("containers", ext: good)) != nil, "Containers layout detected")
check(ZagInstalledEdition.liveProcess(in: try app("standard", ext: nil)) == nil, "Standard has no runtime")
var foreign = good; foreign["CFBundleIdentifier"] = "com.example.LiveProcess"
check(ZagInstalledEdition.liveProcess(in: try app("foreign", ext: foreign)) == nil, "foreign identifier not treated as the runtime")
check(ZagInstalledEdition.liveProcess(in: try app("symlink", ext: good, symlink: true)) == nil, "symlinked extension not accepted")
try? fm.removeItem(at: tmp)

print(failures == 0 ? "RESULT PASS" : "RESULT FAIL (\(failures))")
exit(failures == 0 ? 0 : 1)
