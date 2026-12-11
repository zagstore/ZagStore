#if ZAG_PROBE_TUNNEL
import SwiftUI
import NetworkExtension

@MainActor
final class ZagProbeVPNModel: ObservableObject {
    @Published private(set) var status = "Not configured"
    @Published private(set) var busy = false
    @Published private(set) var canStop = false
    @Published private(set) var error: String?
    private var manager: NETunnelProviderManager?

    private var expectedIdentifier: String? {
        guard let id = Bundle.main.bundleIdentifier,
              let plugins = Bundle.main.builtInPlugInsURL,
              let extensionBundle = Bundle(url: plugins.appendingPathComponent("ZagProbeTunnel.appex")),
              extensionBundle.bundleIdentifier == id + ".Tunnel" else { return nil }
        return extensionBundle.bundleIdentifier
    }

    private func matches(_ m: NETunnelProviderManager, id: String) -> Bool {
        (m.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == id
    }

    func updateStatus() {
        guard let manager else { status = "Not configured"; canStop = false; return }
        switch manager.connection.status {
        case .invalid: status = "Invalid"
        case .disconnected: status = "Disconnected"
        case .connecting: status = "Connecting"
        case .connected: status = "Connected"
        case .reasserting: status = "Reconnecting"
        case .disconnecting: status = "Disconnecting"
        @unknown default: status = "Unknown"
        }
        canStop = [.connecting, .connected, .reasserting].contains(manager.connection.status)
    }

    func refresh() async {
        guard !busy, let id = expectedIdentifier else { return }
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            manager = all.first { matches($0, id: id) }
            updateStatus()
        } catch { self.error = error.localizedDescription }
    }

    func start() async {
        guard !busy else { return }
        error = nil
        guard let id = expectedIdentifier else {
            error = "The embedded extension identifier does not match this application."
            return
        }
        busy = true
        defer { busy = false; updateStatus() }
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            let own = all.filter { matches($0, id: id) }
            guard own.count <= 1 else {
                error = "Multiple Zag Probe VPN configurations found. Review them in Settings."
                return
            }
            let selected = own.first ?? NETunnelProviderManager()
            manager = selected
            if [.connected, .connecting, .reasserting].contains(selected.connection.status) { return }
            guard selected.connection.status != .disconnecting else {
                error = "The previous connection is still disconnecting."
                return
            }
            if LocalInterfaces.localDevTunnel(LocalInterfaces.current()) != nil ||
               all.contains(where: { !matches($0, id: id) && [.connected, .connecting, .reasserting, .disconnecting].contains($0.connection.status) }) {
                error = "Disconnect the existing VPN before starting Zag Probe."
                return
            }
            let config = NETunnelProviderProtocol()
            config.providerBundleIdentifier = id
            config.serverAddress = "Zag Probe Local"
            selected.protocolConfiguration = config
            selected.localizedDescription = "Zag Probe VPN"
            selected.isEnabled = true
            selected.isOnDemandEnabled = false
            try await selected.saveToPreferences()
            try await selected.loadFromPreferences()
            try selected.connection.startVPNTunnel()
        } catch { self.error = error.localizedDescription }
    }

    func stop() {
        guard !busy, let manager, let id = expectedIdentifier, matches(manager, id: id) else { return }
        manager.connection.stopVPNTunnel()
        updateStatus()
    }
}

struct ZagProbeVPNSection: View {
    @StateObject private var vpn = ZagProbeVPNModel()

    var body: some View {
        Section {
            LabeledContent("Status", value: vpn.status)
            Button(vpn.busy ? "Working…" : "Start Zag Probe VPN") { Task { await vpn.start() } }
                .disabled(vpn.busy || vpn.canStop)
            Button("Stop Zag Probe VPN") { vpn.stop() }.disabled(vpn.busy || !vpn.canStop)
            Button("Refresh VPN status") { Task { await vpn.refresh() } }.disabled(vpn.busy)
            if let error = vpn.error { Text(error).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text("Integrated local VPN")
        } footer: {
            Text("Optional development extension. Routes only the local 10.7.0.1 peer. No external server or default internet route. iOS must authorise the VPN configuration.")
        }
        .task { await vpn.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
            vpn.updateStatus()
        }
    }
}
#endif
