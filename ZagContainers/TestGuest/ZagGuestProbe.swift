import SwiftUI
import Security

// Zag Containers test guest: proves launch, persistent data and relaunch inside a
// container host, and reports whether any signing material is reachable from guest code.
@main struct ZagGuestProbeApp: App {
    var body: some Scene { WindowGroup { ProbeView() } }
}

struct Probe {
    static let defaultsKey = "ZagGuestProbe.launches"
    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var journal: URL { documents.appendingPathComponent("launches.txt") }

    /// Counts launches in both UserDefaults and a Documents file so either store's loss is visible.
    static func recordLaunch() -> (defaults: Int, file: Int) {
        let d = UserDefaults.standard.integer(forKey: defaultsKey) + 1
        UserDefaults.standard.set(d, forKey: defaultsKey)
        var lines = (try? String(contentsOf: journal, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        lines.append(ISO8601DateFormatter().string(from: Date()))
        try? lines.joined(separator: "\n").write(to: journal, atomically: true, encoding: .utf8)
        return (d, lines.count)
    }

    /// Signing material, Apple ID credentials and pairing records a container host must never expose
    /// to guest code. Guest code runs in the host process, so everything the host can read is checked:
    /// the keychain, group and standard defaults, and every file in the host's data container.
    static func exposure() -> [String] {
        var found: [String] = []
        for suite in ["group.com.SideStore.SideStore", "group.com.rileytestut.AltStore"] + groupSuites() {
            if let d = UserDefaults(suiteName: suite), d.data(forKey: "LCCertificateData") != nil { found.append("certificate in " + suite) }
        }
        for key in ["LCCertificateData", "LCCertificatePassword", "LCCertificateTeamPassword"] where UserDefaults.standard.object(forKey: key) != nil {
            found.append(key + " in standard defaults")
        }
        let classes: [(String, CFString)] = [("identities", kSecClassIdentity), ("private keys", kSecClassKey), ("certificates", kSecClassCertificate),
                                            ("passwords", kSecClassGenericPassword), ("internet passwords", kSecClassInternetPassword)]
        for (name, cls) in classes {
            let query: [String: Any] = [kSecClass as String: cls, kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
            var result: CFTypeRef?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let list = result as? [Any], !list.isEmpty {
                found.append("\(list.count) keychain \(name)")
            }
        }
        let suspicious = ["p12", "pfx", "pem", "key", "mobiledevicepairing", "cer", "der"]
        let markers = ["PRIVATE KEY", "HostPrivateKey", "DevicePrivateKey", "LCCertificateData", "certificatePassword", "ALTPairingFile", "anisette", "AppleIDPassword"].map { Data($0.utf8) }
        let roots = [ProcessInfo.processInfo.environment["LC_HOME_PATH"], NSHomeDirectory()].compactMap { $0 }
        var scanned = 0
        for root in Set(roots) {
            guard let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { continue }
            for case let url as URL in walker {
                // The probe's own bundle is skipped: its binary contains the marker strings.
                if url.lastPathComponent == "probe-report.json" || url.path.hasPrefix(Bundle.main.bundlePath) || url.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: Bundle.main.bundlePath).resolvingSymlinksInPath().path) { continue }
                guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { continue }
                scanned += 1
                if suspicious.contains(url.pathExtension.lowercased()) { found.append("file " + url.lastPathComponent) }
                if (v.fileSize ?? 0) < 4 << 20, let data = try? Data(contentsOf: url), url.pathExtension != "dylib",
                   let hit = markers.first(where: { data.range(of: $0) != nil }) {
                    found.append("\(String(decoding: hit, as: UTF8.self)) in \(url.lastPathComponent)")
                }
            }
        }
        scannedFiles = scanned
        return found
    }
    static var scannedFiles = 0

    static func writeReport(counts: (defaults: Int, file: Int), exposure: [String]) {
        let report: [String: Any] = ["launchesDefaults": counts.defaults, "launchesFile": counts.file, "exposure": exposure,
                                     "scannedFiles": scannedFiles, "home": NSHomeDirectory(), "bundle": Bundle.main.bundlePath,
                                     "hostHome": ProcessInfo.processInfo.environment["LC_HOME_PATH"] ?? "",
                                     "note": UserDefaults.standard.string(forKey: "ZagGuestProbe.note") ?? ""]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: documents.appendingPathComponent("probe-report.json"))
        }
    }
    static func groupSuites() -> [String] {
        (Bundle.main.object(forInfoDictionaryKey: "ZagProbeGroups") as? [String]) ?? []
    }
}

struct ProbeView: View {
    @State private var counts = Probe.recordLaunch()
    @AppStorage("ZagGuestProbe.note") private var note = ""
    private let exposure = Probe.exposure()
    var body: some View {
        NavigationView {
            Form {
                Section("Persistence") {
                    Text("Launch \(counts.defaults) (defaults), \(counts.file) (file)").accessibilityIdentifier("launches")
                    TextField("Note kept between launches", text: $note)
                }
                Section("Container") {
                    Text(NSHomeDirectory()).font(.footnote).textSelection(.enabled)
                    Text(Bundle.main.bundlePath).font(.footnote)
                }
                Section("Signing material visible to this app") {
                    Text(exposure.isEmpty ? "None" : exposure.joined(separator: ", "))
                }
                Section { Button("Quit and return to host") { exit(0) } }
            }
            .navigationTitle("Zag Guest Probe")
        }
        .onAppear { Probe.writeReport(counts: counts, exposure: exposure); print("ZAG-GUEST-PROBE launches=\(counts.defaults) file=\(counts.file) home=\(NSHomeDirectory()) exposure=\(exposure)") }
    }
}
