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

    /// Check the host's accessible files and visible Keychain metadata.
    /// Password hooks restrict broad queries, so never claim a full Keychain inventory.
    static func exposure() -> CredentialScan {
        var report: CredentialScan
        if let home = ProcessInfo.processInfo.environment["LC_HOME_PATH"], home.hasPrefix("/"), home != "/" {
            report = CredentialScan.inspect(URL(fileURLWithPath: home, isDirectory: true))
        } else {
            report = CredentialScan(gaps: ["Host scan unavailable": 1])
        }
        if CredentialCheck.sensitive(UserDefaults.standard.dictionaryRepresentation()) {
            report.findings.insert("Credential field in defaults")
        }
        for kind in [kSecClassIdentity, kSecClassKey] {
            var query: [String: Any] = [kSecClass as String: kind, kSecReturnAttributes as String: true]
            if kind == kSecClassKey { query[kSecAttrKeyClass as String] = kSecAttrKeyClassPrivate }
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess { report.findings.insert("Identity or private key accessible") }
            else if status != errSecItemNotFound { report.gaps["Keychain metadata", default: 0] += 1 }
        }
        return report
    }

    #if ZAG_PROFILE_CHECK
    static let passwordChecks = ProfilePasswords.check()
    #endif

    static func writeReport(counts: (defaults: Int, file: Int), exposure: CredentialScan) {
        var report: [String: Any] = ["launchesDefaults": counts.defaults, "launchesFile": counts.file,
                                     "exposure": exposure.findings.sorted(), "scannedFiles": exposure.checked,
                                     "coverageGaps": exposure.gaps, "unreadable": exposure.gaps.values.reduce(0, +)]
        #if ZAG_PROFILE_CHECK
        report["profilePasswords"] = passwordChecks
        #endif
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: documents.appendingPathComponent("probe-report.json"))
        }
    }

}

struct ProbeView: View {
    @State private var counts = Probe.recordLaunch()
    @AppStorage("ZagGuestProbe.note") private var note = ""
    @State private var exposure: CredentialScan? = nil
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
                #if ZAG_PROFILE_CHECK
                Section("Profile passwords") {
                    ForEach(Probe.passwordChecks.keys.sorted(), id: \.self) { key in
                        Text("\(key.capitalized) · \(Probe.passwordChecks[key]!)")
                    }
                }
                #endif
                Section("Credential indicators") {
                    if let exposure {
                        Text(exposure.findings.isEmpty ? "None detected in checked items" : exposure.findings.sorted().joined(separator: ", "))
                        if !exposure.gaps.isEmpty {
                            Text("Incomplete scan").foregroundStyle(.orange)
                            ForEach(exposure.gaps.keys.sorted(), id: \.self) { label in
                                Text("\(label) · \(exposure.gaps[label]!)").font(.footnote)
                            }
                        }
                        Text("Files checked: \(exposure.checked). Password queries are profile-scoped.")
                            .font(.footnote)
                    } else { ProgressView("Checking host files…") }
                }
                Section { Button("Quit and return to host") { exit(0) } }
            }
            .navigationTitle("Zag Guest Probe")
        }
        .task {
            guard exposure == nil else { return }
            let result = await Task.detached(priority: .utility) { Probe.exposure() }.value
            Probe.writeReport(counts: counts, exposure: result)
            exposure = result
        }
    }
}
