import Foundation
import NetworkExtension
import Darwin

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let queue = DispatchQueue(label: "app.zagstore.probe.packet-tunnel")
    private var generation: UInt64 = 0
    private var running = false
    private var diagnostics = TunnelDiagnostics(experiment: TunnelExperiment())

    override func startTunnel(options: [String: NSObject]?,
                              completionHandler: @escaping (Error?) -> Void) {
        queue.async {
            self.generation &+= 1
            let token = self.generation
            self.running = false
            let configuration = (self.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
            guard let experiment = TunnelExperiment(configuration: configuration) else {
                completionHandler(NSError(domain: "ZagProbeTunnel", code: 2,
                                          userInfo: [NSLocalizedDescriptionKey: "Invalid VPN experiment configuration"]))
                return
            }
            self.diagnostics = TunnelDiagnostics(experiment: experiment)
            let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "10.7.0.1")
            let ipv4 = NEIPv4Settings(addresses: ["10.7.0.0"], subnetMasks: ["255.255.255.255"])
            ipv4.includedRoutes = [NEIPv4Route(destinationAddress: "10.7.0.1", subnetMask: "255.255.255.255")]
            if experiment.route == .excludeDefault { ipv4.excludedRoutes = [.default()] }
            settings.ipv4Settings = ipv4
            if experiment.mtu == .fixed1500 { settings.mtu = NSNumber(value: 1500) }
            // No DNS settings, IPv6 settings, default route or external server.
            self.setTunnelNetworkSettings(settings) { error in
                self.queue.async {
                    guard token == self.generation else {
                        completionHandler(NSError(domain: "ZagProbeTunnel", code: 1,
                                                  userInfo: [NSLocalizedDescriptionKey: "Tunnel start cancelled"]))
                        return
                    }
                    if let error { completionHandler(error); return }
                    self.running = true
                    completionHandler(nil)
                    self.read(token)
                }
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason,
                             completionHandler: @escaping () -> Void) {
        queue.async {
            self.running = false
            self.generation &+= 1
            completionHandler()
        }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)? = nil) {
        queue.async {
            guard messageData == TunnelDiagnostics.request, self.running else {
                completionHandler?(nil)
                return
            }
            completionHandler?(try? JSONEncoder().encode(self.diagnostics))
        }
    }

    private func read(_ token: UInt64) {
        guard running, token == generation else { return }
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            self.queue.async {
                guard self.running, token == self.generation else { return }
                var output: [Data] = []
                var families: [NSNumber] = []
                for (packet, family) in zip(packets, protocols) where family.int32Value == AF_INET {
                    if let reflected = LocalPacketReflection.reflected(Array(packet)) {
                        output.append(Data(reflected))
                        families.append(NSNumber(value: AF_INET))
                    }
                }
                let written = output.isEmpty || self.packetFlow.writePackets(output, withProtocols: families)
                self.diagnostics.record(received: packets.count, reflected: output.count,
                                        bytes: output.reduce(0) { $0 + $1.count },
                                        writeSucceeded: written)
                self.read(token)
            }
        }
    }
}
