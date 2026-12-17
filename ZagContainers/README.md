# Zag Containers

For the Phase 4 Apple ID workflow, see [host setup, signing and automatic
renewal](APPLE-ID-DEV.md). The isolated Store adopts the existing development
host, signs guests with the account key and renews the host through the native
Apple ID scheduler. The phase reports below describe earlier milestones.

This is the development host for running compatible iOS apps ("guests") inside a single installed
host app. A guest does not take an app slot of its own.

## Using the host

Open an app to manage its profiles, backups and default launch. The plus button
explains installation and opens Apps in the matching development Store. The info
button shows the host version, embedded profile date, cleanup and open-source
notices. Check the Store for the current renewal date.

## Layout

| Path | What |
| --- | --- |
| `LiveContainer/` | Upstream [LiveContainer](https://github.com/LiveContainer/LiveContainer), pinned submodule (5c4900e1, 2026-12-11). AGPL-3.0, unmodified in git. This is the execution engine. |
| `patches/` | Run `bash ZagContainers/patches/apply.sh` to prepare guest execution, Store handoff, password scoping and the dedicated interface. It also copies shared Swift code, artwork and notices. |
| `Host/Artwork/` | Light, dark and tinted icons. Regenerate here with `swift ../../Tools/render-icon.swift` on macOS. |
| `Host/Zag/` | Zag-owned host sources: installer, management screen, profiles, backup/restore, recovery, direct handoff. |
| `Tools/patcher/` | `zcpatch`: LiveContainer's own `LCMachOUtils.m`, built unmodified for the Mac (a shim header replaces the runtime-only parts). |
| `Tools/zag-containers.py` | `prepare` (safe import, validation, patch, metadata, signing), `push`, `launch`. |
| `TestGuest/` | Guest Probe: a real SwiftUI guest. It records launches in UserDefaults and in a Documents file, and reports any signing material it can see. |

## Security model (what is and is not claimed)

- **Shared sandbox:** guests run inside the host process and share the host's iOS sandbox,
  entitlements and keychain access group. Profiles separate data folders and namespace common
  password queries. Guests can bypass this. There is no iOS-level sandbox per guest.
- **No signing material in the host:** a guest is therefore treated as if it can read anything the
  host can. The host uses public certificates from its embedded profile and holds no
  private signing key, Apple ID session or pairing record. Guests are signed outside the host by the team that signed the host; dyld enforces the
  signature and the team.
- **Integration direction:** Zag Store keeps its identities in its own app and sandbox. It prepares
  and signs guests and hands the Containers host a `.zagguest` package over a one-time loopback
  transfer (share sheet as fallback). It never runs guest code itself. Full review: `SECURITY.md`.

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

## Phase 2 status

Verified on 2026-12-16 on the same iPhone and test team. No Mac was used to prepare or sign guests.

Flow: in Zag Store, long-press an imported app → **Install in Container**. Zag Store validates the
app, patches it with LiveContainer's own patcher (vendored as `Feather/Utilities/ZagContainers/ZagLCPatch.m`,
regenerated by `Tools/vendor-lc-patcher.py`), signs each Mach-O with the selected certificate under
the host's bundle identifier (the app ID of that certificate's profile), and packages it. The share
sheet copies the package to the host, which checks every byte against the manifest in a staging
folder and installs it with one atomic swap.

| Check | Result |
| --- | --- |
| Guest Probe prepared and signed in Zag Store, transferred, launched without JIT | Pass |
| Second guest (Guest Probe 2) installed and launched | Pass |
| Separate data folders across launches (Probe 1: 3 launches, Probe 2: 1) | Pass |
| Replacement 1.0 → 1.1 keeps data folder, files and settings | Pass |
| Failed install leaves the installed guest untouched (on device, before the `tmp` fix) | Pass |
| No certificate, key, profile, password or pairing record in the package or the host's files | Pass |
| Mac tests (`Tools/test-zag-containers-native.sh`): truncated, altered, trailing, traversal, duplicate, other host, metadata overwrite all refused | Pass |

Zsign needed one change (Zsign-Zag `feature/zag-containers`): guest libraries are signed without an
entitlements blob, as `codesign` does. iOS refused to load a guest carrying an empty XML entitlements
blob ("code signature invalid"). Standard IPA signing is unchanged.

Known gaps:
- The certificate selected in Zag Store must use the host's profile.
- The transfer needs one tap on the host in the share sheet.
- Guest Probe 1.1 matched embedded search strings in another probe and flagged public CA
  bundles. The updated probe checks credential structures. See [Security](SECURITY.md).
- App extensions, watch apps and App Clips are removed from guests.

## Phase 3 status

Verified on 2026-12-16 on the same iPhone and test team.

| Check | Result |
| --- | --- |
| Host named Zag Containers, own management screen first; stock LiveContainer not needed | Pass |
| Inventory: icon, name, version, storage; launch | Pass |
| Profiles: new, open, default, rename; separate data per profile | Pass |
| Backup to Files and restore as a new profile with the backed-up data | Pass |
| Remove app keeping data, reinstall reattaches it | Pass |
| Unused data folders listed and deleted | Pass |
| Direct handoff (no share sheet), identity check before preparing | Pass |
| Install confirmation shows the package's real name, version and bundle ID | Pass |
| Certificate import removed from the host; signing keys purged on launch | Pass |
| iTorrent 2.2 → 2.3, Aidoku 0.9 → 0.9.1, Delta 1.6: install, JIT-less launch, data kept, updates keep data | Pass |

Compatibility (official unsigned release IPAs, prepared and signed on the device):

| App | Licence | Frameworks / features | Result |
| --- | --- | --- | --- |
| iTorrent 2.2.0 → 2.3.0 | MIT | Swift, C++ LibTorrent, OpenSSL, Firebase (4 frameworks); widget extension removed | Launch, data, update OK |
| Aidoku 0.9 → 0.9.1 | GPL-3.0 | SwiftUI, AsyncDisplayKit, WebAssembly sources | Launch, data, update OK |
| Delta 1.6 | AGPL-3.0 | Emulator systems framework, Swift concurrency dylib, Metal | Launch, data OK (no ROM tested) |

Not claimed: universal compatibility. Known unsupported: app extensions (widgets, share, keyboards),
watch apps, App Clips, encrypted App Store binaries, apps needing JIT or entitlements the host lacks
(App Groups, iCloud, push).

Re-signing and renewal: re-sign the host with the same bundle identifier and a certificate of the same
team; iOS keeps its data. A host signed by a new certificate answers the next hello with new
fingerprints, and Zag Store's check follows it. Phase 4 added Apple ID signing and automatic refresh in the isolated dev Store.
