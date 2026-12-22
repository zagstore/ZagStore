// Zag Containers Phase 2: Zag Store's preparer and package writer against the
// host's installer, on the Mac. Signing uses codesign with the same per-file,
// host-identifier rule as Zsign.signMachOFiles.
import Foundation
import Security

var failures = 0
func check(_ ok: Bool, _ name: String) { print((ok ? "PASS: " : "FAIL: ") + name); if !ok { failures += 1 } }
func refused(_ name: String, _ body: () throws -> Void) {
    do { try body(); check(false, name + " refused") } catch { check(true, name + " refused: \(error.localizedDescription)") }
}
@discardableResult func run(_ args: [String]) -> (Int32, String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/env"); p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    try! p.run(); p.waitUntilExit()
    return (p.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
}

let args = CommandLine.arguments
let ipa1 = URL(fileURLWithPath: args[1]), ipa2 = URL(fileURLWithPath: args[2]), ipa1b = URL(fileURLWithPath: args[3])
let scratch = URL(fileURLWithPath: args[4])
let fm = FileManager.default
try? fm.removeItem(at: scratch)
try! fm.createDirectory(at: scratch, withIntermediateDirectories: true)
let host = "app.zagstore.containers.test"
let hostRoot = scratch.appendingPathComponent("host/Documents")
func ephemeralKey() -> SecKey {
    SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048,
                           kSecAttrIsPermanent: false] as CFDictionary, nil)!
}
let testKey = ephemeralKey()
func seal(_ message: Data) -> Data {
    SecKeyCreateSignature(testKey, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, nil)! as Data
}
extension ZagGuestInstaller {
    func install(package: URL) throws -> Result {
        try install(package: package, approved: inspect(package: package))
    }
}
let installer = ZagGuestInstaller(applications: hostRoot.appendingPathComponent("Applications"),
                                  data: hostRoot.appendingPathComponent("Data/Application"), hostIdentifier: host,
                                  teamIdentifier: "ADHOCTEAM", trustedKeys: [SecKeyCopyPublicKey(testKey)!])

func imported(_ ipa: URL, _ name: String) -> URL {
    let dir = scratch.appendingPathComponent("import-" + name)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    run(["ditto", "-x", "-k", ipa.path, dir.path])
    return try! fm.contentsOfDirectory(at: dir.appendingPathComponent("Payload"), includingPropertiesForKeys: nil).first { $0.pathExtension == "app" }!
}
func prepare(_ app: URL, _ name: String, host: String = host) throws -> (URL, ZagContainerGuestPackage.Manifest) {
    var stages: [ZagContainerGuestPreparer.Stage] = []
    let r = try ZagContainerGuestPreparer.prepare(source: app, hostIdentifier: host, work: scratch.appendingPathComponent("work-" + name),
        stage: { stages.append($0) },
        patch: { bundle, exe in
            var mismatch: ObjCBool = false; var error: NSString?
            let code = ZagLCPrepareGuestExecutable(bundle.path, exe, &mismatch, &error)
            guard code == 0 else { throw ZagContainerGuestPackage.Failure.unsupported("patch \(code)") }
            return mismatch.boolValue
        },
        seal: seal, sign: { files in
            // Like Zsign.signMachOFiles: each file signed alone, in a copy outside any bundle.
            for f in files {
                let copy = scratch.appendingPathComponent("sign-" + UUID().uuidString)
                try fm.copyItem(at: f, to: copy)
                let (s, o) = run(["codesign", "--force", "--timestamp=none", "--identifier", host, "--sign", "-", copy.path])
                if s != 0 { throw ZagContainerGuestPackage.Failure.unsupported(o) }
                _ = try fm.replaceItemAt(f, withItemAt: copy)
            }
            return "ADHOCTEAM"
        })
    check(stages == [.validating, .patching, .signing, .packaging], "\(name): preparation stages reported in order")
    return r
}
func lcInfo(_ bundleName: String) -> [String: Any] {
    let d = try! Data(contentsOf: installer.applications.appendingPathComponent(bundleName + "/LCAppInfo.plist"))
    return try! PropertyListSerialization.propertyList(from: d, format: nil) as! [String: Any]
}

// 1. Prepare and install Guest Probe.
let source1 = imported(ipa1, "probe")
let before = try! Data(contentsOf: source1.appendingPathComponent("ZagGuestProbe"))
let (pkg1, m1) = try! prepare(source1, "probe")
check(try! Data(contentsOf: source1.appendingPathComponent("ZagGuestProbe")) == before, "Imported app left untouched")
let bytes = try! Data(contentsOf: pkg1)
let privateKeyPEMLabels = ["PRIVATE KEY", "RSA PRIVATE KEY", "EC PRIVATE KEY", "DSA PRIVATE KEY", "OPENSSH PRIVATE KEY", "ENCRYPTED PRIVATE KEY"]
let containsPrivateKeyPEM = privateKeyPEMLabels.contains { label in
    bytes.range(of: Data("-----BEGIN \(label)-----".utf8)) != nil
        && bytes.range(of: Data("-----END \(label)-----".utf8)) != nil
}
check(!containsPrivateKeyPEM && !m1.files.contains { f in [".mobileprovision", ".p12", ".pem", ".key", ".cer"].contains { f.path.lowercased().hasSuffix($0) } }
      && !m1.files.contains { $0.path.contains("_CodeSignature") },
      "Package holds no key, certificate archive or profile")
let r1 = try! installer.install(package: pkg1)
let exe1 = installer.applications.appendingPathComponent(r1.bundleName + "/ZagGuestProbe")
let header = try! Data(contentsOf: exe1).prefix(16)
check(header[12] == 6, "Installed executable is LiveContainer's dylib form (MH_DYLIB)")
let sig = run(["codesign", "-dv", exe1.path]).1
check(sig.contains("Identifier=\(host)"), "Guest binaries signed under the host identifier")
let info1 = lcInfo(r1.bundleName)
check(info1["ZagPresigned"] as? Bool == true && info1["dontSign"] as? Bool == true && info1["LCPatchRevision"] as? Int == 7
      && info1["LCDataUUID"] as? String == r1.dataUUID && !r1.replaced, "LiveContainer metadata and new data profile")
check(fm.fileExists(atPath: installer.data.appendingPathComponent(r1.dataUUID + "/Documents").path), "Data folder created")

// 2. A second guest gets its own data profile.
let (pkg2, _) = try! prepare(imported(ipa2, "probe2"), "probe2")
let r2 = try! installer.install(package: pkg2)
check(r2.bundleName != r1.bundleName && r2.dataUUID != r1.dataUUID, "Second guest installed with a separate data folder")

// 3. Replacing keeps data and per-app settings.
try! "kept".write(to: installer.data.appendingPathComponent(r1.dataUUID + "/Documents/user.txt"), atomically: true, encoding: .utf8)
var custom = info1; custom["LCUserSetting"] = "kept"
try! PropertyListSerialization.data(fromPropertyList: custom, format: .xml, options: 0).write(to: installer.applications.appendingPathComponent(r1.bundleName + "/LCAppInfo.plist"))
// The host turns a guest's tmp into a symbolic link after its first launch.
let tmp1 = installer.data.appendingPathComponent(r1.dataUUID + "/tmp")
try! fm.removeItem(at: tmp1); try! fm.createSymbolicLink(atPath: tmp1.path, withDestinationPath: "/nonexistent-guest-tmp")
let (pkg1b, m1b) = try! prepare(imported(ipa1b, "probe-v2"), "probe-v2")
let r1b = try! installer.install(package: pkg1b)
let info1b = lcInfo(r1b.bundleName)
check(r1b.replaced && r1b.dataUUID == r1.dataUUID && info1b["LCUserSetting"] as? String == "kept"
      && (try? String(contentsOf: installer.data.appendingPathComponent(r1.dataUUID + "/Documents/user.txt"), encoding: .utf8)) == "kept",
      "Replacement keeps the data folder, its files and per-app settings")
let plist1b = try! PropertyListSerialization.propertyList(from: Data(contentsOf: installer.applications.appendingPathComponent(r1b.bundleName + "/Info.plist")), format: nil) as! [String: Any]
check(plist1b["CFBundleShortVersionString"] as? String == m1b.version && m1b.version != m1.version, "Replacement installed the new version (\(m1.version ?? "") -> \(m1b.version ?? ""))")
let staged = installer.applications.deletingLastPathComponent().appendingPathComponent(ZagGuestInstaller.stagingName)
check(!fm.fileExists(atPath: staged.path), "No staging left behind")

// 4. Damaged, truncated or foreign packages install nothing and leave the installed guest intact.
func snapshot() -> String { run(["bash", "-c", "cd '\(installer.applications.path)' && find . -type f -exec shasum {} + | sort | shasum"]).1 }
let good = snapshot()
func variant(_ name: String, _ mutate: (inout Data) -> Void) -> URL {
    var d = try! Data(contentsOf: pkg1b); mutate(&d)
    let u = scratch.appendingPathComponent(name + ".zagguest"); try! d.write(to: u); return u
}
func manifestVariant(_ name: String, _ edit: (inout [String: Any]) -> Void) -> URL {
    let d = try! Data(contentsOf: pkg1b)
    let len = Int(d[12]) | Int(d[13]) << 8 | Int(d[14]) << 16 | Int(d[15]) << 24
    var json = try! JSONSerialization.jsonObject(with: d[16..<(16 + len)]) as! [String: Any]
    edit(&json)
    let newJSON = try! JSONSerialization.data(withJSONObject: json)
    var out = d[0..<12]; withUnsafeBytes(of: UInt32(newJSON.count).littleEndian) { out.append(contentsOf: $0) }
    out.append(newJSON)
    out.append(seal(ZagGuestSeal.message(newJSON)))
    out.append(d[(16 + len + Int(d[10]) + Int(d[11]) * 256)...])
    let u = scratch.appendingPathComponent(name + ".zagguest"); try! out.write(to: u); return u
}
refused("Unsigned legacy package") { _ = try installer.inspect(package: variant("legacy") { $0[8] = 1 }) }
refused("Modified manifest") { _ = try installer.inspect(package: variant("tampered") { $0[25] ^= 1 }) }
let foreign = ZagGuestInstaller(applications: installer.applications, data: installer.data, hostIdentifier: host,
                                teamIdentifier: "ADHOCTEAM", trustedKeys: [SecKeyCopyPublicKey(ephemeralKey())!])
refused("Different key on same team") { _ = try foreign.inspect(package: pkg1b) }
refused("Guest changed after approval") { _ = try installer.install(package: pkg1, approved: installer.inspect(package: pkg1b)) }
refused("Signed version contradicts Info.plist") { _ = try installer.install(package: manifestVariant("lie") { $0["version"] = "9" }) }
check(try! installer.inspect(package: pkg1).change == .downgrade, "Older marketing version warns")
let lowerBuild = manifestVariant("olderBuild") { $0["build"] = "0" }
check(try! installer.inspect(package: lowerBuild).change == .downgrade, "Same version with older build warns")
check(ZagGuestInstaller.Review.compare("1.10", "1.9") == .orderedDescending &&
      ZagGuestInstaller.Review.compare("1.2", "1.2.0") == .orderedSame &&
      ZagGuestInstaller.Review.compare("1.beta", "1") == nil, "Numeric and ambiguous versions")
refused("Truncated transfer") { _ = try installer.install(package: variant("trunc") { $0 = $0.prefix($0.count - 4096) }) }
refused("Altered byte") { _ = try installer.install(package: variant("flip") { $0[$0.count - 100] ^= 0xff }) }
refused("Trailing data") { _ = try installer.install(package: variant("trail") { $0.append(0) }) }
refused("Not a package") { _ = try installer.install(package: variant("magic") { $0[0] = 0x41 }) }
refused("Path traversal") { _ = try installer.install(package: manifestVariant("trav") { j in
    var files = j["files"] as! [[String: Any]]; files[0]["path"] = "../../evil"; j["files"] = files }) }
refused("Absolute path") { _ = try installer.install(package: manifestVariant("abs") { j in
    var files = j["files"] as! [[String: Any]]; files[0]["path"] = "/tmp/evil"; j["files"] = files }) }
refused("Duplicate path") { _ = try installer.install(package: manifestVariant("dup") { j in
    var files = j["files"] as! [[String: Any]]; files[1]["path"] = (files[0]["path"] as! String).uppercased(); j["files"] = files }) }
refused("Other guest's folder") { _ = try installer.install(package: manifestVariant("name") { j in j["bundleName"] = "other.app" }) }
refused("Package replacing LCAppInfo.plist") { _ = try installer.install(package: manifestVariant("lcinfo") { j in
    var files = j["files"] as! [[String: Any]]; files[0]["path"] = "LCAppInfo.plist"; j["files"] = files }) }
refused("Prepared for another host") { _ = try installer.install(package: try prepare(imported(ipa1, "other"), "other", host: "com.example.other").0) }
check(snapshot() == good, "Installed guests unchanged after every refused package")
check(!fm.fileExists(atPath: staged.path), "No staging left behind after refusals")


// 5. Removing a guest with its data kept, then installing it again, reattaches the data.
let keptInfo = lcInfo(r1b.bundleName)
try! installer.retain(bundleIdentifier: m1b.bundleIdentifier, info: keptInfo)
try! fm.removeItem(at: installer.applications.appendingPathComponent(r1b.bundleName))
let r1c = try! installer.install(package: pkg1b)
check(!r1c.replaced && r1c.dataUUID == r1.dataUUID
      && (try? String(contentsOf: installer.data.appendingPathComponent(r1.dataUUID + "/Documents/user.txt"), encoding: .utf8)) == "kept",
      "Reinstall after removal with kept data reattaches the same profile")
check(installer.retained(m1b.bundleIdentifier) == nil, "Retained record consumed by the reinstall")

// 6. Backup and restore of a data profile.
let profile = installer.data.appendingPathComponent(r1.dataUUID)
try! fm.createDirectory(at: profile.appendingPathComponent("Library/Preferences"), withIntermediateDirectories: true)
try! Data(repeating: 7, count: 3 << 20).write(to: profile.appendingPathComponent("Documents/big.bin"))
let backup = scratch.appendingPathComponent("p.zagbackup")
try! ZagDataArchive.export(profile: profile, bundleIdentifier: m1b.bundleIdentifier, profileName: "Default", to: backup)
let restoredTo = installer.data.appendingPathComponent(UUID().uuidString)
let bStaging = scratch.appendingPathComponent("bstage")
let bm = try! ZagDataArchive.restore(backup, into: restoredTo, staging: bStaging)
check(bm.bundleIdentifier == m1b.bundleIdentifier
      && (try? String(contentsOf: restoredTo.appendingPathComponent("Documents/user.txt"), encoding: .utf8)) == "kept"
      && (try? Data(contentsOf: restoredTo.appendingPathComponent("Documents/big.bin")))?.count == 3 << 20
      && fm.fileExists(atPath: restoredTo.appendingPathComponent("tmp").path)
      && !fm.fileExists(atPath: bStaging.path),
      "Backup restored into a new profile with identical files")
refused("Restore over an existing profile") { _ = try ZagDataArchive.restore(backup, into: profile, staging: bStaging) }
func backupVariant(_ name: String, _ mutate: (inout Data) -> Void) -> URL {
    var d = try! Data(contentsOf: backup); mutate(&d)
    let u = scratch.appendingPathComponent(name + ".zagbackup"); try! d.write(to: u); return u
}
func backupManifestVariant(_ name: String, _ edit: (inout [String: Any]) -> Void) -> URL {
    let d = try! Data(contentsOf: backup)
    let len = Int(d[8]) | Int(d[9]) << 8 | Int(d[10]) << 16 | Int(d[11]) << 24
    var json = try! JSONSerialization.jsonObject(with: d[12..<(12 + len)]) as! [String: Any]
    edit(&json)
    let newJSON = try! JSONSerialization.data(withJSONObject: json)
    var out = d[0..<8]; withUnsafeBytes(of: UInt32(newJSON.count).littleEndian) { out.append(contentsOf: $0) }
    out.append(newJSON); out.append(d[(12 + len)...])
    let u = scratch.appendingPathComponent(name + ".zagbackup"); try! out.write(to: u); return u
}
let hostBefore = run(["bash", "-c", "cd '\(installer.data.deletingLastPathComponent().deletingLastPathComponent().path)' && find . -type f -exec shasum {} + | sort | shasum"]).1
for (name, url) in [("Truncated backup", backupVariant("bt") { $0 = $0.prefix($0.count - 1000) }),
                    ("Altered backup", backupVariant("bf") { $0[$0.count - 10] ^= 0xff }),
                    ("Backup with trailing data", backupVariant("btr") { $0.append(1) }),
                    ("Backup path traversal", backupManifestVariant("btrav") { j in
                        var files = j["files"] as! [[String: Any]]; files[0]["path"] = "../../../Applications/evil"; j["files"] = files }),
                    ("Backup absolute path", backupManifestVariant("babs") { j in
                        var files = j["files"] as! [[String: Any]]; files[0]["path"] = "/etc/evil"; j["files"] = files })] {
    refused(name) { _ = try ZagDataArchive.restore(url, into: installer.data.appendingPathComponent(UUID().uuidString), staging: bStaging) }
}
let hostAfter = run(["bash", "-c", "cd '\(installer.data.deletingLastPathComponent().deletingLastPathComponent().path)' && find . -type f -exec shasum {} + | sort | shasum"]).1
check(hostBefore == hostAfter, "Host files and every profile unchanged after refused backups")


// 7. The host's team check and the confirmation details.
let otherTeamHost = ZagGuestInstaller(applications: installer.applications, data: installer.data, hostIdentifier: host,
                                      teamIdentifier: "ZZZZZZZZZZ", trustedKeys: installer.trustedKeys)
refused("Package from another team") { _ = try otherTeamHost.install(package: pkg1b) }
let peek = try! installer.inspect(package: pkg1b)
check(peek.manifest.displayName == "Guest Probe" && peek.installedVersion == "1.1", "Inspection shows the app name and the installed version")

let request = ZagReply(scheme: "zagstore-test", subject: "install/digest", lifetime: 60)
var link = URLComponents(string: "zagcontainers://install")!
link.queryItems = request.request
let sender = ZagReply(request: link.url!, subject: request.subject)!
let response = sender.answer(["result": "installed"])!
var pending: ZagReply? = request
var different: ZagReply? = ZagReply(scheme: request.scheme, subject: request.subject, lifetime: 60)
check(ZagReply.consume(response, pending: &different) == nil, "Other Store instance refused")
for subject in ["hello", "install/other"] {
    let wrong = ZagReply(request: link.url!, subject: subject)!.answer(["result": "installed"])!
    check(ZagReply.consume(wrong, pending: &pending) == nil, "Wrong operation or digest refused")
}
check(ZagReply.consume(response, pending: &pending, now: .distantFuture) == nil, "Expired reply refused")
let modified = URL(string: response.absoluteString.replacingOccurrences(of: "installed", with: "failed"))!
check(ZagReply.consume(modified, pending: &pending) == nil, "Modified result refused")
check(ZagReply.consume(URL(string: response.absoluteString + "&result=installed")!, pending: &pending) == nil, "Duplicate result refused")
check(ZagReply.consume(response, pending: &pending)?["result"] == "installed" &&
      ZagReply.consume(response, pending: &pending) == nil, "Authenticated response accepted exactly once")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
