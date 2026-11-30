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

## Physical test plan

Use a fresh Beta 6 build. Do not revoke certificates, delete device pairing
records or remove apps beyond what each step states.

### iPad6,4, iPadOS 16.7.x

1. Install Beta 6 with zLoader. Launch. Expect no freeze at splash or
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
9. Signing Setup from zLoader on first launch (no pairing): completes key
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
