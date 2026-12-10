# Zag Transport Lab and Zag Bench Payload (research only)

Two disposable apps with their own bundle identities. Neither is Zag Store,
neither can read Zag Store's data, and neither ever signs anything or talks
to Apple.

| App | Bundle ID (before signing) | Purpose |
|---|---|---|
| Transport Lab | `app.zagstore.research.transportlab` | WireGuard-compatible loopback endpoint; authenticated validation; profile install and readback; self-update lifecycle; benchmark runner |
| Bench Payload | `app.zagstore.research.benchpayload` | the only app the benchmark installs. 84 MB with Zag Store 1.0.1's size and compressibility mix; its borrowed binaries are neutralised data, and its only code is its own small executable |

Both are installed and signed **by your Stable Zag Store on the phone**, with
the identity it already uses. No second Apple ID session, no new
certificate, no pairing.

## What is real and what is approximated

- **iOS 17+**: identity, inventory, AFC, profile install and readback, and
  self-update run Zag Store's own production device core
  (`RPPairingCore/rust-core`, compiled in unchanged). `build.rs` makes two
  asserted substitutions: the self-update branch recognises the lab's
  bundle ID instead of Zag Store's, and the session helper is made visible to
  the benchmark.
- **iOS 16**: a lockdown session with the imported pairing record through
  `idevice`, the same library family. Zag Store 1.0.1 uses IDeviceKitten,
  which also binds the socket to the tunnel interface; the lab does not.
  The network path is the same: TCP to `10.7.0.1:62078` through the active
  tunnel.
- **Packaging**: zlib deflate at the same levels Zag Store's minizip-based
  packaging uses: 6 (current default), 1 (low), 0 (stored).

## Proven on the Mac before any device use

`cargo test --release` gives 27 passing tests. That includes all of Zag
Store's own core tests, compiled with the substitutions, and:

- a full WireGuard handshake against an independent boringtun initiator over
  real loopback UDP: the client-to-peer packet is reflected, and a packet to
  any other destination is dropped;
- the reflect filter refuses other destinations, the reverse direction, IPv6
  and truncated packets, leaving them untouched;
- fresh, unique key sets with consistent public keys;
- identical content and executable permissions at every compression level.

## Recovery procedure (read before testing)

Nothing below can affect the Stable Zag Store, its pairing, its signing
identity or other apps. These are the steps if something goes wrong.

1. **Before starting:** in Stable Zag Store with LocalDevVPN on, run the
   normal health check once and note that it passes. This is the baseline
   to return to.
2. **Return to the normal setup at any time:** turn the WireGuard tunnel off
   in the WireGuard app, or select LocalDevVPN in Settings → VPN. iOS runs
   one VPN at a time.
3. **Lab or Bench Payload misbehaves:** delete the app from the Home Screen.
   Their data, including the lab's copy of the pairing record and its
   WireGuard keys, goes with it. Reinstall the IPA through Zag Store if
   needed.
4. **Self-update leaves the lab icon stuck on "Installing":** wait 2 minutes,
   then restart the phone. If the icon is still not usable, delete it and
   reinstall the lab IPA through Zag Store. Stable Zag Store is not
   involved.
5. **Temporary files:** every staged file is named `zag-lab-*`, removed after
   each operation, and its absence verified. After an interrupted run, use
   **Remove Leftover Lab Files from Staging**. It deletes only `zag-lab-*`
   files and reports anything that remains.
6. **WireGuard keys:** delete the tunnel in the WireGuard app and use
   **Regenerate Keys** in the lab. Keys never leave the device except in the
   configuration you hand to WireGuard. After import, **Forget Client Key**
   removes the client private key from the lab.
7. **Pairing:** the lab uses a copy. RemotePairing pair-verify changes nothing
   on the device, and the lab never calls pair-setup (production sessions
   have no pair-setup fallback). Deleting the lab deletes the copy.
8. **Profiles:** the lab reinstalls only its own embedded profile (identical
   bytes). After the lab is deleted, it remains until it expires, which is
   harmless.

## Free Apple ID app limit

A free Apple ID can run 3 sideloaded apps at once. If Stable Zag Store is one
of them, delete the Transport Probe once Test 3 is done, before installing
the lab and the Bench Payload.

## Test sequence

Each device: Wi-Fi on, Mobile Data off (the established requirement).

1. **Install** the lab and the Bench Payload through Zag Store. **Import the
   existing pairing record** into the lab. iOS 17+: Zag Store → RPPairing
   Diagnostics → Export Pairing File. iOS 16: the same lockdown file you gave
   Zag Store.
2. **LocalDevVPN baseline:** Provider = LocalDevVPN. Run **Verify Readiness**
   and **Profile Install + Readback**.
3. **WireGuard setup (one-time consent):** install the official WireGuard app.
   In the lab: Provider = WireGuard, **Generate Keys**, **Share Configuration
   with WireGuard** (or QR code). Accept iOS's "Add VPN Configuration" once,
   turn LocalDevVPN off and the WireGuard tunnel on, then tap **Forget Client
   Key**.
4. **WireGuard validation:** **Verify Readiness** (free-signed app,
   authenticated identity, installation proxy, inventory, AFC) and **Profile
   Install + Readback** (the device half of profile-only renewal). Check that
   no confirmation dialog appears.
5. **Lifecycle and interruptions:** send the lab to the background for
   1 minute, return, and Verify. Turn the WireGuard tunnel off and on, and
   Verify. Turn Wi-Fi off and on, and Verify. Each result is journalled
   with timings.
6. **Benchmark (batch path):** in Bench Payload, **Export Signed Copy** →
   Save to Files. In the lab, **Import Bench Payload Export** → **Run
   Benchmark**. That is nine sequential upgrades of the disposable app, with
   per-stage timings. Run it once over LocalDevVPN and once over WireGuard.
7. **Self-update** (approved; lab identity only): **Self-Update This Lab
   App**. Run it three times over WireGuard: (a) stay in the foreground; (b)
   press Home as soon as "Staged" appears, with the background assertion on;
   (c) the same with the assertion off. Reopen the lab each time; the result
   and the automatic re-verification are recorded.
8. **Copy Report** after each block, and paste it.

Reports carry stage codes, timings, counts and model/version only. Long
identifiers and non-research addresses are redacted, and keys are never
included.
