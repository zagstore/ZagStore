# Beta 6: iOS/iPadOS 16 lockdown transport (2026-11-30)

Branch `claude-ios16-legacy-restoration`. Physical validation is still
required; nothing below has been run on a device yet.

## Diagnosis (Phase A)

Source evidence, without device logs (no iOS 16 simulator runtime is
installed and the iPad6,4 was not connected):

| Finding | Evidence | Effect | Fix |
| --- | --- | --- | --- |
| `.sheet` and `.onAppear` attached to a `Group` of three sections in `TunnelView` | SwiftUI applies a modifier on a `Group` to each child inside a `List`; the same Boolean drove three sheet presenters | Import Pairing File could start competing presentations | One presenter, attached to the list (`ZagLegacyInstallationView`) |
| `TimelineView(.animation)` in the Status row | Redraws the row every display frame while visible | Continuous main-thread work on A9X hardware | Removed; status is event-driven |
| Heartbeat `_startHeartbeat(provider: &provider)` | An `inout` access to `HeartbeatManager.provider` lasted for the whole heartbeat loop; installs and inventory read the same pointer from other threads and a restart overwrote it without freeing | Data race on a native handle; leaked providers | Providers are owned per session/operation (`makeProvider`) and freed |
| Heartbeat loop exit test compared a captured value with itself | `sessionId != currentSession` on two copies of the same parameter | Every Restart Heartbeat left the old loop running forever | Loop checks the shared session id |
| `HeartbeatManager.start` took `restartLock` on the caller's thread | Called from SwiftUI buttons and `FR.movePairing` on the main thread | The main thread could wait for a lock shared with device threads | `start` only enqueues on a serial control queue; the lock is never held across I/O |
| Unreachable device was never retried | `_establishHeartbeat` returned without scheduling a restart | Heartbeat stayed dead after LocalDevVPN connected | Backoff retry while enabled |
| iOS 16 had no installation backend beyond `InstallationProxy` | RPPairing workers, inventory, profiles, renewal and handoff all called the RPPairing core | Signing, renewal and Signing Setup could not finish | Gateway routing (below) |
| Mobile Data Fix and the VPN indicator probed port 49152 | No RemotePairing service on iOS 16 | Indicator always failed; a cellular install could be offered the Mobile Data shortcut wrongly | Probe the selected transport's port (62078) |
| Apps tab icon redrawn at 10 fps whenever a Zag Store update is available | Native tab bar re-snapshots the bitmap each frame | Constant main-thread work on Beta 5 devices that see Beta 6 | Spectrum is static on iOS 16 |

Not proven: which of these produced the reported freezes. Beta 6 therefore
logs every main-thread stall of 200 ms or more on iOS 16 (Settings → View Logs,
category Performance) so the physical test can confirm.

## Architecture (Phases B–D)

- `ZagDeviceTransport.current` is the only transport decision: lockdown on
  iOS/iPadOS 16, RPPairing on 17 and later (RemotePairing first shipped in
  iOS 17; this matches the boundary already used by the install dispatchers).
- `ZagRPPairingCore` is the device gateway for both. Each native worker entry
  point (install, uninstall, inventory, icons, profiles, health check) runs
  either the Rust RPPairing worker or `ZagLegacyLockdownWorker`. Both report
  the same callback codes, so job ownership, retries, self-update rules,
  installed-app identity checks, Refresh All and profile-only renewal are
  shared rather than duplicated.
- Lockdown identity: the UDID comes only from a lockdown session the device
  accepted with the pairing's host certificate. It is bound to the pairing's
  HostID; a different pairing never inherits it. A pairing file that names a
  different UDID is an identity mismatch.
- Signing Setup: the bootstrap path (no pairing) is transport-free; the
  paired path uses the lockdown inventory. Envelope, certificate, bundle,
  account, expiry and replay checks are unchanged. The desktop protocol is
  unchanged.
- Unsupported on iOS 16, with an explanation: on-device pairing creation,
  House Arrest diagnostics, SideStore pairing transfer.

## Compatibility and performance audit (second pass)

| Area | Finding | Change |
| --- | --- | --- |
| Settings, Certificates | `ZagNativeAppleIDs.catalog()` (1 + 2 × accounts keychain reads, possibly a write) ran during rendering, twice per certificate card | Account state is read once with the certificate list (`ZagCertificateAccountSnapshot`) |
| Library update decorations | Four `TimelineView`s at 30 fps run whenever updates exist; the update progress surface ran at full display rate | `ZagUpdateDecorationPolicy`: 12 fps ambient and 30 fps progress on iOS 16; iOS 17+ unchanged |
| Mobile Data Fix readiness | Probed RemotePairing (49152), so on iOS 16 it always reported "RemotePairing did not become reachable" | Probes the selected transport's port and names it |
| Diagnostics entry points | Settings (three links and a route) and Library opened RemotePairing diagnostics on iOS 16 | `ZagDeviceDiagnosticsView` selects lockdown diagnostics on iOS 16 |
| Navigation | One sheet-root `NavigationView`, one value `navigationDestination` at a stack root, no destinations inside lazy containers | No change needed |
| iOS 17+ APIs | Availability is compiler-checked against the 16.4 minimum; the build has no availability errors | No change needed |
| Polling and animations | Remaining loops are bounded or user-initiated; `repeatForever` animations run in the render server | No change needed |
| Transport | No feature calls the Rust RPPairing core outside the gateway; every native worker branches by `ZagDeviceTransport.current` | — |

Not measured on hardware: frame times and CPU. The stall log (Settings ›
View Logs, Performance) is the evidence to collect.

## Desktop pairing delivery and Signing Setup (Phases 2–3)

- Protocol and contract: docs/PAIRING-HANDOFF-PROTOCOL.md.
- After the identity step, Signing Setup offers "Use Pairing from This Mac"
  when the bootstrap advertises `pairingTransfer`. Nothing is requested before
  the user agrees. A different existing pairing is replaced only after a
  second confirmation and a successful live check. Otherwise it is restored,
  including after an interrupted run at the next launch.
- Pairing and installation are reported separately:
  - Pairing is `staged` (record valid, not yet confirmed) or `activated`
    (confirmed by a session with the exact UDID).
  - Installation ownership is verified separately. On the Installation
    screen this is the new **Self-Renewal** row: Ready, or Not Verified when
    only pairing exists.
- Desktop Apple ID transfer now works when Apple IDs are already signed in:
  - A different Apple ID is added without changing the others or the active
    selection.
  - An expired session of the same Apple ID is renewed in place, keeping its
    saved session.
  - Usable sessions are never overwritten, and signed-out Apple IDs are never
    resurrected.
- Unchanged:
  - Signing method selection: a completed desktop identity transfer selects
    Apple ID signing, as before.
  - Original signing ownership and certificate binding.
  - Refresh All concurrency.
  - Certificate-signed copies (`app.zagstore.ios`): they never receive a
    bootstrap.

## Integration review: Zag Loader `a5566639` / `fffdd811`

Zag Loader's sender (formerly zLoader; branch `claude-apple-auth-phase-c`,
`a5566639`) was
reviewed against the contract and run against Zag Store's receiver code by
`scripts/test-zag-pairing-zloader-interop.sh` (simulated device).

The later head `fffdd811` adds ARM64 CI, pinned native-usb dependencies,
the "Zag Loader" display name and the contribution URL
`https://zagstore.app/contribute`. It does not touch `handoff.py`,
`DesktopHandoff.swift`, `zag_installer.py` or `native-usb/src`, so the
results below apply to it. Zag Store never names the desktop app in its
interface (it says "the Mac"), so the rename needs no app change. The
bundle is still `zLoader.app` while its display name is "Zag Loader". That is
harmless, but keep it in mind for install paths and support instructions.

**Matches the contract:**

- Wire wrapper, labels, size limits (32 KB record, 64 KB payload, 96 KB wire).
- Request checks: HMAC, version, bootstrap, device (bootstrap and USB
  target), bundle, transport, accepted format, expiry window, recipient,
  transaction.
- Sealing: X25519, HKDF salt SHA-256(exact request bytes), info string,
  AES-GCM with the request bytes as AAD, sorted-key response.
- Acknowledgements: transaction binding, the null transaction only for
  `declined`/`unsupported`, Swift's omitted nil keys, the HostID digest
  checked for `activated`/`staged`/`unchanged`, and `staged` kept distinct
  from `activated`.
- Interrupted delivery resends the identical wire. The app ignores the
  partial file until it authenticates.
- A dedicated host is paired (new HostID and BUID, Trust prompt on the
  device). The Mac's own usbmuxd record is never exported, and the Mac's
  trust is checked again afterwards.
- Opt-in only: `ZAG_PAIRING_HANDOFF_DEV=1` with the `native-install-dev`
  helper, iPhone/iPad on 16.4–16.x over USB. With the 1.0.0 default (`0`)
  there is no `pairingTransfer` and Zag Store shows no pairing step; manual
  import is the path.

**Discrepancies and how they were resolved:**

| Finding | Resolution |
|---|---|
| The Mac answers one request per setup; the app offered Try Again after the Mac had answered, which could only time out | App: Try Again only when the request never reached the Mac |
| Each run pairs a new host, so a rerun always asks to replace and `unchanged` cannot occur | App copy explains it; contract recommends the Mac keep host digests and warn first (Zag Loader, not required for 1.0.0) |
| After `kept`/`rejected` the new host stays trusted on the device, unused | Contract recommends the Mac unpair it (Zag Loader, not required) |
| The dedicated host raises a Trust prompt that the app did not mention | App: hint under "Waiting for the Mac…" |
| The app's library also needs `RootPrivateKey` and `WiFiMACAddress` | Documented; lockdown `Pair` records include both |
| The Mac gives the app no failure signal if dedicated pairing fails (for example Trust denied); the app waits until setup expires | Left as is for v1: no protocol change without agreement. The app then says to start setup again |

Zag Loader's own `test_handoff.py` (16 tests) passes, and its
`DesktopPairingInteropTests` passes with the helper built from this branch's
envelope file.

## Regression failure classification (candidate `83a0b8fc`)

43 of 63 suites passed at `83a0b8fc` (46 with the corrections below). Every failure below also fails on the untouched
baseline `bad80a72` or comes from the environment, and none involves the
iOS 16 work. Logs are kept with the candidate IPA in
`~/Documents/ZagStore-Experimental-Builds/Beta6-1.0.0-build6-83a0b8fc/`.

**Obsolete tests.** The product changed and the check did not. Each needs
its pin or file list updated, not an app change.

| Suite | Why it fails |
|---|---|
| `update-morph` | Pins an older `RPPairingCore/build-rust.sh`. All 61 rendering checks pass |
| `pairing-interface` | Compares Installation view sections with commit `4d1b426a` |
| `self-update-recovery` | Counts `throw`s against completion clears: 2 guards before the completion is stored now (4 throws, 2 clears, all correct). The Rust check expects a bare `run_gate4_install(...).await`, which is now wrapped in a 30-minute `timeout` |
| `import-integrity`, `on-device-anisette` | Their compile lists lack newer files (`ZagIPAArchiveSafety`, `ZagSigningScope`) |
| `imported-identity` | Script defect: copies from `/scripts/...` (empty root variable) |
| `apple-bridge`, `free-account-release-binary` | Assume native free-account signing (`ZAG_ZSIGN_STRICT`, `ZagIsideloadAuthenticationService`) is not in production builds. It now ships. **Owner to confirm** that this is the intended product state |
| `free-account-signing` | Requires the signing handlers to equal the base branch |
| `g5-experiment-link` | G5 experiment configuration, outside the product build |

**Environment.**

| Suite | Missing |
|---|---|
| `existing-account`, `g5-experiment`, `zsign-branch` | The `zag-free-account-signing` ref |
| `g5-experiment-binary`, `package-guard`, `native-signing-readiness` | Required arguments (a built app or mode) |
| `zsign-real-certificate` | `ZAG_REAL_APP` (skipped) |
| `v2-vector-conformance` | Python `cryptography` package |
| `free-account-e2e` | Aggregate: its failing stages are the suites above |

**Resolved after classification (`apple-accounts-ui`, `apple-bridge`,
`free-account-release-binary`):**

- **`apple-accounts-ui`: not a defect.** Since `abe851c6` (25 Nov) the
  provisioner reports a lost certificate response as
  `certificateRequestUnresolved` immediately, never as a retryable network
  error. The request is journalled as unconfirmed before it is sent, and the
  next attempt only reads the team's certificate listing. The unit test
  (`ZagAppleAccountsTests`) was updated then, but the in-app simulator
  self-check still expected `.network` first. Its expectation now matches,
  and it still asserts exactly one submission across both attempts. The
  suite passes. A lost response cannot cause repeat issuance.
- **`apple-bridge` and `free-account-release-binary`: updated to the
  intended architecture.** Free Apple ID signing ships in production. The
  tests now require:
  - `ZAG_ZSIGN_STRICT`/`ZAG_APPLE_BRIDGE`/`ZAG_APPLE_AUTH_ADI` only in
    device (`[sdk=iphoneos*]`) conditions;
  - `ZAG_LIVE_EXPERIMENT` never committed;
  - the three live gates opening only under it;
  - the signing gate bound to strict signing and the native engine.

  They still reject simulation, test credentials, the debug lab and the G5
  experiment in the binary. Both pass, and both fail as expected on mutated
  copies.

### Reconciliation completed (2026-12-01)

**58 of 63 suites pass**: 57 in the full run, plus
`free-account-release-binary` on a fresh unsigned Release device build
(24.9 MB executable; free Apple ID signing present, no simulation UI,
test credentials or G5 experiment). The full set was run with
`ZAG_ZSIGN_BRANCH=origin/zag-free-account-signing`, which is exactly the
reviewed Zsign pin `f34e51a`. The remaining five need inputs, not code
changes (see the last table).

Each obsolete check was narrowed to what it protects. None of these
changes weakens a security check.

| Suite | Change |
|---|---|
| `update-morph` | Scope checks compare `ea191fff` with `d10a2164`, the last state the guard was reviewed against, instead of the moving tree. Behaviour checks still run on current source. |
| `pairing-interface` | Cleanup logic is still pinned to `4d1b426a`, unchanged. Diagnostics are pinned to `07b29e1c` (the reviewed port override). The LibraryView pin now covers only the removal sheet, whose site and content still equal `fe05fb61`. |
| `self-update-recovery` | The check now requires every `throw` after `gate4Completion` is stored to clear it (the guards before it throw nothing stored). The Rust check accepts the 30-minute `timeout` wrapper. |
| `import-integrity` | Adds a stand-in for the Minizip-based `ZagIPAArchiveSafety`, plus a source check that it runs before extraction. **Gap:** archive safety itself has no host test. |
| `on-device-anisette` | Compiles the real `ZagSigningScope` definition. |
| `imported-identity` | Root path no longer depends on zsh. |
| `free-account-signing` | The only accepted handler change is the one added archive-check line (`cc68e598`). |
| `g5-experiment-link` | Since `64ecab90` the product links the bridge library, so the "unlinked" build removes it from the project's own linker flags. It still fails to link on `zag_bridge_*` only. |
| `zsign-branch` (cancel) | Cancelling while a request is out now reports `certificateRequestUnresolved` (`abe851c6`). It is still journalled as unconfirmed. |
| `g5-experiment` (T6) | Check Again leaves a lost request unresolved and sends nothing. A listing without the certificate does not prove nothing was issued (`abe851c6`). |
| `existing-account`, `g5-experiment` | The host build downgrades only `DeprecatedDeclaration`. The app keeps the iOS 16 `onChange` API. `-warnings-as-errors` stays on for everything else. |

**Lost certificate response:** confirmed with exactly one submission.

- Unit suite: `apple-accounts`, 96/96, passes.
- In-app simulator self-check: `apple-accounts-ui` on an iPhone 17
  simulator passes. Both attempts stop as `certificateRequestUnresolved`,
  with one certificate submission in total.

**Still needs inputs:**

| Suite | Input |
|---|---|
| `g5-experiment-binary`, `native-signing-readiness`, `package-guard` | A built app or mode argument |
| `zsign-real-certificate` | `ZAG_REAL_APP` (skips) |
| `v2-vector-conformance` | Python `cryptography` (not installed) |

`free-account-release-binary` needs the Release app as its argument. Without
one it scans `_build`, a 72 KB stub, and Debug builds keep their code in
`Feather.debug.dylib`.

## Physical acceptance checklist

Record the device, OS build, Zag Store build and result for every line.
Nothing in this list has been run yet.

Devices:

| Device | OS | Role |
| --- | --- | --- |
| iPad6,4 | iPadOS 16.7.x | Legacy transport |
| iPhone | iOS 16.4–16.7 | Legacy transport; any model that runs it |
| iPhone 15 Pro Max or iPhone 12 Pro Max | Current iOS | RPPairing, regression |

### A. Fresh free Apple ID installation via Zag Loader (iOS 16 iPhone, iPad)

1. Trust the Mac, sign in to Zag Loader, install Zag Store, and open it.
   - Signing Setup appears.
   - The Apple ID transfers.
   - The identity is imported.
2. With Zag Loader started with `ZAG_PAIRING_HANDOFF_DEV=1`: "Use Pairing from
   This Mac". The device asks to trust the computer; tap Trust and enter the
   passcode. With LocalDevVPN off: `staged`, and Zag Loader says to turn on
   LocalDevVPN. Turn it on, tap Check Again: `activated`. The Mac still sees
   the device as trusted (Finder, Zag Loader device list).
3. Settings › Installation:
   - Pairing is Verified, with the device name and model.
   - Self-Renewal is Ready, or Not Verified until verification completes.
4. Quit Zag Loader and disconnect the cable. Install an app from a source, then
   refresh it.
5. Refresh All with two or more apps. Then renew Zag Store itself (profile
   only).

### B. Existing configurations

1. A device with an AppTesters or manually imported pairing, then Zag Loader
   setup:
   - Replace is offered, with a second confirmation.
   - Keep Current Pairing leaves everything unchanged (`kept`).
2. Run Zag Loader setup again on a device that already has a Zag Loader pairing:
   a new host is paired (Trust prompt) and Replace is asked; Keep leaves the
   working pairing in place. "Not Now" creates no host and no prompt.
3. Replace with LocalDevVPN off: the old pairing is kept (`rejected`,
   reason `busy`).
4. Force-quit during "Confirming pairing…" while replacing, then relaunch:
   the previous pairing is restored.
5. Certificate-signed Zag Store copy: no Signing Setup, and installation
   works as before.

### C. Apple IDs

1. Two Apple IDs signed in, then Zag Loader setup with a third. It is added,
   and the other two and their apps keep their owners.
2. Let the original Apple ID's session expire, then run Zag Loader setup again:
   the session is renewed in place, and its apps renew.
3. Sign out of an Apple ID, then run Zag Loader setup with it: it is not
   restored silently. Sign in manually instead.

### D. Interruptions

Unplug USB:

- during the Apple ID transfer
- while waiting for the pairing
- during the response

Each time, setup ends cleanly, the app stays usable, and setup can be
repeated from the Mac.

### E. Modern iOS

- Signing Setup shows no pairing step (Zag Loader does not offer it on
  iOS 17 and later).
- RPPairing pairing, install, Refresh All and self-update are unchanged.

## Physical test plan

Use a fresh Beta 6 build. Do not revoke certificates, delete device pairing
records or remove apps beyond what each step states.

### iPad6,4, iPadOS 16.7.x

1. Install Beta 6 with Zag Loader. Launch. Expect no freeze at splash or
   welcome. Settings → View Logs: note any `Main thread stalled` lines.
2. Settings → Installation. Tap every row in turn with no pairing file and
   LocalDevVPN off. Each must respond within one second.
3. Import Pairing File → cancel. Then import an RPPairing `.plist` or any
   other plist: expect a clear rejection and no change.
4. Import a valid lockdown pairing file. Expect Pairing: Saved → Verified,
   Device row (name, iPad6,4) once LocalDevVPN is connected.
5. LocalDevVPN off: Device Services → Unreachable, Heartbeat → Waiting for
   VPN, Reconnect stays responsive. Turn it on, tap Reconnect: Connected,
   Heartbeat Active, Developer Mode On/Off as set on the device.
6. Lockdown Diagnostics: run the health check, copy the report.
7. Install a repository app (Update All with one update if available).
   Expect upload and install progress, completion, app launches.
8. Sign and install with a free Apple ID. Then Refresh All / profile-only
   renewal: expect the same Apple ID and certificate, new profile expiry.
9. Signing Setup from Zag Loader on first launch (no pairing): completes key
   import; then with pairing: verifies the existing identity.
10. Self-update path (if a newer signed build exists): expect upgrade in
    place; a missing installed copy must be refused.
11. Replace Pairing File with the same file: identity kept. Remove Pairing
    File: status returns to Import Required; installed apps and Apple IDs
    unaffected.
12. Rotate portrait/landscape on every Installation screen.

### iPhone 15 Pro Max and iPhone 12 Pro Max (modern iOS)

1. Settings → Installation shows the unchanged RPPairing screen.
2. RPPairing health check, repository install, free-account install,
   Refresh All, self-update check: unchanged behaviour.
3. VPN indicator and Mobile Data Fix behave as in Beta 5.
