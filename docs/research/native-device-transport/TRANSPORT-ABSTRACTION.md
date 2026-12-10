# Section 10 / Phase 2 §4: `Zag Transport` (design only, no code in this phase)

Goal: one device-transport configuration with interchangeable providers:
LocalDevVPN, WireGuard, an integrated Zag tunnel for authorised identities,
and manually configured compatible reflectors. Pairing records, signing
identities, application ownership, signing and installation code are not
provider-specific and do not change.

The Rust core already takes `device_ip` on all 9 FFI entry points, so the
seam is a Swift value plus one IDeviceKitten change for iOS 16.

## 1. The seam

```swift
/// Where the device's own services are reached for this attempt.
struct ZagDeviceEndpoint: Equatable, Sendable {
    var peer: String              // IPv4 literal; "10.7.0.1" by default
    var controlPort: UInt16       // RemotePairing; 49152 default, Bonjour-discovered when it moves
    var lockdownPort: UInt16      // 62078
    var tunnelInterface: String?  // utun/ipsec name carrying `peer`, for iOS 16 IP_BOUND_IF
    var provider: ZagTransportProviderID
}

enum ZagTransportProviderID: String, Codable, Sendable {
    case localDevVPN        // third-party app, peer configured to match its settings
    case wireGuard          // official WireGuard app + Zag's loopback endpoint (WIREGUARD-ENDPOINT.md)
    case zagTunnel          // integrated NE, authorised identities only (NATIVE-TUNNEL.md)
    case manual             // any reflector: Loon, Clash-type, router, Tailscale
}

protocol ZagTransportProvider: Sendable {
    var id: ZagTransportProviderID { get }
    /// Local and cheap: the provider's tunnel or listener exists. Never readiness.
    func locate() async -> ZagDeviceEndpoint?
    /// Provider-specific setup state shown in Settings (e.g. "WireGuard
    /// configuration not yet imported"), never used to gate installs.
    func setupState() async -> ZagTransportSetupState
}
```

There is **one** active provider, chosen in Settings. The default is
`localDevVPN` with peer `10.7.0.1`, so existing users see no change.

## 2. Readiness: authenticated, not interface-based

| Level | Meaning | Source | Gates |
|---|---|---|---|
| Located | the provider's tunnel or listener exists | `locate()` | nothing; UI hint only |
| Reachable | TCP to `peer:controlPort` (iOS 17+) or `peer:lockdownPort` (iOS 16) connects **and survives 2 s idle** | generalised `ZagLocalVPNMonitor` probe | nothing; diagnostic only |
| Verified | the saved pairing authenticates **this** device: Pair-Verify with the saved RP pairing (only the paired device holds the key), or a lockdown session plus `UniqueDeviceID` matching the pairing record | existing Gate2 / lockdown health steps up to the service lookup, **no AFC write** | Install, Update All, Refresh All, profile-only renewal, self-update, uninstall |

"Verified" is cached per (provider, peer, network path). It is invalidated by
the existing `NWPathMonitor` path changes, a pairing change or any session
failure. A connection that only reaches TCP is never reported as a working
installation transport.

## 3. Every hard-coded address, and its replacement

| # | Location (main `8ed0f17a`) | Today | Becomes |
|---|---|---|---|
| 1-5 | `ZagRPPairingCore.swift:798, 849, 898, 1061, 1136` | `deviceIP: String = "10.7.0.1"` defaults | the parameter loses its default; callers pass `endpoint.peer` |
| 6 | `ZagSelfUpdateCoordinator.swift:1460` | literal | `ZagTransport.verifiedEndpoint().peer`, captured **before** staging (WIREGUARD-ENDPOINT.md §6) |
| 7 | `LibraryView.swift:1579` | literal (uninstall) | `ZagTransport.verifiedEndpoint().peer` |
| 8 | `ZagDeviceLink.swift:10` `peerAddress` | constant used by `ZagLockdownProbe` and `ZagDeveloperAccountLive:78` | computed from the active endpoint |
| 9 | `ZagDeviceTransport.swift:29` `peerAddress` | constant, error text | computed; error text names the active provider |
| 10 | `ZagDeviceLink.swift:415-421` `isLocalDevTunnel` | `utun*` + `10.7.x.x` ⇒ "VPN ready" | the `localDevVPN` provider's `locate()` only; it never gates anything |
| 11 | IDeviceKitten `Heartbeat.swift:50` | `ipAddress = "10.7.0.1"` | `ipAddress` injected by Zag Store (**approved IDeviceKitten change required**) |
| 12 | IDeviceKitten `Heartbeat+checks.swift:53` | only `10.7.` interfaces | the interface named by `endpoint.tunnelInterface`, else the interface that routes to `peer` |
| 13 | IDeviceKitten `Heartbeat+checks.swift:84` | binds only when `ipAddress == "10.7.0.1"` | binds whenever a tunnel interface is known, for any peer |

User-facing text (67 lines in 21 files) moves behind the provider's setup text.

## 4. Does address configuration need more?

- **Control-port discovery: already present.** `ZagLocalRemotePairingDiscovery`
  browses `_remotepairing._tcp` and matches adverts to the device's own
  addresses (`ZagLocalVPNMonitor.swift:336`, `ZagDeviceLink.discoveredControlPort`).
  It stays as is and is transport-independent. Lockdown 62078 is fixed by iOS.
- **Subnet-aware peers: not required today, supported anyway.** The iOS
  26.4+ report (EVIDENCE.md §2) says lockdownd resets connections whose
  source is outside the Wi-Fi subnet. Our physical results contradict it on
  iOS 27.2 (§7a): `10.7.0.1` passed, even with no Wi-Fi at all. A provider
  can still say "peer = derived at run time" if a future release needs it.
  SideStore's minimuxer now does this (`utun address + 1`). The seam supports
  it through `locate()`. LocalDevVPN and manual providers read the peer from
  configuration or derive it from the tunnel interface. The Zag tunnel owns
  its addresses and can choose in-subnet `/32`s per network. WireGuard cannot
  do that with a static configuration (WIREGUARD-ENDPOINT.md §5).
- **IPv6: not needed.** LocalDevVPN and em_proxy reflect IPv4 only, and every
  working deployment is IPv4. The endpoint stores a literal, so IPv6 can be
  added later without changing callers. The transport probe also tests `::1`
  for completeness.

## 5. What does not change

Rust core, pairing storage and handoff, Zsign and the signing adapters,
Anisette, `ZagBatchCoordinator`, renewal, `ZagSelfUpdateCoordinator` and the
installation coordinators (they receive an endpoint instead of a literal),
the shared device queue, ownership checks, and the loopback-only pairing host
checks in `rust-core` (`is_same_pairing_device`). Those checks are a security
boundary unrelated to the device transport.
