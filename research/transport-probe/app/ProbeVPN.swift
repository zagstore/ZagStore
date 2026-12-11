#if ZAG_PROBE_TUNNEL
import SwiftUI
import NetworkExtension

@MainActor
final class ZagProbeVPNModel: ObservableObject {
    @Published private(set) var status = "Not configured"
    @Published private(set) var busy = false
    @Published private(set) var canStop = false
    @Published private(set) var error: String?
    @Published var experiment = TunnelExperiment()
    @Published private(set) var diagnostics: TunnelDiagnostics?
    private var manager: NETunnelProviderManager?
    private var diagnosticRequest = UUID()

    var canConfigure: Bool { !busy && !canStop && status != "Disconnecting" }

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
        if manager.connection.status != .connected { diagnostics = nil; diagnosticRequest = UUID() }
    }

    func refresh() async {
        guard !busy, let id = expectedIdentifier else { return }
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            manager = all.first { matches($0, id: id) }
            if let config = manager?.protocolConfiguration as? NETunnelProviderProtocol,
               let mode = TunnelExperiment(configuration: config.providerConfiguration) {
                experiment = mode
            }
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
            config.providerConfiguration = experiment.providerConfiguration
            diagnostics = nil
            diagnosticRequest = UUID()
            selected.protocolConfiguration = config
            selected.localizedDescription = "Zag Probe VPN"
            selected.isEnabled = true
            selected.isOnDemandEnabled = false
            try await selected.saveToPreferences()
            try await selected.loadFromPreferences()
            try selected.connection.startVPNTunnel()
        } catch { self.error = error.localizedDescription }
    }

    func readDiagnostics() {
        guard let selected = manager, selected.connection.status == .connected,
              let session = selected.connection as? NETunnelProviderSession else { return }
        let token = UUID()
        diagnosticRequest = token
        error = nil
        diagnostics = nil
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, self.diagnosticRequest == token else { return }
            self.diagnosticRequest = UUID()
            self.error = "VPN diagnostic request timed out after 5 seconds."
        }
        do {
            try session.sendProviderMessage(TunnelDiagnostics.request) { [weak self] data in
                Task { @MainActor in
                    guard let self, self.manager === selected,
                          self.diagnosticRequest == token, selected.connection.status == .connected else { return }
                    self.diagnosticRequest = UUID()
                    guard let data else {
                        self.error = "VPN provider returned no data. Check the installed extension version."
                        return
                    }
                    guard !data.isEmpty else {
                        self.error = "VPN provider returned an empty diagnostic response."
                        return
                    }
                    guard let snapshot = try? JSONDecoder().decode(TunnelDiagnostics.self, from: data) else {
                        self.error = "VPN provider returned an unrecognised diagnostic response."
                        return
                    }
                    self.diagnostics = snapshot
                }
            }
        } catch { diagnosticRequest = UUID(); self.error = error.localizedDescription }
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
            Picker("Routing", selection: $vpn.experiment.route) {
                Text("Baseline").tag(TunnelExperiment.Route.baseline)
                Text("Exclude default").tag(TunnelExperiment.Route.excludeDefault)
            }.disabled(!vpn.canConfigure)
            Picker("MTU", selection: $vpn.experiment.mtu) {
                Text("1500").tag(TunnelExperiment.MTU.fixed1500)
                Text("System").tag(TunnelExperiment.MTU.system)
            }.disabled(!vpn.canConfigure)
            Button(vpn.busy ? "Working…" : "Start Zag Probe VPN") { Task { await vpn.start() } }
                .disabled(vpn.busy || vpn.canStop)
            Button("Stop Zag Probe VPN") { vpn.stop() }.disabled(vpn.busy || !vpn.canStop)
            Button("Refresh VPN status") { Task { await vpn.refresh() } }.disabled(vpn.busy)
            Button("Read VPN counters") { vpn.readDiagnostics() }.disabled(vpn.status != "Connected" || vpn.busy)
            if let stats = vpn.diagnostics {
                LabeledContent("Active routing", value: stats.experiment.route.rawValue)
                LabeledContent("Active MTU", value: stats.experiment.mtu.rawValue)
                LabeledContent("Batches", value: String(stats.batches))
                LabeledContent("Received", value: String(stats.received))
                LabeledContent("Reflected", value: String(stats.reflected))
                LabeledContent("Dropped", value: String(stats.dropped))
                LabeledContent("Reflected bytes", value: String(stats.reflectedBytes))
                LabeledContent("Rejected writes", value: String(stats.rejectedWrites))
            }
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
