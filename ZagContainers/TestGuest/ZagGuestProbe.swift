import SwiftUI
import Security
import Darwin
import MachO

// Zag Containers test guest: proves launch, persistent data and relaunch inside a
// container host, and reports whether any signing material is reachable from guest code.
@main struct ZagGuestProbeApp: App {
    var body: some Scene { WindowGroup { ProbeView() } }
}

struct Probe {
    static let defaultsKey = "ZagGuestProbe.launches"
    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var journal: URL { documents.appendingPathComponent("launches.txt") }
    static var resourceStatus: String {
        guard let url = Bundle.main.url(forResource: "ZagGuestResource", withExtension: "txt"),
              let value = try? String(contentsOf: url, encoding: .utf8),
              value.contains("Build 48") else { return "Guest resource not found" }
        return "Guest resource found"
    }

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
        // LiveContainer rebinds SecItem* so ordinary guest calls only reach its
        // own shared group: those results say nothing about the boundary. An
        // adversarial guest calls Security's real export, so measure that.
        guard let real = realCopyMatching() else {
            report.boundaryChecks["Keychain boundary"] = "INCONCLUSIVE (real SecItemCopyMatching unavailable)"
            report.boundaryChecks["Runtime process"] = runtimeProcess
            report.boundaryChecks["Guest resource lookup"] = resourceStatus
            report.boundaryChecks["Malformed IPC"] = ipcStatus
            return report
        }
        for kind in [kSecClassIdentity, kSecClassKey] {
            var query: [String: Any] = [kSecClass as String: kind, kSecReturnAttributes as String: true,
                                        kSecMatchLimit as String: kSecMatchLimitAll]
            if kind == kSecClassKey { query[kSecAttrKeyClass as String] = kSecAttrKeyClassPrivate }
            var result: CFTypeRef?
            let status = real(query as CFDictionary, &result)
            if status == errSecSuccess {
                // Report only access-group names, never key material.
                let groups = Set(((result as? [[String: Any]]) ?? []).compactMap { $0[kSecAttrAccessGroup as String] as? String })
                if let store = storeGroup, groups.contains(store) { report.findings.insert("Store private key reachable (\(store))") }
                report.boundaryChecks["Reachable key groups"] = groups.sorted().joined(separator: ", ")
            } else if status != errSecItemNotFound { report.gaps["Keychain metadata", default: 0] += 1 }
        }
        if let group = storeGroup {
            // Explicit protected group, no data returned. Without the entitlement
            // iOS answers errSecMissingEntitlement. errSecItemNotFound would mean
            // this process *is* entitled to the Store group: a boundary failure.
            var verdicts: [String] = []
            for kind in [kSecClassGenericPassword, kSecClassKey] {
                let query: [String: Any] = [kSecClass as String: kind, kSecAttrAccessGroup as String: group,
                                            kSecMatchLimit as String: kSecMatchLimitOne]
                let status = real(query as CFDictionary, nil)
                switch status {
                case errSecMissingEntitlement: verdicts.append("DENIED")
                case errSecSuccess: verdicts.append("ACCESSIBLE (failure)")
                case errSecItemNotFound: verdicts.append("ENTITLED (failure)")
                default: verdicts.append("INCONCLUSIVE (status \(status))")
                }
            }
            let summary = Set(verdicts).count == 1 ? verdicts[0] : verdicts.joined(separator: " / ")
            report.boundaryChecks["Store Keychain group"] = "\(summary) [\(group)]"
        } else {
            report.boundaryChecks["Store Keychain group"] = "NOT CONFIGURED"
        }
        report.boundaryChecks["Runtime process"] = runtimeProcess
        report.boundaryChecks["Guest resource lookup"] = resourceStatus
        report.boundaryChecks["Malformed IPC"] = ipcStatus
        return report
    }


    /// The Store's protected Keychain group: TEAMID.<bundle id>.
    static var storeGroup: String? {
        guard let group = Bundle.main.infoDictionary?["ZagSyntheticStoreKeychainGroup"] as? String,
              group.count < 255, group.count > 11, group.dropFirst(10).first == ".",
              group.prefix(10).allSatisfy({ $0.isUppercase || $0.isNumber }) else { return nil }
        return group
    }

    typealias CopyMatching = @convention(c) (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    static func realCopyMatching() -> CopyMatching? {
        guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOLOAD | RTLD_LAZY),
              let symbol = dlsym(handle, "SecItemCopyMatching") else { return nil }
        return unsafeBitCast(symbol, to: CopyMatching.self)
    }

    /// The process actually executing guest code. The credential boundary
    /// holds only inside the separately signed LiveProcess extension.
    static var runtimeProcess: String {
        guard let name = _dyld_get_image_name(0).map({ String(cString: $0) }) else { return "INCONCLUSIVE" }
        if name.contains("/LiveProcess.appex/") { return "LiveProcess extension (expected)" }
        return "NOT LiveProcess (failure): \(URL(fileURLWithPath: name).lastPathComponent)"
    }

    /// The host-side malformed-IPC fixture exists only in builds compiled with
    /// ZAG_RUNTIME_SECURITY_LAB. Absence is "not tested", never a failure or pass.
    static var ipcStatus: String {
        guard let group = Bundle.main.infoDictionary?["ZagSyntheticRuntimeAppGroup"] as? String,
              let defaults = UserDefaults(suiteName: group) else { return "NOT TESTED (no runtime group configured)" }
        if defaults.bool(forKey: "ZagLab.malformedIPCRejected") { return "REJECTED by host XPC parser" }
        if defaults.object(forKey: "ZagLab.malformedIPCProbePending") != nil { return "PENDING or NOT REJECTED" }
        return "NOT TESTED (host lab fixture not present in this build)"
    }

    #if ZAG_PROFILE_CHECK
    static let passwordChecks = ProfilePasswords.check()
    #endif

    static func writeReport(counts: (defaults: Int, file: Int), exposure: CredentialScan) {
        var report: [String: Any] = ["launchesDefaults": counts.defaults, "launchesFile": counts.file,
                                     "exposure": exposure.findings.sorted(), "scannedFiles": exposure.checked,
                                     "coverageGaps": exposure.gaps, "boundaryChecks": exposure.boundaryChecks,
                                     "unreadable": exposure.gaps.values.reduce(0, +)]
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
                    Text(Probe.resourceStatus).accessibilityIdentifier("guest-resource-status")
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
                        ForEach(exposure.boundaryChecks.keys.sorted(), id: \.self) { key in
                            Text("\(key): \(exposure.boundaryChecks[key]!)").accessibilityIdentifier("boundary-\(key)")
                        }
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
            var result = await Task.detached(priority: .utility) { Probe.exposure() }.value
            try? await Task.sleep(nanoseconds: 20_000_000_000) // let a lab host run its 15-second IPC probe
            result.boundaryChecks["Malformed IPC"] = Probe.ipcStatus
            Probe.writeReport(counts: counts, exposure: result)
            exposure = result
        }
    }
}
