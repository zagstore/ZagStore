# Zag Containers (Phase 1: runtime foundation)

This is the development host for running compatible iOS apps ("guests") inside a single installed
host app. A guest does not take an app slot of its own.

## Layout

| Path | What |
| --- | --- |
| `LiveContainer/` | Upstream [LiveContainer](https://github.com/LiveContainer/LiveContainer), pinned submodule (5c4900e1, 2026-12-11). AGPL-3.0, unmodified in git. This is the execution engine. |
| `patches/` | Zag changes applied over the pinned upstream (`apply.sh`, idempotent). `0001` adds a pre-signed guest mode: JIT-less execution without the host holding a certificate. |
| `Tools/patcher/` | `zcpatch`: LiveContainer's own `LCMachOUtils.m`, built unmodified for the Mac (a shim header replaces the runtime-only parts). |
| `Tools/zag-containers.py` | `prepare` (safe import, validation, patch, metadata, signing), `push`, `launch`. |
| `TestGuest/` | Guest Probe: a real SwiftUI guest. It records launches in UserDefaults and in a Documents file, and reports any signing material it can see. |

## Security model (what is and is not claimed)

- **Shared sandbox:** guests run inside the host process and share the host's iOS sandbox,
  entitlements and keychain access group. Separation between guests is by data folder only. There is
  no iOS-level sandbox per guest.
- **No signing material in the host:** a guest is therefore treated as if it can read anything the
  host can. For that reason the host holds no certificate, private key, Apple ID session or pairing
  record. Guests are signed outside the host by the team that signed the host; dyld enforces the
  signature and the team.
- **Integration direction:** Zag Store keeps its identities in its own app and sandbox. It prepares
  and signs guests and hands them to the Containers host through a shared container. It never runs
  guest code itself.

## Licensing

- **Upstream licences:** LiveContainer and Helix are both AGPL-3.0, and Zag Store is GPL-3.0.
  Section 13 of each licence permits combining them.
- **The host:** it is a separate app, a LiveContainer derivative, distributed under AGPL-3.0 with
  full corresponding source, including `patches/`. Upstream copyright and attribution are kept, in
  the submodule's own `LICENSE`.
- **Zag Store:** it remains GPL-3.0.
- **Helix:** used as a design reference only. No Helix code is included.

## Phase 1 status

Verified on 2026-12-16 on an iPhone 15 Pro Max (iOS 27.3). The host was signed by a dedicated free test
team; no production Zag Store data was used.

| Check | Result |
| --- | --- |
| JIT-less guest execution (no certificate in the host) | Pass |
| Data persists across launches (UserDefaults and Documents, 5 launches) | Pass |
| Data persists after the host process is SIGKILLed | Pass |
| Return to the host interface after the guest quits | Pass |
| Guest removal (LiveContainer Uninstall: bundle and data folder) | Pass |
| No certificates, private keys, passwords, identities or pairing records visible to guest code (keychain, defaults, every file in the host container) | Pass |

Guests are signed per Mach-O under the host's bundle identifier, as LiveContainer's own signer does.
iOS validates loaded code against the host's provisioning profile and rejected a bundle-signed guest
with "code signature invalid".

Dev host recipe (free team, one app ID):
1. Build `LiveContainer` with `CODE_SIGNING_ALLOWED=NO`.
2. Obtain a profile for the host bundle ID from a one-target stub project (`-allowProvisioningUpdates`).
3. Remove `PlugIns`, embed the profile, sign the frameworks, then sign the app with the profile's
   entitlements.
4. `prepare --host <bundle id> [--data-uuid <existing>]`, then `push`, then `launch`.

Known gaps:
- A free-team profile expires after 7 days.
- The app extensions (LiveProcess multitasking, share, launch) are not installed on the dev host.
- Preparing again without `--data-uuid` creates a new data folder and leaves the old one orphaned.
- Duo integration still needs Xcode 27.2 (CI).
