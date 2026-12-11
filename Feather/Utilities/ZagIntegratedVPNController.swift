import Foundation
import SwiftUI
import NetworkExtension
import UIKit

/// Opt-in local VPN. Only manages its own extension and never starts on launch.
@MainActor
final class ZagIntegratedVPNController: ObservableObject {
    static let shared = ZagIntegratedVPNController()
    @Published private(set) var status: NEVPNStatus = .invalid
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    private var manager: NETunnelProviderManager?
    private init() {}

    nonisolated static var providerID: String? {
        guard let appID = Bundle.main.bundleIdentifier,
              let root = Bundle.main.builtInPlugInsURL,
              let extensionBundle = Bundle(url: root.appendingPathComponent("ZagTunnel.appex")),
              extensionBundle.bundleIdentifier == appID + ".Tunnel" else { return nil }
        return extensionBundle.bundleIdentifier
    }
    nonisolated static var isAvailable: Bool { providerID != nil }

    var transportBusy: Bool {
        ZagRPPairingCore.shared.isRunning || ZagRPPairingCore.shared.isTransportBusy ||
        ZagMobileDataInstallCoordinator.shared.isBusy
    }
    var canStop: Bool { [.connected, .connecting, .reasserting].contains(status) }
    var canStart: Bool { status == .invalid || status == .disconnected }
    var statusText: String {
        switch status {
        case .invalid: return "Not configured"
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting"
        case .connected: return "Connected"
        case .reasserting: return "Reconnecting"
        case .disconnecting: return "Disconnecting"
        @unknown default: return "Unknown"
        }
    }

    private func matches(_ candidate: NETunnelProviderManager, id: String) -> Bool {
        (candidate.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == id
    }
    func updateStatus() {
        status = manager?.connection.status ?? .invalid
        ZagLocalVPNMonitor.shared.refresh()
    }
    func refresh() async {
        guard !busy, let id = Self.providerID else { return }
        busy = true
        defer { busy = false; updateStatus() }
        do {
            let own = try await NETunnelProviderManager.loadAllFromPreferences().filter { matches($0, id: id) }
            guard own.count <= 1 else {
                manager = nil
                error = "Multiple Zag VPN configurations. Review them in Settings."
                return
            }
            manager = own.first
        } catch { self.error = error.localizedDescription }
    }
    func start() async {
        guard !busy, !transportBusy, let id = Self.providerID else { return }
        busy = true
        error = nil
        defer { busy = false; updateStatus() }
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            let own = all.filter { matches($0, id: id) }
            guard own.count <= 1 else { error = "Multiple Zag VPN configurations."; return }
            let selected = own.first ?? NETunnelProviderManager()
            manager = selected
            if [.connected, .connecting, .reasserting].contains(selected.connection.status) { return }
            guard selected.connection.status != .disconnecting, !transportBusy else { return }
            guard ZagLocalVPNMonitor.tunnelInterfaceNames().isEmpty,
                  !all.contains(where: { !matches($0, id: id) &&
                    [.connected, .connecting, .reasserting, .disconnecting].contains($0.connection.status) }) else {
                error = "Disconnect your existing local VPN before starting Zag VPN."
                return
            }
            let config = NETunnelProviderProtocol()
            config.providerBundleIdentifier = id
            config.serverAddress = "Zag VPN"
            // Physically validated Probe 0.3.6 configuration.
            config.providerConfiguration = ["routeMode": "excludeDefault", "mtuMode": "fixed1500"]
            selected.protocolConfiguration = config
            selected.localizedDescription = "Zag VPN"
            selected.isEnabled = true
            selected.isOnDemandEnabled = false
            try await selected.saveToPreferences()
            try await selected.loadFromPreferences()
            guard !transportBusy, ZagLocalVPNMonitor.tunnelInterfaceNames().isEmpty else {
                error = "A device operation or another local VPN became active. Try again later."
                return
            }
            try selected.connection.startVPNTunnel()
        } catch { self.error = error.localizedDescription }
    }
    func stop() {
        guard !busy, !transportBusy, let manager, let id = Self.providerID,
              matches(manager, id: id) else { return }
        manager.connection.stopVPNTunnel()
        updateStatus()
    }
}

struct ZagIntegratedVPNView: View {
    @ObservedObject private var vpn = ZagIntegratedVPNController.shared
    var body: some View {
        List {
            Section {
                LabeledContent("Status", value: vpn.statusText)
                Button("Connect") { Task { await vpn.start() } }
                    .disabled(vpn.busy || !vpn.canStart || !ZagIntegratedVPNController.isAvailable)
                Button("Disconnect") { vpn.stop() }
                    .disabled(vpn.busy || !vpn.canStop)
                Button("Refresh") { Task { await vpn.refresh() } }.disabled(vpn.busy)
                if let error = vpn.error { Text(error).font(.footnote).foregroundStyle(.red) }
            } footer: {
                Text("Zag VPN connects only to local device services. Disconnect other VPNs first. iOS must approve the configuration. Connection status alone does not confirm device-service readiness; use the existing VPN badge.")
            }
        }
        .navigationTitle("Zag VPN")
        .task { await vpn.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in vpn.updateStatus() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in Task { await vpn.refresh() } }
    }
}
