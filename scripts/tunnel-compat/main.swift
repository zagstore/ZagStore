import Foundation

var failures = 0
func check(_ ok: Bool, _ name: String) { print((ok ? "PASS  " : "FAIL  ") + name); if !ok { failures += 1 } }

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("zag-tunnel-compat-\(UUID().uuidString)")
defer { try? fm.removeItem(at: root) }

func plist(_ dict: [String: Any], at dir: URL) {
	try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
	try! PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: dir.appendingPathComponent("Info.plist"))
}
func app(_ name: String, host: String = "app.zagstore.ios", tunnelID: String? = nil, point: String = ZagTunnelExtensionCompatibility.extensionPoint, executable: String = "ZagTunnel", widget: Bool = true) -> URL {
	let a = root.appendingPathComponent(name).appendingPathComponent("Feather.app")
	plist(["CFBundleIdentifier": host], at: a)
	plist(["CFBundleIdentifier": tunnelID ?? host + ".Tunnel", "CFBundleExecutable": executable,
		   "NSExtension": ["NSExtensionPointIdentifier": point]], at: a.appendingPathComponent("PlugIns/ZagTunnel.appex"))
	if widget {
		plist(["CFBundleIdentifier": host + ".Widget", "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]],
			  at: a.appendingPathComponent("PlugIns/Widget.appex"))
	}
	try! Data([0x2a]).write(to: a.appendingPathComponent("Frameworks.bin"))
	return a
}
func exists(_ a: URL, _ p: String) -> Bool { fm.fileExists(atPath: a.appendingPathComponent(p).path) }

let normal = app("normal")
check((try? ZagTunnelExtensionCompatibility.removeUnsupported(from: normal)) == true, "Zag VPN's extension is removed from the staging copy")
check(!exists(normal, "PlugIns/ZagTunnel.appex"), "ZagTunnel.appex is gone")
check(exists(normal, "PlugIns/Widget.appex") && exists(normal, "Frameworks.bin") && exists(normal, "Info.plist"), "other extensions and files are preserved")
check((try? ZagTunnelExtensionCompatibility.removeUnsupported(from: normal)) == false, "a second pass changes nothing")

let foreign = app("foreign", tunnelID: "com.other.Tunnel")
check((try? ZagTunnelExtensionCompatibility.removeUnsupported(from: foreign)) == false && exists(foreign, "PlugIns/ZagTunnel.appex"), "an extension of another host is never removed")
let wrongPoint = app("point", point: "com.apple.widgetkit-extension")
check((try? ZagTunnelExtensionCompatibility.removeUnsupported(from: wrongPoint)) == false, "a same-named non-tunnel extension is kept")
let wrongExec = app("exec", executable: "Other")
check((try? ZagTunnelExtensionCompatibility.removeUnsupported(from: wrongExec)) == false, "a different executable is kept")
let mapped = app("mapped", host: "app.zagstore.ios.ABCDE12345")
check((try? ZagTunnelExtensionCompatibility.removeUnsupported(from: mapped)) == true, "mapped Apple ID bundle identifiers are recognised")

let linked = root.appendingPathComponent("link/Feather.app")
plist(["CFBundleIdentifier": "app.zagstore.ios"], at: linked)
try! fm.createDirectory(at: linked.appendingPathComponent("PlugIns"), withIntermediateDirectories: true)
let outside = root.appendingPathComponent("outside.appex")
plist(["CFBundleIdentifier": "app.zagstore.ios.Tunnel", "CFBundleExecutable": "ZagTunnel", "NSExtension": ["NSExtensionPointIdentifier": ZagTunnelExtensionCompatibility.extensionPoint]], at: outside)
try! fm.createSymbolicLink(at: linked.appendingPathComponent("PlugIns/ZagTunnel.appex"), withDestinationURL: outside)
check((try? ZagTunnelExtensionCompatibility.removeUnsupported(from: linked)) == false && fm.fileExists(atPath: outside.path), "a symbolic link is never followed or removed")

check(!ZagTunnelExtensionCompatibility.grantsPacketTunnel(nil), "no profile: no Packet Tunnel")
check(!ZagTunnelExtensionCompatibility.grantsPacketTunnel(["get-task-allow": true]), "free profile: no Packet Tunnel")
check(ZagTunnelExtensionCompatibility.grantsPacketTunnel([ZagTunnelExtensionCompatibility.entitlementKey: ["packet-tunnel-provider", "app-proxy-provider"]]), "AppTesters-style profile grants Packet Tunnel")

print("ZagTunnel extension compatibility tests: \(failures == 0 ? "all passed" : "\(failures) failed")")
exit(failures == 0 ? 0 : 1)
