# Section 8: physical feasibility probes

> **Update, Phase 3.** The modern-device experiments P1, P2 and P4 were already
> carried out on 4 November 2026 (iPhone 15 Pro Max, iOS 27.2; EVIDENCE.md
> §7a), and are **not repeated**. The remaining physical work is: P3 on the
> iPhone 8 with the Transport Probe app (LocalDevVPN off, then on, with the
> 32 MiB transfer test, which is approved), then the transfer benchmark and
> the WireGuard prototype tests (WIREGUARD-ENDPOINT.md §6).

Devices: **iPhone 8, iOS 16** (legacy lockdown) and **iPhone 15 Pro Max**
(RemotePairing). Use the installed Zag Store 1.0.1 Stable. **No new build is
needed:** every probe below already exists in the shipped app under
Settings → Installation → RPPairing Diagnostics.

Rules for every probe:

- Do not create pairing records, revoke certificates, register devices,
  install, update or uninstall any app.
- Copied reports are already redacted by the app. Before sharing one, check
  it contains no UDID, serial number, pairing key or Apple ID. Share only
  outcomes, step codes, timings and the network type.
- Disconnect both devices from the Mac before any Xcode build.

## Read-only probes (ready to run on your go-ahead)

| # | Device | Action | Writes to device? | Answers |
|---|---|---|---|---|
| P1 | both | Note the iOS version and build. Keep LocalDevVPN **on** (Wi-Fi). Run **Run Connection Trace**. Copy the report | none: TCP connects only, no data sent | baseline reachability; which interface/peer is in use; whether the iOS 26.4 subnet rule applies |
| P2 | 15 Pro Max | Turn LocalDevVPN **off**, Wi-Fi on. Run **Connection Trace**, then the loopback health check, **only in the variant below** | see P2 note | **the VPN-free question for RemotePairing**: does Pair-Verify → RSD → installation proxy lookup succeed on `127.0.0.1`? |
| P3 | iPhone 8 | **Not in the shipped app.** The trace probes only RemotePairing on `127.0.0.1`, and `ZagLockdownProbe` is wired to the tunnel peer. Needs a small research-branch diagnostic build (separate approval): TCP to `127.0.0.1:62078`, then a lockdown `QueryType` and `GetValue` with the existing pairing record, without IDeviceKitten's `IP_BOUND_IF` binding. Meanwhile, run P1 on the iPhone 8 with LocalDevVPN off as a partial signal | none | does lockdownd accept and keep a session on loopback (iOS 16)? |
| P4 | both | LocalDevVPN on. Run the normal **Run Full Health Check** three times, 1 minute apart, with the app backgrounded once in between | see note | stability and reconnection; identity and service availability through the existing pairing |
| P5 | both | **Later, separately approved:** install the official WireGuard app and import a test configuration pointing at a loopback endpoint | VPN configuration only | whether a WireGuard-provided reflector works on iOS 16 and current iOS |

**P2/P4 note:** the existing health checks (normal and loopback) end with an
AFC PublicStaging write/read-back/cleanup of a small diagnostic file
(`/PublicStaging/zag-gate3b-test.txt`, `rust-core/src/lib.rs:889-908`). That is
a temporary write to the device's staging area, not to any app or profile.
**Your approval is required to run them as shipped.** If you prefer zero
writes, a research-branch build can stop after the installation proxy lookup
(step 109); that needs a test build, which this phase does not do without
your approval.

Inventory and profile readback (Section 8 items) are covered without writes
by the Devices page refresh and by the profile list that profile-only renewal
reads (`zag_installed_profiles`). Viewing the Devices page with LocalDevVPN
on, and again off, is a valid read-only substitute for part of P2.

## Expected outcomes and what they decide

| Result | Meaning | Decision |
|---|---|---|
| P2 passes the lookup step on `127.0.0.1` | RemotePairing accepts authenticated loopback sessions on this iOS version | VPN-free becomes a real 1.1.0 candidate for iOS 17+; repeat on more OS versions |
| P2 fails at TCP or Pair-Verify, or with a reset | confirms the loopback restriction | VPN-free stays no-go; proceed with reflector providers |
| P3 accepts and keeps a session | lockdownd accepts loopback on iOS 16 | VPN-free possible for legacy, subject to an IDeviceKitten change |
| P1 shows an in-subnet peer is required | iOS 26.4 rule applies | configurable peer becomes immediate priority |

## Controlled install test (proposal only, not to run without approval)

Purpose: prove one full write path through a provider other than LocalDevVPN
once one exists (WireGuard provider or built-in tunnel).

1. Device: iPhone 15 Pro Max, Wi-Fi, LocalDevVPN off, candidate provider on.
2. Target: one small, already-installed test app owned by the same Apple ID.
   No Zag Store self-update, no new App ID and no new device registration.
3. Operation: profile-only renewal of that app. That exercises misagent
   install and readback. Then one upgrade install of the same version.
4. Pass: the app keeps its data container, the signing identity is unchanged,
   the new profile expiry is read back, and no iOS confirmation appears.
5. Roll-back: switch LocalDevVPN back on; nothing else changes.

Repeat on the iPhone 8 only after the IDeviceKitten legacy host change is
approved.
