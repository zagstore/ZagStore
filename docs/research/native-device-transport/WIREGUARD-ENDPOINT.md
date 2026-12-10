# Phase 2 §5: an original WireGuard-compatible endpoint inside Zag Store

Status: design only. Nothing here is implemented. Physical validation is test
P5 (official WireGuard app on both devices), which comes after the four
approved tests.

## 1. Why this is the free-account answer

The Network Extension entitlement is unavailable to Free Personal Teams
(EVIDENCE.md §6). The official WireGuard app is App Store-signed and already
holds it. Zag Store then needs **no entitlement at all**: it only opens a UDP
socket on `127.0.0.1`, which any sandboxed app may do. This is the
architecture SideStore used for years (em_proxy). We do not reuse em_proxy's
code (AGPL-3.0) or its keys (published in its repository). We implement the
same idea independently.

## 2. Packet path

```
Zag Store device client ── TCP 10.7.0.1:62078/49152 ──▶ kernel
  route 10.7.0.1/32 → WireGuard utun (Address 10.7.1.1/32)
WireGuard NE ── encrypt ──▶ UDP 127.0.0.1:<port> ──▶ Zag endpoint (in Zag Store)
  decrypt (boringtun) → IPv4 packet src 10.7.1.1 dst 10.7.0.1
  accept only if src == client address and dst == peer, else drop
  swap src/dst → src 10.7.0.1 dst 10.7.1.1
  encrypt ──▶ UDP back to WireGuard NE ──▶ utun ──▶ kernel
lockdownd / remotepairingd receive a connection from 10.7.0.1 on a utun
```

The swap leaves the TCP checksum valid (the pseudo-header sum is unchanged).
Nothing leaves the device. The WireGuard configuration's `AllowedIPs` is the
single peer `/32`, so iOS routes no other traffic into the tunnel. Zag's
endpoint additionally refuses every packet that is not between exactly the
two configured addresses.

## 3. Components and licences

| Need | Choice | Licence | Notes |
|---|---|---|---|
| WireGuard Noise IK handshake, transport crypto, timers, cookie/replay | `boringtun` 0.7.1 (`noise::Tunn` only, no device/TUN code) | BSD-3-Clause | Cloudflare, maintained (pushed 2026-06). Same crate em_proxy uses; we use its public API, not em_proxy's code |
| X25519 key generation | `x25519-dalek` 3.0 (boringtun re-exports) | BSD-3-Clause | no hand-written primitives |
| AEAD / hashes | RustCrypto `chacha20poly1305`, `blake2`, `hmac` (boringtun dependencies) | MIT OR Apache-2.0 | |
| UDP socket, timers | `tokio` in the existing Rust core | MIT | |

All of these are compatible with Zag Store's GPL-3.0. No AGPL code is copied.
The swap and the address filter are about 40 lines of our own code. The
endpoint lives in the existing `rust-core` crate behind two new FFI calls
(`zag_wg_endpoint_start(port, keys…)`, `zag_wg_endpoint_stop()`). Zsign, the
signing pipeline and the installation coordinators are untouched.

## 4. Keys and configuration

- On first enabling the WireGuard provider, Zag Store generates **two fresh
  X25519 key pairs on the device**: endpoint (server) and client. Optionally
  it also generates a preshared key.
- The endpoint private key goes in the Keychain with
  `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (no iCloud sync, no
  backup migration, still available to background tasks).
- The client private key exists only long enough to build the configuration
  file. After the user confirms the import, Zag deletes it and keeps only the
  client public key. A lost configuration means regenerate both, never
  recover.
- A random UDP port in 49152-65535 is chosen once and stored. It is not 51820,
  so it never collides with em_proxy/SideStore on the same device.
- The exported configuration:

  ```
  [Interface]
  PrivateKey = <client private key, this installation only>
  Address = 10.7.1.1/32
  [Peer]
  PublicKey = <endpoint public key>
  PresharedKey = <optional>
  AllowedIPs = 10.7.0.1/32
  Endpoint = 127.0.0.1:<port>
  ```

  It is handed over with the share sheet ("Open in WireGuard") or as a QR
  code. iOS asks once to add the VPN configuration. That is the acceptable
  initial consent; no confirmation is ever shown per install. No
  `PersistentKeepalive`: the tunnel stays silent when unused.
- No relay, no server, no Anisette or signing dependency: the endpoint only
  ever talks to `127.0.0.1`.

The addresses `10.7.1.1` and `10.7.0.1` are chosen deliberately: they match
the LocalDevVPN convention, so the iOS 16 path (IDeviceKitten's `10.7.` tunnel
filter) works before the IDeviceKitten change in TRANSPORT-ABSTRACTION.md §3.

## 5. Limits

- **One VPN at a time.** iOS runs one VPN configuration at a time, so while
  WireGuard carries Zag traffic the user cannot run another VPN. This is the
  same as LocalDevVPN today.
- **No active cellular path.** Proven on 4 November 2026 (iOS 27.2) with
  LocalDevVPN: Mobile Data on means the tunnel is refused (os error 61);
  Airplane Mode, or Mobile Data off, works, including a real install with
  Wi-Fi also off. A WireGuard utun is expected to be classified the same
  way, so the existing Mobile Data Fix applies unchanged. P5 confirms this.
- **iOS 26.4+ in-subnet report: not applicable on our evidence.** On iOS
  27.2 the fixed `10.7.0.1` peer passed, even in Airplane Mode (EVIDENCE.md
  §7a), so a static WireGuard configuration with `10.7.x.x` addresses is
  expected to work. If a later iOS release introduces such a rule, the
  configurable endpoint (TRANSPORT-ABSTRACTION.md §4) is where it gets
  handled.

## 6. Lifecycle, background and self-update (critical acceptance criterion)

**Process lifetime.** The endpoint runs inside Zag Store, which is also the
only process that makes device requests. Whenever Zag Store can send a
request, the endpoint exists, and when Zag Store is suspended both stop
together. There is no case where a request is waiting for a reflector that
is not there, with one exception: bytes already written into the kernel send
buffer when the process is suspended or killed. LocalDevVPN, in its own
process, would still deliver those bytes. An in-process endpoint would not.

**Background operations.** Renewal and other background work already run in
background tasks. The endpoint starts before the first device request in
that task and stops when the task ends. The WireGuard app keeps the tunnel up
(manually or with on-demand rules). There is no fundamental reliability
problem beyond the one above, which the following rule addresses.

**Rule: hold a background assertion across every in-flight request.** Each
device operation (transfer, install command, profile install) runs inside
`UIApplication.beginBackgroundTask`. The assertion is released only after
the device has acknowledged the request. Today's code already has the
acknowledgement points: 209 (staged and size-verified), 211 (installation
proxy accepted the Upgrade), and profile install readback.

**Self-update, step by step** (`rust-core/src/lib.rs` `run_self_upgrade`,
callbacks 209 → 210 → 211):

1. The IPA is transferred and verified on the device (209). The endpoint is
   required and the app is in the foreground.
2. The `Upgrade` request is written (210). Its bytes still have to cross the
   in-process endpoint. A suspension at this moment would stall it, so the
   background assertion must still be held.
3. installation_proxy replies "accepted" (211). From this point installd
   owns the operation; Zag Store's process, and with it the endpoint, are no
   longer needed.
4. installd terminates Zag Store to replace the bundle. The client socket and
   the endpoint vanish together. This is **the same as today**: with
   LocalDevVPN, Zag Store, the client, is terminated at the same point, and
   1.0.1 self-updates complete in production. The only difference is that the
   device-side installation_proxy socket no longer receives a FIN/RST through
   the reflector, so it times out instead of closing. Progress messages are a
   few hundred bytes each, far below the socket buffer. **Assumption:**
   installd does not wait on installation_proxy's socket. **Must be proven**
   by the controlled self-update test below.
5. iOS launches the new Zag Store, or the user opens it. The endpoint starts
   early in launch with the persisted key and port. WireGuard re-handshakes
   automatically on the next packet. No reconfiguration is needed.

**Failure modes and what the user sees:**

| Moment | Effect | Recovery |
|---|---|---|
| suspended before 209 | transfer stalls | existing retry; the staged file is replaced next attempt |
| suspended between 210 and 211 | request may be undelivered | prevented by the background assertion; otherwise the existing "pending attempt" state and retry |
| terminated after 211 | normal self-update | the new version relaunches; the existing handoff state records `stagedOnDevice` |
| WireGuard tunnel off | Verified readiness fails before any write | Settings shows "Turn on WireGuard"; nothing starts |

**Acceptance test (needs separate approval; P5 after Tests 1-4):** on both
devices, LocalDevVPN off and WireGuard on with a research build:
(a) Verified readiness; (b) inventory and profile readback; (c) profile-only
renewal of one test app; (d) Update All with two test apps; (e) **Zag Store
self-update to a research build with the same bundle ID, run three times,
including once sent to the background between 210 and 211**. Pass: no
confirmation dialogs, ownership unchanged, the new version launches, and
readiness is verified again without user action.

## 7. Evidence from SideStore (Reported)

- WireGuard plus em_proxy worked from iOS 15 to iOS 18.
- In September 2026 it broke (SideStore #1486, #1488). The cause was traced
  to a SideStore minimuxer change (commit `a6675e98`), not to iOS.
- Users also report "works after reboot, eventually stops"; the cause is
  not identified.

This is why P5 is required on both devices before any commitment.
