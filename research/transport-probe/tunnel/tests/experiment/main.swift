import Foundation

let baseline = TunnelExperiment()
precondition(TunnelExperiment(configuration: nil) == baseline)
precondition(TunnelExperiment(configuration: [:]) == baseline)
precondition(TunnelExperiment(configuration: ["routeMode": "unknown"]) == nil)
precondition(TunnelExperiment(configuration: ["mtuMode": 1500]) == nil)
for route in TunnelExperiment.Route.allCases {
    for mtu in TunnelExperiment.MTU.allCases {
        var mode = baseline
        mode.route = route
        mode.mtu = mtu
        precondition(TunnelExperiment(configuration: mode.providerConfiguration) == mode)
        var stats = TunnelDiagnostics(experiment: mode)
        stats.record(received: 4, reflected: 3, bytes: 120, writeSucceeded: true)
        stats.record(received: 2, reflected: 1, bytes: 40, writeSucceeded: false)
        stats.record(received: 1, reflected: 0, bytes: 0, writeSucceeded: false)
        precondition(stats.batches == 3 && stats.received == 7 && stats.reflected == 4)
        precondition(stats.dropped == 3 && stats.reflectedBytes == 160 && stats.rejectedWrites == 1)
        let encoded = try JSONEncoder().encode(stats)
        let decoded = try JSONDecoder().decode(TunnelDiagnostics.self, from: encoded)
        precondition(decoded == stats)
    }
}
print("PASS: four route/MTU combinations, strict configuration parsing, counter arithmetic and snapshot round trip")
