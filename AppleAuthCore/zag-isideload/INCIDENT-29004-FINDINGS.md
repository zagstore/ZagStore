# Apple -29004 at SRP init: findings (23 December 2026, revised)

Base: Windows candidate 12d82baa (ZagStore-CI). Branch incident/auth-29004.

## Decisive evidence (Petar)
The same new Apple ID that gets -29004 on Windows signs in on macOS, including
with the older isideload 0.5.3 engine. Windows fails with 0.6.4 too. The failure
appears around the time the ADI dialog is shown.

So the cause is on the Windows side. The account, the SRP code, the GrandSlam
headers and the client identity string are all shared with the working macOS
path and are ruled out:
- The SRP init body and GrandSlam `base_headers` are the same code on both
  platforms and identical to upstream.
- The identity `<MacBookPro13,3> <Mac OS X;26.6;25F84>` /
  `akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0` is identical on both. The earlier
  "identity is the leading suspect" note is withdrawn.
- cpd flag types: public 1.2.2 (7) also failed, before 3a5c92e3.
- The isideload version: macOS works with 0.5.3, Windows fails with 0.6.4.

## What differs on Windows (the remaining search space)
The Windows-only part of the sign-in path is local ADI provisioning, which
produces the anisette headers SRP init carries:

| | macOS (works) | Windows (fails) |
|---|---|---|
| ADI library | apple-auth 98c862f7 + `0001-surface-grandslam-em.patch`, mbedtls 3.6.2 | apple-auth 98c862f7 unpatched, MSVC, vcpkg libplist backend |
| plist backend | CoreFoundation | libplist (77c913e signed-integer fix not included) |
| Provisioning transport | URLSession | Python `http.client` via ctypes callback |
| Request headers added | `Accept: */*`, `Accept-Language`, `Accept-Encoding: gzip, deflate`, keep-alive | `Accept-Encoding: identity` only (before 2a934703) |
| Driver | DesktopAnisette.swift | windows_anisette.py + desktop.py NativeAnisette |

Upstream apple-auth builds on Windows in CI but has no Windows tests. Zag's
Windows ADI test covers only failure paths, never a successful provisioning
or the shape of the resulting headers. Apple can accept provisioning and still
reject SRP init if the headers produced afterwards are inconsistent, for example
a machine ID, OTP or RINFO that doesn't match the provisioned state.

Not reproducible offline: whether the Windows-generated headers are what Apple
expects requires a live attempt.

## Changes on this branch
1. 2a934703: Windows provisioning requests carry the macOS URLSession default
   headers and decode gzip/deflate; per-request trace metadata. This is parity,
   not a demonstrated fix.
2. b8784370: a Windows-only sanitised, timestamped timeline in Copy Diagnostics.
   It covers ADI profile found/missing, dialog shown/accepted, provisioning
   started/succeeded/failed with the request trace, profile saved plus readback,
   anisette returned with a structural completeness check, password/SRP start,
   Apple code, 2FA, signed in, and session restore/validation. It contains no header
   values, tokens or ADI material.
3. f7a5a46f / 01f7e19c: account menu, Sign Out / Sign Out & Forget, and session reuse
   (see the commit messages).

## What the one live attempt will decide
Read the "Timeline:" section of Copy Diagnostics after a fresh Windows sign-in:
- `adi_state state=missing` → dialog → `adi_provision_succeeded` →
  `anisette_returned complete=false`: the Windows ADI output is malformed.
  Next: compare it against macOS output for the same structure (no values).
- `complete=true`, then `apple_rejected code=-29004`: the headers are structurally
  sound but Apple rejects them. Next: the Windows ADI library build (the
  unpatched libplist backend, 77c913e) and provisioning transport parity.
- `adi_state_saved saved=false`: profile persistence failure on Windows, which is a
  possible common cause with the session persistence defects.
- Sign-in succeeds: 2a934703 (transport parity) was sufficient.

## R2 live result (23 Dec): timeline analysis
Timeline: `adi_state state=found` → `anisette_returned complete=true` (no dialog,
no provisioning) → `session_restore_requested state=missing` →
`apple_password_requested` → `apple_rejected code=-29004` 470 ms later
(lookup 200, srp-init 200, clock skew −2 s).

- The Windows ADI profile for this Apple ID already existed (profiles are
  per Apple ID). It was provisioned by an earlier build through the old
  transport, so the 2a934703 provisioning-header change was never
  exercised. "Header changes proven insufficient" is not supported.
- ADI persistence works on Windows (profile found and restored). The session
  store is empty only because no sign-in has succeeded. No shared cause with
  the persistence defects is evident.
- Ruled out by source comparison: client configuration (identical
  mac_device=nil, serial "", overrides on both); identity regeneration
  (identity.json travels with the state); state handling (Python saves only
  after provisioning on both); the macOS patch (error text only, unused path);
  Mbed TLS (3.6.5 vs 3.6.2, same LTS line); identity or scope changes since 1.2.1.
- Remaining real difference: the plist backend (libplist 2.8.0 vs
  CoreFoundation). Integers are unsigned vs signed, plus dict and date
  handling. 77c913e fixes this only for negative values and keys, and no
  concrete provisioning field affected by it has been identified.
- iLoader uses a remote anisette server, so it isn't comparable to local ADI
  and isn't an option.

## Next discriminating step (no build)
One sign-in on Windows with an established Apple ID that has never been used
on Windows and works on macOS. It provisions a fresh per-account profile
through the current transport and leaves existing data untouched.
- Succeeds: Windows ADI output is accepted. The failing account is tied to its
  old Windows profile. Next: a fresh profile for it through a new scope
  version (old profile kept), with Petar's approval.
- -29004: Windows ADI output is rejected regardless of account and transport.
  Next: an offline byte-for-byte header comparison between the libplist and
  CoreFoundation builds from one throwaway state and a fixed clock.

## Fresh-profile test (23 Dec): -29004 became -20970
Same Apple ID and R2 build, with the account's old ADI profile set aside (backed
up). A completely new ADI device was created: new device_id, hardware binding
and local user hash (identity.json is created inside the new state when none
exists), provisioned through the 2a934703 transport (lookup, start and finish
provisioning all 200), saved and read back. SRP init was then rejected with
-20970.
- Neither code is in isideload, apple-auth or our engine. Public iLoader reports
  pair -20970 with Apple's text "Your account information was entered
  incorrectly", including users who say their credentials were correct. No
  public source for -29004; "sign-in environment" is our own UI wording.
- Both rejections happen at SRP init, which carries only the username `u`
  (sent exactly as typed), the SRP public value, `ps` and `cpd` (client data
  including anisette). The password is not used until SRP complete.
- The code changed when only the ADI device changed, so Apple's decision at SRP
  init depends on the ADI device. The old Windows device got -29004; a brand-new
  one gets -20970. Other Apple IDs succeed on Windows, so Windows ADI output is
  not rejected in general.
- The plist backend is unlikely to matter here: it only encodes and decodes the
  provisioning messages (all accepted). Header/OTP generation is ADI crypto
  (Mbed TLS), not plist.
- Missing evidence: Apple's own `em` text and the status fields beside `ec`. The
  engine reads `em` (AuthWithMessage), but the UI replaces it with generic
  guidance and Windows discards stderr.

## Live success (23 Dec)
Same Apple ID, same R2 build, same fresh Windows ADI profile: sign-in, 2FA and
completion succeeded. The Apple ID now works on Windows and macOS with native
anisette and no remote service.

| Attempt | ADI profile | Result |
|---|---|---|
| R2 #1 | original (old builds, old transport) | -29004 at SRP init |
| R2 #2 | fresh (R2 transport) | -20970 at SRP init (owner may have mistyped) |
| R2 #3 | same fresh profile | success, 2FA, signed in |

Not established: whether the old profile itself, the provisioning transport it
was created with, or something else caused -29004. -20970 is consistent with
its public meaning ("account information entered incorrectly"), but a mistyped
password can't be confirmed. Our wording no longer claims a reason for -29004
(9b2e8128).

State: the original profile is in %LOCALAPPDATA%\Zag Loader\ADI-backup-*. The
fresh profile and the new session are in use; keep both.
R3 (Apple's em and response shape on Windows) is committed locally as
9b2e8128, not built.

## R3: in-app recovery (aba5c2c2, includes 9b2e8128)
"Set Up New Authentication Device" replaces the PowerShell isolation for users.
It is offered once per Apple ID per session, only after -29004 with a saved
profile, and only after confirmation. The profile is archived, read back and
indexed before it is set aside. Interruption-safe, 1 per 24 h, at most 5
archives. Fresh provisioning goes through the normal consent dialog. This
does not establish the cause of -29004; it automates what worked once.

## R3 upgrade: Apple ID "missing" from the sidebar (confirmed on hardware)
No data loss. The records were identical to the preserved copies, and
desktop.json held all four Apple IDs. The sidebar was drawn from an empty
in-memory list and filled only by the last step of a serial startup chain:
update check → Apple TV list → device discovery → sessions. Accounts appeared
only after the first device refresh; an exception earlier in the chain would
have skipped them entirely. Fixed in R4 (6ee72d74): accounts render in the first
frame, and startup steps run independently.

## Status at R4 acceptance (23 Dec)
R4 passed physical Windows validation:
- all remembered Apple IDs show at launch, and survive upgrades and restarts;
- sessions are reused; Sign Out keeps the account;
- re-authentication works without a new 2FA challenge, and the new session
  survives a restart.

Physical validation of the integrated -29004 recovery is **pending, not
failed**. It wasn't executed; the automated coverage was accepted. The
procedure is in tools/zag-loader/windows/diagnostics/ADI-Recovery-Validation.md.
The cause of -29004 is still not established.
Sign Out & Forget: physical test **pending**. It won't be run on real Apple IDs
because it is destructive. Automated coverage (AccountMenu.Remembered tests, the
installed smoke test's forget path) is retained.

## External Windows report (23 Dec 2026) — investigation reopened

An external tester reports "1.2.3 (Build 8)", -29004 at srp-init (lookup 200 → srp-init 200) and no recovery offer. The neutral wording proves R3 or later. The exact candidate is not yet verified, because every 1.2.3 (8) candidate shows the same version label. Release preparation and the macOS engine migration are suspended.

**Confirmed from R4 source**
- Recovery is signalled only when all of these hold:
  - Windows;
  - code -29004;
  - stage "Apple sign-in or verification";
  - a saved ADI profile existed *before* this sign-in (`NativeAnisette.restored`).
- A first sign-in on a PC (or for an Apple ID) provisions and saves a new profile, then gets -29004 with `restored = False`: **no offer**. A new profile is exactly what recovery would create.
- The offer is made at most once per Apple ID per app session. It has no other entry point (there's no menu item).
- Its account comes from the sign-in dialog, so the offer does not need the Apple ID to be in the sidebar.
- Copy Diagnostics names only "Zag Loader 1.2.3 (8) Windows": no candidate revision and no recovery-eligibility decision.
- Windows and macOS send the same static client identity: MacBookPro13,3, "Mac OS X 26.6 (25F84)", User-Agent CFNetwork/811.5.4 Darwin/16.7.0.

**Localisation defects (to correct; no build yet)**
- The neutral -29004 message, "Operation failed" and "Include Zag Containers" are missing from all 40 bundled catalogues.
- 79 of the 115 literal Windows `T()` keys are missing from the bundled pt-BR catalogue. The cold-start translation snapshot may cover some of them (unverified).
