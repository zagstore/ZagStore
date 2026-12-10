# Native device transport: research for Zag Store 1.1.0

Branch `research/native-device-transport`, based on main `8ed0f17a`. Stable
baseline: tag `v1.0.1` = `1467628b`, Zag Loader 1.2.0 (5). This is research
only. Nothing here changes production, published releases, manifests, pairing
records or the Stable application, and nothing is to be merged into main.

| File | Contents |
|---|---|
| [README.md](README.md) | A. conclusion, C. compatibility matrix, D. roadmap, E. go/no-go |
| [EVIDENCE.md](EVIDENCE.md) | B. evidence, each finding labelled Proven, Reported or Assumption |
| [CODE-MAP.md](CODE-MAP.md) | Section 3 audit: every VPN address, interface assumption and readiness check; dependency map |
| [TRANSPORT-ABSTRACTION.md](TRANSPORT-ABSTRACTION.md) | Section 10: the proposed `Zag Transport` seam (design only, no code) |
| [DEVICE-PROBE-PLAN.md](DEVICE-PROBE-PLAN.md) | Section 8: read-only probes and the controlled install test, for approval |
| [WIREGUARD-ENDPOINT.md](WIREGUARD-ENDPOINT.md) | Phase 2 §5: original in-app WireGuard endpoint, keys, licences, self-update lifecycle |
| [NATIVE-TUNNEL.md](NATIVE-TUNNEL.md) | Phase 2 §6: integrated tunnel authorisation, packaging and distribution |
| [ARCHIVE-COMPRESSION.md](ARCHIVE-COMPRESSION.md) | Phase 2 §7: stored vs deflated archives, Mac measurement, device plan |
| [`research/transport-probe/`](../../../research/transport-probe/README.md) | Phase 2 Test 3: standalone legacy loopback diagnostic app |
| [`research/transport-lab/`](../../../research/transport-lab/README.md) | Phase 3: WireGuard endpoint prototype, validation, self-update lifecycle, benchmark; **recovery procedure** |

Research date: 2026-12-10. Upstream revisions are pinned in EVIDENCE.md.

## A. Executive conclusion

1. **Why LocalDevVPN is needed (OS restriction, not inherited assumption).**
   Zag Store talks to the iPhone's own lockdownd (iOS 16, port 62078) and
   remotepairingd (iOS 17+, port 49152). These services are reachable from the
   app on loopback at the TCP level, but they treat a loopback-originated
   session differently from one that arrives on a network interface. Every
   working on-device solution we found (StosVPN, LocalDevVPN, em_proxy,
   Loon's `reflect`, the SiamSadik fork) does the same one thing: a Network
   Extension packet tunnel swaps the IPv4 source and destination so the
   device's own connection re-enters its TCP stack from a non-loopback
   address on a `utun` interface. The VPN carries no traffic off the device.
   It is a reflector.

   Inherited assumptions, which are ours to remove: the fixed peer
   `10.7.0.1`, the `utun` + `10.7.0.0/16` readiness heuristic, and the
   wording that names LocalDevVPN. Zag Store has 9 peer-address literals and
   one interface heuristic; IDeviceKitten has 3 more on the iOS 16 path
   (CODE-MAP.md).

2. **VPN-free communication fails on modern iOS at the authentication stage.**
   This was tested physically on 4 November 2026 on an iPhone 15 Pro Max
   running iOS 27.2 (EVIDENCE.md §7a). `127.0.0.1:49152` accepts TCP, but
   remotepairingd resets the connection (os error 54) after reading the
   Pair-Verify request: 188 bytes sent, 9 received. Community tests point the
   same way (Loon `[Host]` mapping to `127.0.0.1` and to the device's own
   Wi-Fi address; 11/11 refused from a LAN reflector). **iOS 16 legacy
   lockdown on loopback has never been tested.** That is Test 3, the one
   remaining VPN-free experiment (DEVICE-PROBE-PLAN.md).

3. **A native Zag tunnel cannot serve free Apple ID users.** Apple's own
   capability catalogue, shipped inside Xcode on this Mac, lists the
   Network Extensions and Personal VPN capabilities for the Developer Program,
   Enterprise and University teams only, and not for `XCODE_FREE_PROGRAM`
   (App Groups and Increased Memory Limit, by contrast, include it). A
   Free Personal Team profile cannot carry
   `com.apple.developer.networking.networkextension`, and an extension without
   it will not start. Entitlement injection is not authorisation and is
   excluded. A built-in tunnel is therefore feasible **only** for Zag Store
   builds signed with a paid or imported certificate whose App ID has the
   capability (and on TrollStore). It cannot be the universal answer.

4. **The universal answer is a provider-neutral transport with
   more than one obtainable reflector.** Every reflector produces the same
   wire behaviour. Zag Store's pairing, signing, ownership, installation
   proxy, AFC, misagent and coordinators do not depend on which one is used.
   They only need a peer address that reaches the device's own services.
   The recommended 1.1.0 change is to stop hard-coding the peer, detect
   readiness by authenticated capability instead of interface name, and
   support several reflectors:
   - LocalDevVPN, while installed copies still work;
   - the official WireGuard app paired with an in-app loopback WireGuard
     endpoint (the em_proxy technique, reimplemented rather than linked, for
     licence reasons);
   - a built-in Zag tunnel for certificate-signed builds;
   - generic "any VPN that reflects" (Loon, Clash-type TUN apps, routers,
     Tailscale) as advanced manual configuration.

5. **The Reddit `127.0.0.1.sslip.io` method is conventional OTA.** It uses
   `itms-services` through a local HTTPS server, with a public wildcard DNS
   name that resolves to loopback so that a trusted certificate can be
   presented. It needs no new transport and no pairing, and it cannot install
   profiles alone. iOS shows a confirmation for each app. It fails the
   requirements for routine installs, Update All, renewal and self-update,
   and is rejected as a primary method, as the brief already says. Zag Store
   contains no `itms-services` server today.

6. **Performance: measure before touching the signer.** Instrumentation
   already covers most phases (CODE-MAP.md §5). One cheap, transport-adjacent
   finding: the free-account install path re-zips the signed bundle with
   **default deflate compression** (`ZagFreeAccountRPPairingInstaller.swift:130`)
   only to send it a few centimetres over a local reflector, while the
   TrollStore path already uses `.NoCompression`. That is a measurement
   candidate for 1.1.0, not a change made here. No Zsign or Swift signer
   rewrite is proposed.

## C. Compatibility matrix

Key: ✅ yes · ⚠️ conditional · ❌ no · ❓ unproven, needs the probe named

| Option | Free Apple ID | Imported cert | iOS 16 (legacy) | iOS 17+ (RP) | Separate VPN app | Pairing reused | Per-install confirmation | Profile-only renewal | Self-update | Update/Refresh All | Background | Distribution feasibility | Complexity | Security | Maintenance |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| **Today: LocalDevVPN** | ✅ | ✅ | ✅ | ✅ | yes | ✅ | none | ✅ | ✅ | ✅ | ⚠️ as today | ❌ removed from App Store; existing installs only | none | good: on-device, /32 routes | single external dependency |
| **VPN-free (loopback / own IP)** | ❌ modern · ❓ legacy (Test 3) | ❌ modern | ❓ Test 3 | ❌ reset at Pair-Verify (iOS 27.2, 4 Nov 2026) | no | ✅ | none | ❓ | ❓ | ❓ | ❓ | n/a | low if it works | best | best |
| **Built-in Zag tunnel (integrated NE)** | ❌ entitlement | ✅ capability on App ID | ✅ | ✅ | no | ✅ | none | ✅ | ⚠️ the update must keep the extension signed | ✅ | ⚠️ on-demand rules | ⚠️ paid/imported builds, TrollStore | medium | good: same code as LocalDevVPN, /32 only | ours |
| **Zag companion tunnel app** | ❌ entitlement | ✅ | ✅ | ✅ | yes (ours) | ✅ | none | ✅ | ✅ | ✅ | ⚠️ | ⚠️ same signing limits, plus one more app to renew | medium | good | ours, plus a second app |
| **WireGuard app + in-app loopback endpoint** | ✅ the WireGuard app is App Store-signed | ✅ | ✅ | ✅ | yes (WireGuard) | ✅ | none | ✅ | ✅ | ✅ | ⚠️ Zag Store must be running to answer | ✅ WireGuard is widely available | medium | ⚠️ needs per-install keys, not em_proxy's published ones | low: WireGuard is stable and multi-vendor |
| **Other reflecting VPN apps (Loon, Clash-type)** | ✅ | ✅ | ❓ | ✅ reported | yes | ✅ | none | ✅ | ✅ | ✅ | ⚠️ | ⚠️ some paid or region-limited; Loon 3.5.4 dropped `reflect` | low for us (configuration) | ⚠️ general-purpose proxy apps | theirs, can regress |
| **Off-device reflector (router, Tailscale)** | ✅ | ✅ | ❓ | ⚠️ contradicted on iOS 26.4+ | router/tailnet | ✅ | none | ✅ | ✅ | ✅ | ⚠️ only on that network | ⚠️ technical users only | high for users | ⚠️ device services exposed to the reflector host | theirs |
| **OTA `itms-services` (sslip.io)** | ✅ | ✅ | ✅ | ✅ | no | not used | **every install** | ❌ | ❌ confirmation | ❌ confirmation each | ❌ | ✅ | low | ⚠️ local TLS cert | n/a: **rejected** |

The rows that preserve all the Section 2 requirements are the reflectors.
None of them changes pairing, signing identity or ownership. They differ only
in who provides the packet tunnel.

## D. Roadmap

**Immediate (research branch, then 1.0.x/1.1.0 behind review):**

1. The modern-device probes were done on 4 November 2026 (EVIDENCE.md §7a).
   Run Test 3 on the iPhone 8 (DEVICE-PROBE-PLAN.md). Its result decides whether
   anything VPN-free is worth pursuing. *No dependency.*
2. Introduce the `Zag Transport` seam (TRANSPORT-ABSTRACTION.md): one
   `ZagDeviceEndpoint` value replacing the 12 Zag Store literals, with
   readiness taken from the authenticated health check rather than
   `utun` + `10.7.x.x`. Default stays `10.7.0.1`, so LocalDevVPN users see no
   change. *Depends on 1 only for which providers to list.*
3. Make the peer and tunnel addresses configurable, to match LocalDevVPN's own
   "custom device IP / tunnel IP" settings (users who followed the reported
   iOS 26.4+ in-subnet `/32` advice need this; our own iOS 27.2 evidence shows
   the default `10.7.0.1` works). *Depends on 2. IDeviceKitten's legacy heartbeat hard-codes
   `10.7.0.1` and checks for `10.7.` itself, so iOS 16 needs an approved
   IDeviceKitten change before the legacy path can follow.*

**Medium term (1.1.0):**

4. A WireGuard provider: an in-app loopback WireGuard responder, using
   boringtun (BSD-3-Clause) or an equivalent and our own header swap, with
   a per-installation key pair generated on the device and stored in the
   Keychain. Zag Store exports a WireGuard configuration for the official app.
   *Depends on 2. Needs P5 to confirm WireGuard behaviour on both devices.*
5. A built-in Zag tunnel extension for certificate-signed and TrollStore
   builds, offered only when the signing identity's profile actually contains
   the Network Extension entitlement (read back from the embedded profile, not
   assumed). *Depends on 2. Adds an App ID per extension, which matters for
   the free-team 3-App-ID limit only if we ever tried to ship it there; we
   should not.*
6. A free-account install transfer measurement: `.NoCompression` against
   `.DefaultCompression` on the same apps, through the reflector.
   *Independent.*

**Long term:**

7. Revisit VPN-free only if Test 3 passes on iOS 16, or a future iOS release gives a specific reason.
8. Consider a companion tunnel app only if 5 is blocked for imported
   certificates in practice; the user prefers no separate app.
9. Track SideStore's Swift minimuxer, which now derives the peer from the
   active `utun`/`ipsec` interface (`utun IP + 1`). This is evidence that
   interface-derived peers are the direction the ecosystem has taken.

## E. Go / no-go

| Decision | Call | Condition that would change it |
|---|---|---|
| VPN-free transport as the 1.1.0 primary | **No-go**: modern iOS proven to reset at Pair-Verify (iOS 27.2, 4 Nov 2026); legacy pending Test 3 | Test 3 authenticates and lists inventory over loopback on iOS 16 (legacy only) |
| Built-in tunnel for free Apple ID builds | **No-go** | Apple adds Network Extensions to free teams (catalogue `validTeamTypes`) |
| Built-in tunnel for paid/imported-certificate builds | **Go, medium term** | Fails if P5-style testing shows the extension cannot start under imported identities |
| Separate Zag companion VPN app | **Not now** | Only if the integrated extension proves unworkable |
| `Zag Transport` seam and configurable peer | **Go, immediate** | None; LocalDevVPN behaviour stays the default |
| WireGuard provider (own implementation) | **Go, medium term** | P5 failure on either device |
| Linking em_proxy or minimuxer code directly | **No-go** | AGPL-3.0 obligations and em_proxy's published keys; reimplement instead |
| Copying LocalDevVPN/StosVPN code | **No-go** | Licence forbids rebranded redistribution; the technique (about 20 lines) is not the issue |
| OTA `itms-services` as primary | **No-go** (rejected by brief) | n/a |
| Signer (Zsign) rewrite in this phase | **No-go** (out of scope by brief) | n/a |

## F. Artifacts

These five files, committed only to `research/native-device-transport`. The
branch is not pushed and nothing is merged into main.
