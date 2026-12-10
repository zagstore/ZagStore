# Beta 10: Duo startup crash investigation and portrait-only splash (9 December 2026)

Local source changes only. Nothing has been published or installed. **The Duo crash is not confirmed fixed.**

## Duo crash: what is known

- Device: iPhone Duo (`iPhone19,4`, foldable, outer and inner displays), iOS 27.3. Reported on Beta 8 and Beta 9, during the splash.
- Zag Store is built with the iOS 26.5 SDK, so on the Duo it runs in compatibility mode (no native foldable layout, which starts at the iOS 27.1 SDK).
- No `.ips` crash report has ever been obtained. Every earlier analysis (`ZagStore-Beta9-LocalPairing-kdTCwI/research/FEATHER-DUO-RESEARCH.md`) stops at "a crash report is required".
- Earlier Duo work never shipped. `e731a244` (removal of the malformed `UILaunchScreen`, native document pickers, per-scene state, orientation policy) and `beta9/duo-native` (foldable SDK support) are not ancestors of the Beta 9 build `de4747d6` or of the Beta 10 baseline `745270e0`. The CI runs on Duo simulators used an iOS 27.2 SDK build of that branch, not the shipping binary, and none recorded a crash. They were hypotheses and preparation; none addressed a confirmed defect.

## Cold-start audit

Inspected: `FeatherApp` (scene, delegate, `ZagLaunchGate`, `ZagAnimatedLaunchOverlay`), `Storage` (synchronous Core Data load with a recovery UI, no reset), `ZagCinematicSplashView` (AVPlayer and Core Animation text, no Metal or shaders), `ZagSplashAnimationStage`, `ZagDeviceFamilyPolicy` and `ZagFirstLaunchReporter` (`hw.machine`; unknown models map to `.unknown` safely), `BackgroundTaskManager` (iOS 26 continued processing, registered only on download), `ZagBackgroundUpdateRefresh` (registration checks the permitted identifiers), `ZagMainThreadStallMonitor` (timer only), and pairing launch (`ZagPairingLaunchCoordinator`, 15 s timeout).

There are no `#available(iOS 27 …)` branches. The startup force unwraps found are `applicationSupportDirectory.first!` (always present on iOS). The signature token arrays are fixed at three by `ZagPostUpdateMessage.tokens`.

### Confirmed defects (by code inspection) and corrections

1. **The splash could hold the launch indefinitely.** The video's only watchdog (7 s) is armed in `start()`, which needs a window and a laid-out view larger than 20 pt. If the view never laid out or never reached a window, nothing ended the splash, and the launch gate, pairing hand-off and orientation release all waited. **Fix:** every splash path is now bounded at 12 s (`ZagSplashOrientationPolicy.maximumDuration`), logged as `splash.watchdog`.
2. **A scene disconnected mid-splash left the gate held.** The overlay's timers are cancelled with the view without completing the gate, so the iPad portrait request stayed until a new scene replayed the splash. **Fix:** `.onDisappear { complete() }`.
3. **Malformed `UILaunchScreen` (boolean `false`; Apple documents a dictionary)** beside `UILaunchStoryboardName`. **Fix:** key removed; the launch storyboard is unchanged. This is a configuration fix. It is **not** proven to be the Duo cause.

### Defensive changes

- **Launch history** (`ZagLaunchHistory`): the existing fixed startup markers are also kept on-device (at most 6 launches × 40 stage names, plus build and OS version). There are no identifiers, paths, accounts or keys, and nothing is transmitted. A launch that ends before `ui.interactive` while in the foreground is reported at the next launch in the existing logs: Settings → Logging → Copy/Export Logs and the Diagnostic Report.
- **Video fallback:** after two consecutive launches of the same build that ended while the cinematic video was the last splash stage, the next launches use the existing Core Animation splash (the Reduce Motion design). A successful launch or a new build returns to the video. This keeps the app usable and **is evidence**: if the Duo then launches, the video path is implicated; if it still crashes, the log names the stage.
- New markers: `splash.video`, `splash.video-playing`, `splash.core-animation`, `splash.fallback-video-failed`, `splash.portrait-unavailable`, `splash.left-portrait`, `orientation.portrait-declined`, `app.background`.

### Remaining hypotheses (need the device)

- A system or UIKit failure specific to the foldable display in compatibility mode, such as display or posture changes during launch or scene reconnection on fold/unfold.
- An AVFoundation or video-decode fault on that hardware (the fallback above isolates this).
- A main-thread watchdog termination (`0x8badf00d`) during synchronous launch work (Core Data load, temp-folder cleanup in `ResetView.clearWorkCache()`).
- Pairing or network start-up running while the splash is visible (`ZagPairingLaunchCoordinator`).

### What to ask the Duo user for

1. Reproduce once, then open **Settings → Privacy & Security → Analytics & Improvements → Analytics Data**.
2. Share every entry starting `Feather-` or `ZagStore` (`.ips`) from the time of the crash, plus any `JetsamEvent-…` from the same minute.
3. With the Beta 10 candidate: keep reopening after a crash. After two crashes during the video, the next launch uses the Core Animation splash. Whether that launch survives is itself the result. If the app opens, send Settings → Logging → **Export Logs**; the "Previous launch … Last stage" line is the launch history.
4. Fold state at launch (folded or unfolded). If the app ever opens, also whether it still crashes with the animated splash turned off in Settings.

Symbolication: Beta 9 build 90010 executable UUID `DBA81EB5-DB6D-34AF-A769-7EEE7D0A7686`. Its dSYM, previously only in a temporary build folder, is now kept in `~/Documents/ZagStore-Symbols/`, together with candidate 90015 (`BFAC778D-…`). No Beta 8 dSYM was found in this workspace.

## Portrait-only splash

Audit: Info.plist keeps iPhone portrait-only and declares all four iPad orientations, with no `UIRequiresFullScreen`, so iPad multitasking is kept. The baseline (`745270e0`) already returned portrait from `application(_:supportedInterfaceOrientationsFor:)` and called `requestGeometryUpdate` (iOS 16+) while the splash was active. On iPad with multitasking, Stage Manager or iPadOS windowing, the system may ignore or decline that request, so the splash could still play in landscape. `UIRequiresFullScreen` would lock orientation, but it removes multitasking and is deprecated in iPadOS 26, so it was not used.

Implementation (`FeatherApp.swift`, `ZagSplashOrientationPolicy.swift`):

- Portrait is still requested before the splash, once per scene session (deduplicated; no repeated requests and no oscillation). There is no KVC and no `UIDevice` orientation mutation.
- On iPad the overlay first shows the launch screen's own still frame. A probe reads the hosting scene's `effectiveGeometry.interfaceOrientation` and window shape. The animation starts only when the scene is upright and at least as tall as wide.
- If the scene is still landscape after 0.8 s (request declined), or turns landscape during the animation (lock not honoured), the splash is withdrawn immediately and the gate completes. The animation is never rotated.
- Every exit (normal end, tap-skip, splash disabled, Reduce Motion, video failure, watchdog, landscape skip, scene disconnect) goes through `ZagLaunchGate.finish()`, which releases the iPad mask and calls `setNeedsUpdateOfSupportedInterfaceOrientations`. A device already held in landscape then rotates by itself.
- iPhone behaviour is unchanged (the static frame is shown for at most one layout pass, and it is identical to the video's first frame).
- The system launch screen, shown before any app code runs, follows Info.plist and can appear in landscape on iPad. It is a still image, not the animated splash.

Automated: `scripts/test-zag-launch-resilience.sh` (37 unit checks of the policy and history, 16 static checks). Device validation is still required for the orientation matrix in the change report.
