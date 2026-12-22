# Build 84: Containers feature parity (LiveContainer, Helix, Get More RAM)

Sources inspected on 2026-12-21:
- **LiveContainer**: upstream `5c4900e` ("fix #1794") as vendored in `ZagContainers/LiveContainer`. I read the setting keys in `LiveContainerSwiftUI/Views` (`LCSettingsView`, `AppSettings/*`, `LCMultitaskSettingView`), `LCAppInfo.h` and `MultitaskSupport/*`.
- **Helix**: <https://github.com/E5N97/helix>, AGPL-3.0, version 3.0 beta. I read the README, `entitlements.xml` and these files under `Helix/App/`: `HelixMultitask.swift`, `HelixProfiles.swift`, `HelixBackup.swift`, `HelixUpdates.swift`, `HelixControllers.swift`, `HelixAppSettingsView.swift`, `HelixCertificateMatch.swift`. Items marked *(README)* appear only in the README; I could not confirm them in code.
- **Get More RAM**: <https://github.com/hugeBlack/GetMoreRam>. It states no licence, so I copied no code from it. I read `GetMoreRam/AppIDViewModel.swift`. Zag's own `zag-isideload` fork already contains the same request, in `src/dev/app_ids.rs`, `add_increased_memory_limit`.

Status key: ✅ Zag has it · ➕ added in Build 84 · 🔁 adapted for Zag's architecture · ⛔ incompatible with the credential boundary or security policy · — absent.

## Execution and multitasking

| Feature | LiveContainer | Helix | Zag | Notes |
|---|---|---|---|---|
| Guest runs in a separate extension process | ✅ (`LiveProcess`, optional) | ✅ (helper process, per `HelixMultitask.swift`) | ✅ always | Zag never runs a guest inside the credential-bearing Store process |
| Several guests at once | ✅ (no fixed cap; `LCMaxOneAppOnStage`) | ✅ (unbounded array) | ✅ 2 different guests (experimental) | The cap stays at 2 until there is device evidence (spec §5) |
| Same app, two profiles at once | — | — | — | Refused. It needs per-PID launch seals and data-path isolation. Documented as unsupported |
| Floating windows: drag, resize, minimise, maximise | ✅ | ✅ (minimum 220×180) | ✅ ➕ | Build 84 adds snapping, safe-area clamping and per-profile geometry |
| Edge snapping | — | — | ➕ | Top and bottom on phones; left and right halves on wide layouts |
| Picture in Picture of a guest window | ✅ (`PiPManager`, private video-call PiP) | *(README)* | — | Not exposed. It relies on private PiP behaviour and has no device evidence (Build 83 decision kept) |
| Restart a guest that iOS terminated | ✅ (`LCRestartTerminatedApp`) | — | 🔁 | Zag marks the session "Closed by iOS" and offers Open again. It never restarts automatically |
| Dock of running apps | ✅ | ✅ (vertical at edges) | ✅ ➕ | Redesigned as a Liquid Glass capsule |
| Memory-pressure handling | — | *(README "health")* | ➕ | Warnings, refusing new concurrent launches, attributing iOS terminations |

## Profiles, data and backups

| Feature | LiveContainer | Helix | Zag | Notes |
|---|---|---|---|---|
| Several data profiles per app | ✅ | ✅ | ✅ | |
| Rename, default, delete, erase | ✅ | partial | ✅ | |
| Duplicate a profile | — | — | ✅ | Files only; Keychain items are not copied |
| Back up one profile and restore it | — | ✅ (zip, safety copy) | ✅ | Zag's signed manifest archive (`ZagDataArchive`) |
| Automatic backup before an update | — | ✅ | ➕ | Opt-in per app. Keeps the newest 3 |
| Cache cleanup per profile | ✅ (storage management) | — | ➕ | Only `Library/Caches` and `tmp`, and never while the guest runs |
| Storage statistics | ✅ | — | ✅ ➕ | Calculated off the main thread, cached and shown per profile |
| Isolated App Group and spoofed identifierForVendor per container | ✅ | — | — | Not exposed. Guests share runtime storage, and Zag does not present profiles as sandboxes |
| External or non-local containers (bookmarks) | ✅ | ✅ | — | Not added. Outside the sealed storage model |

## Per-app settings

| Feature | LiveContainer | Helix | Zag | Notes |
|---|---|---|---|---|
| Custom display name (`remark`) | ✅ | — | ➕ | Stored in Store preferences, never in the sealed bundle |
| Orientation lock | ✅ (`orientationLock`) | ✅ (profiles) | 🔁 | Window orientation preference per profile |
| Language override | ✅ (`selectedLanguage`) | ✅ | — | Proposed for Build 85. Needs the runtime launch-payload validator extended |
| Spoof SDK version, file-picker, notification and background-task fixes | ✅ | ✅ | — | They change the guest's view of the runtime. Proposed only after a runtime security review |
| Lock or hide an app (Face ID) | ✅ | ✅ | ✅ (inherited runtime support) | |
| Home Screen shortcut and launch URL | ✅ | *(README)* | ✅ | `livecontainer-launch` shortcuts are kept for installed guests |
| Launch arguments and environment | — | *(README)* | — | Arbitrary environment can inject dylibs (`DYLD_*`). ⛔ unless limited to an allowlist |
| Tweak folders and TweakLoader injection | ✅ | ✅ | ⛔ | Arbitrary injection is excluded by the specification |
| JIT, JIT scripts, 32-bit emulator | ✅ | ✅ | ⛔ | Excluded by the specification |
| "Use LC bundle ID" or "hide LiveContainer" | ✅ | ✅ | ⛔ | Would let a guest assume the host's identity |
| Controller and keyboard tester or mapping | — | ✅ (`HelixControllers.swift`) | — | Out of scope for a general-purpose container |

## Installation, updates and signing

| Feature | LiveContainer | Helix | Zag | Notes |
|---|---|---|---|---|
| Install from Files | ✅ | *(README)* | ✅ | |
| Install an already-imported Store app | — | — | ✅ ➕ | The plus menu now does it directly |
| Install from sources, with update checks | ✅ (`LCAltStoreSourcesView`) | ✅ (6-hour refresh) | 🔁 ➕ | Uses Zag Store's own sources, with an "Updates" section when a known source has a newer version |
| Import a certificate from SideStore or AltStore and keep it in the App Group | ✅ | ✅ | ⛔ | Signing material never enters guest-reachable storage. Shared signer values are discarded |
| Re-sign guests with the host certificate | ✅ | ✅ | ✅ | Guest launch copies are sealed by the Store and checked before every launch |
| Per-guest signing status, Refresh All | — | — | ➕ | Derived from the guest's recorded seal. No invented expiry dates |

## Memory capabilities

| Feature | LiveContainer | Helix | Get More RAM | Zag |
|---|---|---|---|---|
| Declares `increased-memory-limit` | ✅ (`entitlements.xml`, `LiveProcess.entitlements`) | ✅ | n/a | ✅ declared; ➕ requested and verified in every signing path |
| Declares `extended-virtual-addressing` | catalyst only | ✅ | Extended fork *(not verified; the repository returned 404)* | ➕ |
| Enables the capability on the App ID through the developer portal | — (forum advice points to Get More RAM) | — | ✅ (`PATCH /services/v1/bundleIds/{id}`, `INCREASED_MEMORY_LIMIT`) | ➕ Native in Zag Store (Apple ID signing) and Zag Loader, with confirmation |
| Shows the actual signed entitlements | ✅ (JIT-less diagnose) | — | checks the profile | ➕ Memory Management reads the installed signatures of the Store and LiveProcess |
| Measures available memory | — | *(README)* | — | ➕ `os_proc_available_memory()` in the Store and in LiveProcess at guest start |

## Design decisions

- The presentation is Zag's own. No LiveContainer or Helix artwork, layout or wording is copied.
- AGPL-3.0 LiveContainer code reused in `ZagContainers/LiveContainer` keeps its notices. Corresponding-source obligations are in `docs/SOURCE-DISTRIBUTION-REQUIREMENTS.md`.
- No code comes from Get More RAM, which has no licence. The portal request follows the public behaviour that Zag's own `zag-isideload` fork (MIT and MPL-2.0) already implements.
