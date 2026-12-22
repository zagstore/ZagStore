# Runtime integration review: Build 59 vs pinned upstream

Pinned upstream: LiveContainer `nightly` (5c4900e). Zag history on top: `ba8f0ec`,
`f07c96c`, `479c06a`, `1200efa` (Build 58), plus the Build 59 diagnostics.

Evidence available for the Build 58 white window: floating controls appear; no
alert; no LiveProcess Console messages; no new crash reports; guest `Documents`
and `Library/Preferences` empty. The guest never reached its first screen, and
almost certainly not `didFinishLaunching`. Which stage stops is **not established**.
Build 59 records it.

## Differences that can affect launching a conventional guest

| # | Area | Upstream | Zag | Effect | Status |
|---|------|----------|-----|--------|--------|
| 1 | dlopen / sandbox `mmap` workaround | `jitless_hook_dlopen` installed in LiveProcess whenever `certificatePassword` is set (JIT-less mode) | `certificatePassword` is always nil in LiveProcess (credential isolation), so `hookDlopen` is false and the workaround is never installed | Mapping a private-container guest executable as executable may be refused by the sandbox. dyld then fails, which should be reported as `guest-executable-load-failed` | **Confirmed difference; outcome on device unverified.** The workaround renames the guest file into LiveProcess's own Documents so the sandbox allows the mapping. Code signatures are still enforced, but it circumvents a sandbox path rule. **Not re-enabled; needs your decision.** Upstream skips it for App Group ("shared") bundles, which indicates the App Group is a permitted path. |
| 2 | Host start-up | `LiveContainerMain` sets host globals, then the SwiftUI app delegate swizzles `requestSceneSessionActivation` and clears `symbolOffsetCache` on iOS updates | `LCPrepareIntegratedHostRuntime` sets the globals only | The swizzle only affects guests opening extra scenes. The cache is UUID-checked, so stale entries are ignored | No effect on first launch |
| 3 | Launch request validation | None | Strict allow-list and field rules (`RuntimeLaunchValidator`) | The reconstructed payload passes (23 offline cases, equivalent to the pinned rules) | Verified offline |
| 4 | Signing-material gate | None | LiveProcess refuses if shared defaults hold `LCCertificate*`. Store purges the mapped group | Would be reported as code 5 | Instrumented |
| 5 | Bookmarks | Failures ignored | Fail closed (code 4) | Would be reported | Instrumented |
| 6 | Library validation bypass | `init_bypassDyldLibValidation` with JIT | Removed: guests must be signed by the team | Unsigned or foreign guests fail to load (reported) | Intended |
| 7 | iOS 27 linkedit bypass | `bypass_linkedit_checks` for `segCountMismatch` | Refused with an error | Reported | Intended |
| 8 | Memory-protection restore | Assert or ignore | `abort()` after a unique log line | Crash report plus last checkpoint | Instrumented |
| 9 | LiveProcess early exits | Assert / continue | One terminal path (cancel with reason, App Group record, `exit`) | Build 57 libxpc trap fixed in Build 58 | Fixed |
| 10 | App Groups | SideStore/AltStore groups | Single mapped `group.app.zagstore.runtime.<TEAM>` | Probe noise `client is not entitled` (4×) is harmless | Verified statically |
| 11 | Keychain | `<team>.com.kdt.livecontainer.shared` group | Presigned guests scoped within the default group (`ZagPasswordScope`) | Guest Keychain works without extra groups | Unverified on device |
| 12 | Presentation | Upstream LiveContainer window | Same `DecoratedAppSceneViewController` over the Store's SwiftUI root | Alerts could fail to present silently; replaced by an in-window status panel | Fixed in Build 59 |

## Build 59 instrumentation (no security change)

LiveProcess appends `lp-<pid>.log` in `<App Group>/LiveContainer/Diagnostics`. Stages, in order:

`extension-main` → `extension-runtime-starting` → `extension-uimain-entered` →
`request-received` → `launch-validated` → `signing-gate-passed` → `bookmarks-opened` →
`runtime-selection` → `guest-preparing` → `dyld-hooks-installed` (records whether the
`mmap` workaround is active) → `guest-executable-loading` → `guest-executable-loaded` /
`guest-executable-load-failed` → `guest-bundle-loaded` → `guest-main-called` →
`app-did-finish-launching` → `scene-will-connect` → `scene-did-activate` →
`window-visible`. Failures add `launch-failed` / `uncaught-exception`, and every exit adds `process-exit`.

If no stage completes for 5 s, the watchdog records `watchdog-stall` with the main thread's return addresses (up to four samples), then `main-thread-symbols`.

The Store records its own events: `launch-requested`, `liveprocess-mode`, `launch-dispatched`,
`launcher-window`, `extension-request-sent/began/failed`, `presenter-process-alive/gone`, `scene-attached`,
`liveprocess-cancelled/interrupted`, `guest-window-shown`, `launch-timeout`, `launch-ended`.

It merges both timelines into a report with outcome, last stages and whether LiveProcess is running. The report is saved to `Documents/ZagRuntimeDiagnostics/latest.txt` (Files app) and the **Launch Reports** sheet. While the launch is incomplete, a status panel replaces the white window.

Security notes: LiveProcess records contain stage names and reasons only. The Store reads them bounded (64 KiB, 400 lines, this pid only) as display text. Because guest code shares the App Group, records written after `guest-main-called` are treated as untrusted. No validation, signature, entitlement or memory-protection behaviour changes.
