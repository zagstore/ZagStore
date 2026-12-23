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
