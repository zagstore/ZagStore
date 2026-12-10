# B. Evidence

Labels: **Proven** = read in source or Apple data by us · **Reported** =
claimed by a third party and not reproduced · **Assumption** = our inference.
All upstream reads were read-only (`gh api`), on 2026-12-10.

## Pinned upstream revisions

| Repository | Revision | Licence |
|---|---|---|
| SiamSadik/LocalDevVPN (original LocalDevVPN source by jkcoxson and stossy11, plus fork commits) | `1b9ff7a2d79b` (2026-08-16) | "StosVPN License": MIT-style terms plus attribution, and **no rebranded redistribution of the project** without written permission. `LICENSE-old` is plain MIT |
| SideStore/StosVPN | `010bc141e6c2` (2026-03-31) | as above |
| SideStore/em_proxy | `6e117e140ca7` (2026-08-26) | AGPL-3.0 |
| SideStore/minimuxer (develop) | `f7799c48a95a` (2026-12-05) | AGPL-3.0 |
| jkcoxson/idevice | `49e95846aede` (2026-12-02) | MIT |
| xddxdd/sidestore-vpn | `1cb5f5d94e6f` | see repo |
| shiqi917/sidestore-vpn-tailscale | `94cf7c15d37c` | see repo |
| luxvine/sidestore-loon | `6d53c9bdbdb3` (2026-12-10) | see repo |

## 1. LocalDevVPN is a reflector (Proven)

`TunnelProv/PacketTunnelProvider.swift` (77 lines):

- `NEPacketTunnelNetworkSettings(tunnelRemoteAddress: tunnelDeviceIp)`;
  defaults are device `10.7.0.0` and fake peer `10.7.0.1`, overridable
  through `TunnelDeviceIP` and `TunnelFakeIP` start options;
- IPv4 only. The address is a `/32`, there is one included `/32` route to the
  fake peer, and `excludedRoutes = [.default()]`, so no other traffic enters
  the tunnel;
- `packetFlow.readPackets`: for each IPv4 packet, if src == device, src :=
  fake, and if dst == fake, dst := device; then `writePackets`. No checksum
  update is needed because the TCP pseudo-header sum is unchanged by
  swapping. There is no other logic, no off-device traffic and no
  authentication.

Entitlements: the extension has `com.apple.developer.networking.networkextension = [packet-tunnel-provider]`;
the app adds `com.apple.developer.networking.vpn.api = [allow-vpn]`.

## 2. iOS 26.4+ change (Reported)

Fork commit `cdbc3299`: "iOS 26.4+ lockdown … resets connections whose source
IP is outside the WiFi subnet". The fix uses two unused in-subnet `/32`
addresses (tunnel = Wi-Fi IP + 1, peer = Wi-Fi IP + 2) with a `/32` included
route. NRG-Wardog's guide gives the same configuration for the official
LocalDevVPN ("two unused same-subnet /32 addresses").

**Assumption:** on iOS 26.4+, the fixed `10.7.0.1` peer may stop working for
lockdownd-backed services, so Zag Store needs a configurable peer. Our
iPhone 15 Pro Max OS version decides whether this already applies (P1).

## 3. em_proxy: WireGuard without an extension of our own (Proven)

- The README says it is "designed to work around the loopback limitations on
  iOS". It is a userspace WireGuard server on `127.0.0.1` using boringtun.
- `src/lib.rs:167-172`: on `WriteToTunnelV4`, swap bytes 12-15 with 16-19
  (src/dst) and encapsulate back. IPv6 is not reflected.
- The official WireGuard app provides the packet tunnel (App Store-signed, so
  it is entitled). The SideStore app only runs a UDP socket, which needs no
  entitlement. **This is the only on-device design that works with a
  free-signed Zag Store**, because the entitled part is someone else's
  App Store app.
- `keys/server_privatekey` and `keys/client_privatekey` are committed to the
  public repo and compiled in (`include_str!`, line 69). All users share one
  key pair. The exposure is limited, because the endpoint is loopback-only,
  but we would generate per-installation keys.
- Licence AGPL-3.0. Reimplementing the technique (boringtun BSD-3-Clause plus
  a 4-byte swap) avoids importing AGPL obligations.

## 4. SideStore has moved to an interface-derived peer (Proven)

minimuxer `develop` (Swift rewrite, 2026):

- `NetworkIfaceScanner.swift` classifies tunnels as `utun` **or `ipsec`**,
  snapshots the routing table and finds subnet routes;
- `DeviceEndpoint` holds a runtime-updated device IP (no constant);
- the constants still include lockdownd 62078, RemotePairing 49152 and
  the em_proxy port 51820.

shiqi917's README reports the result: "derives its dial target from the
active VPN interface: `<utun interface IP> + 1`". **Proven in structure;**
we have not traced the exact derivation line.

## 5. Other reflectors (Reported)

- **Loon** (`luxvine/sidestore-loon`): `[IP Rewrite] 10.7.0.1 = reflect`
  works in TestFlight 3.5.3. Version 3.5.4 removed `reflect`; its
  `[Host] 10.7.0.1 = 127.0.0.1` and `[Host] 10.7.0.1 = <own en0 IP>`
  variants failed ("connection down"). A LAN/NAS reflector got 11/11
  `ConnectionRefused` from the phone. The author concludes that only an
  on-device NE works. This shows a third-party reflector can regress without
  warning.
- **Clash Mi** (`tom-snow/Sidestore-ClashMi`): a TUN profile replacing
  LocalDevVPN/StosVPN.
- **Off-device** (`xddxdd/sidestore-vpn`, `shiqi917/...-tailscale`): a Linux
  TUN that swaps src/dst, reached by a static route or a Tailscale node.
  xddxdd: "will not work if there are stateful NAT layers". Tailscale:
  "Cellular-only refresh is impossible at the OS level … ports 62078/49152
  are closed on cellular". This **contradicts** Loon's LAN result. The likely
  explanation (Assumption) is the iOS 26.4 subnet check, or a source address
  outside the LAN subnet.

## 6. Entitlement availability (Proven)

`Xcode.app/…/DVTPortal.framework/Resources/DVTPortalCachedPortalCapabilities.json`
(Apple's capability catalogue shipped with Xcode on this Mac):

| Capability | `validTeamTypes` |
|---|---|
| Network Extensions (`packet-tunnel-provider`, `app-proxy-provider`, …) | ENTERPRISE, DEVELOPER_PROGRAM, UNIVERSITY |
| Personal VPN (`allow-vpn`) | ENTERPRISE, DEVELOPER_PROGRAM, UNIVERSITY |
| App Groups (control) | ENTERPRISE, DEVELOPER_PROGRAM, UNIVERSITY, **XCODE_FREE_PROGRAM** |
| Increased Memory Limit (control) | …, **XCODE_FREE_PROGRAM** |

Distribution types for Network Extensions: Development, Ad hoc, App Store,
Developer ID. `distributionApprovalRequired: false`, so a paid team enables it
on an App ID without a request. This matches the repo's own
`docs/free-developer-accounts/README.md:226`.

Consequences:

- **Free Personal Team:** cannot obtain it. The SiamSadik fork's "Use Main
  Profile" note (commit `8b7896a9`) concerns App-ID count, and does not
  establish that the tunnel then runs under a free profile. **Assumption:** it
  does not, because AMFI rejects restricted entitlements absent from the
  profile.
- **Paid / imported certificate:** available, but the extension needs its
  own App ID (`<app>.TunnelProv`) with the capability enabled and a matching
  profile. Zag's imported-certificate flow must provision the extension like
  any other plug-in.
- **App Store:** permitted category (VPN apps exist), but Zag Store is not an
  App Store app.
- **TrollStore:** arbitrary entitlements are honoured on supported versions.
  This is optional and does not cover iOS 16.7+/17.1+ generally.

## 7. Zag Store's own device evidence (Proven in code; results partly recorded)

- `d3894a51` (4 Nov): Connection Trace. It sends no data. It measures the
  tunnel, a no-cellular listener and RemotePairing via the tunnel, on the
  tunnel address directly and on `127.0.0.1`.
- `d7e6daaf` (4 Nov): "The trace showed RemotePairing accepting TCP on
  127.0.0.1:49152 on cellular while refusing 10.7.0.1:49152." That added
  "Run Loopback Health Check (Experimental)": the full Gate2 check
  (Pair-Verify, TLS-PSK, RSD, installation proxy, lookup, AFC PublicStaging
  write/verify/cleanup) against `127.0.0.1`. **Its result is not recorded in
  the repository.** It is the decisive VPN-free probe (P2).
- Trace findings logic (`ZagTransportTrace.swift:179-195`) distinguishes
  "rejects loopback without a request" from "rejects after reading the
  request".

## 7a. Historical physical results, 4 November 2026 (Proven: owner-recovered device results)

Device: iPhone 15 Pro Max (iPhone16,2), **iOS 27.2**, Zag Store build of that
date, LocalDevVPN with Zag's fixed peer `10.7.0.1`.

| Experiment | Result |
|---|---|
| Full health check, Wi-Fi + LocalDevVPN | RemotePairing ✓, TLS-PSK ✓, RSD ✓ (76 services), installation_proxy ✓, AFC ✓, inventory ✓ (207 apps), PublicStaging write and verify ✓; **623 ms total** |
| Direct loopback, `127.0.0.1:49152`, no tunnel | TCP **accepted**; Pair-Verify sent 188 bytes, received 9, then **connection reset by peer (os error 54)** |
| Lockdown `QueryType` on port 62078 | connection reset (endpoint not recorded in the recovered material) |
| Airplane Mode; and Mobile Data off | health checks ✓ |
| Mobile Data on | `10.7.0.1:49152` **refused (os error 61)**, repeatedly |
| Real IPA installation with **both Wi-Fi and Mobile Data off** | ✓ completed |

Corroborating log lines recovered from an earlier session transcript:
- 2026-11-04 21:47Z to 2026-11-05 13:28Z: repeated
  `Unable to reach RPPairing at 10.7.0.1:49152: Connection refused (os error 61)`;
- 2026-11-16 00:36Z: `RPPairing handshake failed: device socket io failed
  [io kind ConnectionReset; os error 54]`. The endpoint is not shown in the
  excerpt.

What this establishes:

1. **Modern VPN-free communication fails at the authentication stage, not at
   reachability.** remotepairingd accepts the loopback TCP connection, reads
   the Pair-Verify request and then resets. The rejection depends on where the
   connection comes from, not on whether anything is listening. This is the
   exact failing stage, and it does not need repeating unless a future iOS
   version gives a specific reason to re-check.
2. **The iOS 26.4+ "in-subnet source" report (§2) does not apply to this
   device.** On iOS 27.2 the out-of-subnet peer `10.7.0.1` passed, and it
   passed in Airplane Mode, where no Wi-Fi subnet exists at all.
3. **Wi-Fi is not required. What breaks the path is an active cellular
   path.** With Mobile Data on, the tunnel is refused. With no network at all,
   a real install succeeded. The Mobile Data Fix rationale is confirmed, and
   the reflector needs no network connectivity of its own.

## 8. Reddit `127.0.0.1.sslip.io` (Assumption, high confidence)

- `sslip.io` is public wildcard DNS: `127.0.0.1.sslip.io` resolves to
  `127.0.0.1`. Its only purpose here is to give a loopback HTTPS server a
  hostname, because `itms-services` requires HTTPS with a certificate iOS
  trusts.
- The "native install confirmation" is the `itms-services`
  "… would like to install …" alert, which is shown for every app.
- Signing speed would come from on-device Zsign, as in Zag Store. Skipping
  pairing, AFC and installation proxy removes our connection-setup cost, but
  adds an HTTPS download and a user tap.
- No transport is involved: installd downloads from the local server.
  Free Apple ID works for apps whose profile includes the device. There is no
  profile-only renewal, because OTA installs apps, not standalone profiles.
  No batch, background or self-update without a confirmation each time.
- Zag Store contains no `itms-services` or local OTA server
  (`grep` over `Feather/`).

Rejected as a primary method, as the brief requires.

## 9. LocalDevVPN availability (Proven, carried over)

App Store ID 6755608044 returns 404 for us, gb and de; iTunes lookup has no
results. The AltStore PAL source (`adp.se2crid.me`) is a third-party build.
