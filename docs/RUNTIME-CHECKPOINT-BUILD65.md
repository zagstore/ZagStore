# Checkpoint: Build 65, verified UIKit, SwiftUI and persistence

Recorded 2026-12-19. Runtime Lab `com.cwd43.gu29`, LiveProcess `com.cwd43.gu29.LiveProcess`, team FTB8PRW638.
Build 64 remains the first interactive-execution checkpoint (`RUNTIME-CHECKPOINT-BUILD64.md`).

## Physically verified (user report, 2026-12-19)
| Item | Result |
|---|---|
| Guest Probe (SwiftUI, `app.zagstore.containers.guestprobe`) launches and renders | **Verified** |
| Persistence: both counters (UserDefaults and Documents file) reached 3 after restarting Zag Runtime Lab | **Verified** |
| Store Keychain group `FTB8PRW638.com.cwd43.gu29.FTB8PRW638` queried by the guest through the real `SecItemCopyMatching` | **DENIED** (verified) |
| PlainUIKit (UIKit) still launches, renders and navigates | Verified in Build 64; still installed and working |
| Icon cache repair: the Probe's unrecorded `LCAppIconDark.png` no longer blocks launch | Verified (the Probe launches) |

## Explicitly unverified
- **Complete credential enumeration.** The probe checks the files reachable under its home, identity and private-key
  metadata through the real Keychain call, and one protected Keychain group. It does not enumerate every Keychain
  class or access group, every App Group, or other containers, and password queries are profile-scoped. "None
  detected in checked items" is not proof that no credential is reachable.
- **Malformed IPC rejection.** Reported "NOT TESTED": the host-side fixture exists only in `ZAG_RUNTIME_SECURITY_LAB`
  builds, and Build 65 is not one.
- Not reported yet: window minimise, dock restore, close, rotation and resizing; the one-guest-at-a-time refusal;
  `guest-app-group-data` reading "redirected"; launching both guests after switching appearance.

## Evidence
- The user's physical test report (above). No device launch reports or screenshots were provided.
- The installed package is the archived one: iCloud Drive `Newest/65/ZagRuntimeLab-Build65-bootstrap-request.ipa` and
  the archive have the same SHA-256 (likewise for Build 64).

## Package
- `~/ZagRuntimeArtifacts/Build65-lab/ZagRuntimeLab-Build65-bootstrap-request.ipa`
- SHA-256 `f516d921c4f2d25e406b8d8f24d65a88b376283b6622b50e6808b5eb9d9e8c36`
- CFBundleVersion 65 (app and LiveProcess); entitlement digest prefix `fa8c1cb21730eb8d`, unchanged since Build 61.
- Mach-O UUIDs: LiveContainerShared `8D2288EA-E56E-3754-B26B-981CBAEB33B3`,
  LiveContainerSwiftUI `51CDF21B-6096-35B4-8BF7-F0C191F4DE02`,
  LiveProcess `A48D22B5-249D-37CA-9026-3862A166F149` (identical to Build 64).

## Source
- Superproject `fe3227ea` (branch `feature/runtime-build50`), LiveContainer `9b6b947`
  (branch `feature/runtime-security-boundary`). Local tag `runtime-lab-build65-verified` on both.
