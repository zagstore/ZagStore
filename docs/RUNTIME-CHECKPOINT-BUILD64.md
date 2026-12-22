# Checkpoint: Build 64, first physically verified interactive conventional guest

Recorded 2026-12-19. Runtime Lab `com.cwd43.gu29` with LiveProcess `com.cwd43.gu29.LiveProcess`, team FTB8PRW638.

## Physically verified on the device (user report)
- PlainUIKit (`com.example.plainuikit.app`), a conventional UIKit IPA, renders visibly inside Zag Runtime Lab.
- Navigating to the detail screen and Back both work: the guest is interactive.
- Bundled resources are found.
- The guest reports its own bundle identifier and the profile home directory.
- The guest executes only in the LiveProcess extension (sealed App Group launch copy, private data bookmark).

## Known issue (diagnostic only, not functional)
- The `host-presentation-failed` alert is a **false negative**: the guest was visible and interactive.
- Leading hypothesis (source only, unconfirmed): on the hosting-controller path the checked view is
  `hostingController.sceneViewController.view` (`AppSceneViewController.m:250`). Touches on a hosted
  remote scene are routed to the guest process, so the Store-side `-[UIWindow hitTest:]` at its centre
  likely does not return a descendant of that view, and the check reports "covered by <class>".
- The recorded reason (alert text, or the report's `host-presentation-failed` line) decides the fix.
  No rebuild until that text is available.

## Package
- `~/ZagRuntimeArtifacts/Build64-lab/ZagRuntimeLab-Build64-bootstrap-request.ipa`
- SHA-256 `ea149232db22d69ac940d0bb21f4109b784df26b77002f10aefa5eb4acc60115`
- CFBundleVersion 64 (app and LiveProcess); entitlement digest prefix `fa8c1cb21730eb8d`, unchanged since Build 61.
- Mach-O UUIDs: LiveContainerShared `8A218717-6DEA-37F2-AA1E-D7F53905F50C`,
  LiveContainerSwiftUI `5FD3614B-FA96-3336-BFCB-461B87B8E5AA`, LiveProcess `A48D22B5-249D-37CA-9026-3862A166F149`.

## Source
- Superproject `fcb361ca` (branch `feature/runtime-build50`), LiveContainer `acb3d23`
  (branch `feature/runtime-security-boundary`). Local tag `runtime-lab-build64-verified` on both.

## Earlier checkpoints, preserved
- Build 61: hooks installed with 0 denied updates; stopped at the sandbox `mmap` denial.
- Build 62: sealed launch copy published; stopped at the presigned check.
- Build 63: guest executable loads and reaches its lifecycle; not presented (only the dock tile was visible).

## Not yet physically verified
- Persistence across relaunches and across Store restarts.
- Credential boundary seen from guest code (Guest Probe), and a SwiftUI guest.
- `guest-app-group-data` reporting "redirected" after the Build 64 identity fix.
- Minimise, dock restore, close and relaunch; rotation and resizing; Store usable with no guest shown.
- The one-guest-at-a-time refusal; removal keeping data; restore.
