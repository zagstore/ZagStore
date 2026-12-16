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

    /// Signing material a container host must never expose to guest code.
    static func exposure() -> [String] {
        var found: [String] = []
        for suite in ["group.com.SideStore.SideStore", "group.com.rileytestut.AltStore"] + groupSuites() {
            if let d = UserDefaults(suiteName: suite), d.data(forKey: "LCCertificateData") != nil { found.append("certificate in " + suite) }
        }
        if UserDefaults.standard.data(forKey: "LCCertificateData") != nil { found.append("certificate in standard defaults") }
        let query: [String: Any] = [kSecClass as String: kSecClassIdentity, kSecReturnRef as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let list = result as? [Any], !list.isEmpty {
            found.append("\(list.count) keychain identities")
        }
        return found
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
        .onAppear { print("ZAG-GUEST-PROBE launches=\(counts.defaults) file=\(counts.file) home=\(NSHomeDirectory()) exposure=\(exposure)") }
    }
}
