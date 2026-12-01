import SwiftUI
import Foundation

// The harness intentionally excludes the actual installer and its Keychain,
// signing engine, device discovery, credentials, preferences and receipts.
@MainActor
final class InstallerController: ObservableObject {
    @Published var busy = false
}

@main
struct DesktopUpdateHarness: App {
    @StateObject private var updates = InstallerUpdates()

    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 18) {
                Text("zLoader · Update Test").font(.largeTitle.bold())
                Text("Isolated local Sparkle test — no Apple ID or device access.")
                    .foregroundStyle(.secondary)
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown"
                Text("Build " + build).font(.title2.monospacedDigit())
                Label(updates.status.title, systemImage: updates.status.symbol)
                if let version = updates.availableVersion {
                    Text("Available: " + version)
                }
                Button("Check for Updates") { updates.checkNow(installerBusy: false) }
                    .disabled(!updates.canRequestCheck(installerBusy: false))
                Text("Install using Sparkle's native dialog, then confirm the relaunched window shows build 9.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(30)
            .frame(minWidth: 520, minHeight: 260)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updates.checkNow(installerBusy: false) }
                    .disabled(!updates.canRequestCheck(installerBusy: false))
            }
        }
    }
}
