# Runtime architecture review: Build 61 vs upstream LiveContainer

Scope: the complete guest lifecycle in one installed Zag Store app (Store process plus the
LiveProcess extension). Reference: LiveContainer `nightly` (5c4900e) and litehook `a7e9f59`.
Evidence comes from source, the Build 60/61 binaries, the exported PlainUIKit package and the
Build 59/60 device timelines. "Device-unverified" means the conclusion rests on source only.

## Summary

| # | Finding | Confidence | Effect |
|---|---------|------------|--------|
| B1 | **The guest executable is mapped from the Store's private container without the upstream `mmap` workaround. Upstream never runs that combination.** | High (source) | Next expected failure: `guest-executable-load-failed` with a sandbox `mmap` denial. |
| B2 | Symbol pointer updates on TPRO-protected pages are now refused, not bypassed. | Unknown until Build 61 runs | If any occur, Build 61 stops cleanly with `required-hook-denied`. |
| B3 | Store-side lifecycle code (install, inventory, update, remove, backup, orphans) assumes private bundle storage only. | High | Has to change together with B1's fix. |
| B4 | `LCSharePrivateDataWithLiveProcess` would bookmark the Store's whole `Documents`, including `Documents/Certificates`, to guest code. | High (source) | There's no UI for it in Zag Store, but nothing blocks it in code. Credential-isolation hazard. |
| B5 | Guest library validation needs the guest signed by the same team with a certificate the device trusts. | Medium-high | Expected to pass, because the Store signs guests with the account certificate. It's only proven when the guest executable loads. |

Already resolved or verified, so not blockers:
- Request envelope (B60).
- LiteHook restore (B61).
- Stale container lock after a crash: `getContainerUsingLCSchemeWithFolderName` checks that the owning process is still alive (`csops_audittoken` → `ESRCH`), so the Build 60 crash leaves no lock.
- `@executable_path` resolution: upstream's dyld path override is kept and restored afterwards.
- TweakLoader: the guest has no TweakLoader load command, and LiveProcess doesn't load it.

## Stage-by-stage

### 1. Host and extension initialization
- **Upstream:** the separate LiveContainer app runs `LiveContainerMain`. The LiveProcess extension reaches `LiveProcessMain` through `NSExtensionMain`.
- **Zag:**
  - The Store calls `LCPrepareIntegratedHostRuntime` to set the host globals.
  - Classic in-process launch is refused in the Store (`isIntegratedZagStore`).
  - LiveProcess has one terminal failure path; Build 58 fixed the libxpc return trap.
- **Not implemented:** the upstream `requestSceneSessionActivation` swizzle, which only matters for guests that open extra scenes.
- **Validated:** device checkpoints from `extension-main` through `guest-preparing` (Builds 59/60).

### 2. Entitled storage architecture (B1, B3, B4)
- **Upstream:** two layouts.
  - **Private:** bundles in `Documents/Applications`, data in `Documents/Data/Application/<uuid>`. LiveProcess gets security-scoped bookmarks for the bundle, data and Tweaks folders, and has to use `jitless_hook_dlopen`/`jitless_hook_mmap` to map the executable.
  - **Shared:** bundles and data in the App Group's `LiveContainer/`. LiveProcess maps the executable directly. Upstream turns the workaround off for this layout (`hookDlopen = … && !isSharedBundle && …`).
- **Zag:** private layout only (`LCPath.bundlePath`), and the workaround is off because `certificatePassword` is nil.
  - In LiveProcess, upstream only reaches the private layout with the workaround active. JIT isn't available to the extension, so `certificatePassword` has to be set there.
  - **So Zag runs a configuration upstream never runs.**
  - The workaround comment says the mapping is refused because of the sandbox: `file system sandbox blocked mmap()`.
- **Conflict:** the workaround temporarily renames the guest executable into LiveProcess's own `Documents` so the sandbox path check passes, then renames it back. That circumvents a sandbox path rule, so it **stays rejected**.
- **Compliant route:** upstream's shared-bundle layout, which needs no workaround. Guest bundles go in `group.app.zagstore.runtime.<TEAM>/LiveContainer/Applications`.
- **Cost of that route:** any code running in LiveProcess can write to the App Group. A guest could therefore change files in another guest's bundle.
  - Executables and frameworks stay protected: a modified Mach-O fails its signature check when loaded.
  - Resources and `Info.plist` would not be protected. The proposed fix is to verify them against the install manifest before each launch.
- **Data stays private:** guest data stays in the Store's private container, reached through the scoped data bookmark that already works on the device (`bookmarks-opened(3)`).
  - This keeps per-guest data isolation, and existing data doesn't move.
  - Upstream's fully shared layout would put all guests' data where every guest can read it; that's rejected.
- **Credential isolation:**
  - The App Group must never hold signing material. The code-5 gate and the purge already enforce this.
  - B4: `AppSceneViewController.m:103` honours `LCSharePrivateDataWithLiveProcess`, which would bookmark the whole Store `Documents` (where Feather keeps `Certificates`). It has to be refused unconditionally in integrated mode.

### 3. Signed executable loading (B1, B2, B5)
- **Upstream:** the guest's executable is patched to `MH_DYLIB` and re-signed with the host's certificate, and dyld loads it with `dlopen`. Library validation is bypassed when JIT is available.
- **Zag:**
  - The Store patches guests (`ZagLCPatch`) and signs them (`Zsign`) inside the credential-holding Store process, then hands over a sealed package. LiveProcess never sees credentials.
  - The library-validation bypass is removed, and the iOS 27 linkedit bypass is refused.
  - PlainUIKit: `MH_DYLIB`, with `LC_ID_DYLIB` and a one-page `__PAGEZERO`; team `FTB8PRW638`; system libraries only. `verify-zagguest.py` passes.
- **Hooks:** LiteHook global rebinds (`dlsym`, the hide-LiveContainer hooks, `NSSetUncaughtExceptionHandler`, SecItem, NSUserDefaults). Build 61 restores the original protection and refuses the launch if any update is denied.
- **Conflict (B2):** upstream turns TPRO off to write protected pages; Zag never does. If the device reports denied updates, then rebinding those images is impossible under the current constraints, and that is an architectural limit, not a bug. The choices would be to narrow which images count as required, using the evidence, or to drop the hook. Either is your decision.

### 4. Bundle identity and resource discovery
- **Upstream and Zag are the same:** `overwriteMainNSBundle` and `overwriteMainCFBundle`, process name and argv, `doUseLCBundleId` as an option, and guest App Group requests redirected inside the guest's data (`NSFileManager+GuestHooks.m`).
- **Validation:** device-unverified, because the guest hasn't started yet. Guest Probe covers `Bundle.main`, resources and the App Group redirection.

### 5. UIKit / SwiftUI lifecycle, and 6. Scene presentation
- **Upstream and Zag are the same:** `_UISceneHostingController`, `FBScene` and `RBSProcessHandle`, through `DecoratedAppSceneViewController`.
- **Zag adds:**
  - lifecycle observers (`app-did-finish-launching` … `window-visible`);
  - a check that the presenting process is still alive;
  - a launch monitor;
  - a status panel, so a stalled launch never shows a blank white window.
- **Validated:** scene attachment on the device (Build 58).
- **Not yet reached:** the guest's own lifecycle. Covered by PlainUIKit (UIKit), then a SwiftUI probe.
- **Not implemented:** guest app extensions (`helperProcessesSupport` off), and guest-requested extra scenes (the swizzle in section 1).

### 7. Guest persistence and profiles
- **Upstream and Zag are the same:** data under `Data/Application/<uuid>`, `LCContainerInfo.plist`, NSUserDefaults redirection, and `tmp` symlinked to the process `TMPDIR` (so `tmp` doesn't persist, as upstream).
- **Zag:**
  - `ZagHostLibrary` manages profiles: add, rename, set default, erase, delete, backup, restore.
  - The Keychain uses the default group, scoped per container (`ZagPasswordScope`). LiveProcess requests no `keychain-access-groups`; this works under free provisioning.
- **Validation:** device-unverified (persistence test pending).

### 8. Credential isolation
- **Zag only:**
  - `certificatePassword` is nil in LiveProcess and in the Store's runtime;
  - the shared-defaults gate (code 5);
  - the App Group purge;
  - private bookmarks scoped per guest;
  - signing done only in the Store.
- **Gap:** B4.
- **Validated:** statically, plus the synthetic credential lab test.

### 9. Guest updates, removal and recovery (B3)
- **Zag:** `install` (atomic, approved, replaces in place), `remove(keepData:)`, `recover`, `orphans`, `backup`/`restore`, and certificate-change refresh (`ZagContainerRefresh`).
- **What has to change:** every one of these paths uses `LCPath.bundlePath`, so all of them must move to the App Group bundle location at the same time. The one guest already installed (PlainUIKit) has to be migrated by copy, verification, and keeping the original as a rollback. Its data doesn't move.

### 10. Free Apple ID provisioning
- **Status:**
  - No new App IDs or installation slots are needed: the Runtime Lab and LiveProcess IDs exist.
  - The App Group is mapped to the team and confirmed working on the device, because LiveProcess writes its diagnostics there.
- **Limits:**
  - The 7-day profile has to be renewed by dev Zag Store.
  - A certificate change requires re-signing guests in the Store, which `ZagContainerRefresh` does.
  - Guests get none of their own entitlements: push, iCloud, associated domains, or real App Groups (these are redirected). This is a known LiveContainer limit.

## Plan

**Step 0: no build.** Install Build 61, which is already built and archived, and launch PlainUIKit once. It answers B2 (the `dyld-hooks-installed` stage reports the count of denied updates) and should confirm B1 (`guest-executable-load-failed` with a sandbox `mmap` error). If B2 shows denied updates, the TPRO decision comes before anything else.

**Build 62: one consolidated candidate, built only after approval.**
1. **Bundle storage:** guest bundles in `<runtime group>/LiveContainer/Applications`, used by install, inventory, update, remove, backup and restore, orphans and refresh.
2. **Data storage:** data stays at `Documents/Data/Application/<uuid>` in the Store, reached through the scoped bookmark. Bootstrap rule: for an integrated launch, the data path never falls back to the App Group.
3. **Integrity:** before each launch, the Store checks every bundle file against the SHA-256 manifest it saved privately at install, and refuses the launch on a mismatch.
4. **B4:** `LCSharePrivateDataWithLiveProcess` is refused in integrated mode, with a static test.
5. **Migration:** PlainUIKit is copied to the App Group and verified against its manifest; the private copy is kept as a rollback.
6. **Diagnostics:** record the bundle location, the storage mode, and the result of the integrity check. All Build 59–61 diagnostics are kept.
7. **Unchanged:** the `mmap` workaround stays off. TPRO, library validation, the sandbox, launch validation and the credential gates are all untouched.

**Offline validation before compiling Build 62** (Mac harnesses, temporary directories):
- path resolution in the bootstrap for private, shared and integrated cases, including that data never ends up in the App Group;
- which bookmarks are sent;
- that `LCSharePrivateDataWithLiveProcess` is refused;
- manifest verification, including a tampered `Info.plist` or resource;
- migration: copy, verify, roll back, and run twice safely;
- that install, remove and backup handle the App Group location;
- that the existing security suite and the LiveContainer harness still pass.

**Device validation after Build 62:**
1. PlainUIKit reaches `window-visible`.
2. Relaunch persistence (Documents, Preferences).
3. Guest Probe: bundle identity, Keychain isolation, App Group redirection, and that no credential is reachable.
4. A SwiftUI guest.
5. Update, remove (keeping data), and restore.

## Decisions needed
1. Approve guest bundle storage in the runtime App Group. This is a storage-architecture change, and it is the upstream layout that runs without a sandbox workaround. Guest data stays private.
2. Run Step 0 (Build 61) first. It needs no new build.
3. If Build 61 reports TPRO-denied updates: whether any hook can be treated as not required.
