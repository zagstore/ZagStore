# Section 10: `Zag Transport` (design only, no code in this phase)

Goal: interchangeable providers with as little refactoring as possible.
Pairing, signing identities and ownership stay out of the transport
entirely. The Rust core already takes `device_ip` on all 9 FFI entry points,
so the seam belongs on the Swift side.

## The seam

```swift
/// Where the device's own services are reached, and how that was established.
struct ZagDeviceEndpoint: Equatable, Sendable {
    var host: String                 // "10.7.0.1" today; in-subnet /32 or "127.0.0.1" later
    var controlPort: UInt16          // 49152 default (already user-editable)
    var lockdownPort: UInt16         // 62078
    var boundInterface: String?      // iOS 16 IP_BOUND_IF target, if the provider needs one
    var provider: ZagTransportProviderID
}

enum ZagTransportProviderID: String, Codable, Sendable {
    case localDevVPN, wireGuardLoopback, builtInTunnel, customReflector, directLoopback
}

protocol ZagTransportProvider: Sendable {
    var id: ZagTransportProviderID { get }
    /// Cheap, local: is this provider's tunnel/endpoint present at all?
    func discover() async -> ZagDeviceEndpoint?
    /// Whether this provider is affected by the cellular classification
    /// (Mobile Data Fix), so the coordinator does not guess from names.
    var needsMobileDataFix: Bool { get }
}
```

Readiness has three levels, and each is reported separately in the UI and
diagnostics:

1. **Present**: the provider found its endpoint (interface or listener
   exists). This replaces `ZagTunnelInterface.isLocalDevTunnel`.
2. **Reachable**: TCP to `host:controlPort` (iOS 17+) or `host:lockdownPort`
   (iOS 16) connects and is not reset while idle. This replaces the current
   `ZagLocalVPNMonitor` probe, parameterised by endpoint.
3. **Authenticated**: the existing Gate2 or lockdown health check passes up to
   the service lookup, without the AFC write. Only this level enables
   Install, Update All, Refresh All and self-update.

## Minimal change list (when approved)

- Replace the 9 literals (CODE-MAP.md §2) with
  `ZagTransport.current.endpoint.host`. This is mechanical, and the behaviour
  is identical while the default provider is LocalDevVPN.
- Generalise `ZagLocalVPNMonitor` to a `ZagTransportMonitor` that asks the
  active provider, keeping its generation and cancellation logic as is.
- Settings → Installation: "Connection" section with provider picker,
  advanced host/tunnel fields (as LocalDevVPN itself offers), and the three
  readiness levels.
- Move LocalDevVPN wording behind the provider, giving each provider its own
  setup text. That covers 67 lines across 21 files, done once.
- IDeviceKitten (approval needed): accept a host and an optional interface
  instead of `10.7.0.1` and the `10.7.` filter.

## Not changed

Rust core, pairing storage and handoff, Zsign and signing adapters, Anisette,
batch, renewal, self-update and installation coordinators (except that they
take the endpoint), the shared device queue, and the loopback-only pairing
host checks in `rust-core` (`is_same_pairing_device`). Those checks are a
security boundary and are unrelated to the device transport.
