# Build 87: release-candidate notes

Baseline: Build 86, which the user tested on their iPhone. Specification: `docs/BUILD87-SPEC.md`.

## Changes

**Floating window controls**
- The app chip and the four controls each sit in one glass capsule, 4 pt from the window's edges.
- On iOS 26 and later that capsule is native Liquid Glass. Earlier versions use a thin material, and Reduce Transparency gives an opaque fill with a hairline.
- They used to be bar items. On iOS 26 that put a second glass layer around them and could fold Close into a "…" overflow menu in a narrow window.
- The separate title-menu chevron is gone; the app chip carries that menu.
- Options uses Zag Store's signature-Z sliders glyph (`zag.sliders`).

**Window dragging**
- Moving and resizing follow the finger on every update. The frame is the drag's start position plus the total translation, measured in the host, with animations and implicit layer actions off.
- *Edges:* movement used to be lost whenever the window was held at an edge.
- *Tilt:* tilting the phone, which raises an orientation notification without rotating the interface, used to put the window back at its saved position, even mid-drag. Now the window refits only when the host area actually changes.
- *Animations and keyboard:* a running snap or keyboard animation stops where it is shown, and the keyboard no longer moves a window while it is being dragged.
- *Saving:* geometry is saved once, at the end of the drag.

**Dock and collapsed edge tab**
- The hosting view itself follows the finger, measured in window coordinates.
- It used to draw a SwiftUI offset inside its hosting view and move the view only at the end, so the dock seemed to freeze or vanish and then reappear where the finger stopped.

**Settings**
- New Containers page, after Language and before Appearance.
- It holds the Containers switch, Full Screen Containers (formerly Open Containers Full Screen), Allow Multitasking and Memory Management.
- Allow Multitasking (formerly Experimental Multitasking) is still labelled Experimental and keeps the Trusted Apps Only warning and the two-app limit.
- The storage keys are unchanged, so upgrades keep each setting.
- While searching, Settings lists each matching Containers preference, and the row opens the page.

**Containers glyph**
- `zag.containers` is regenerated from measurements of the branded artwork: three isometric plates and the round-capped Z.
- It is used in Settings, the Install menu and the Containers empty states. The generic stack icons there are gone.
- The full-colour artwork stays on the Apps page row and in the About and Your Workspace headers.
- Both symbols come from `scripts/build87/make-zag-glyphs.swift`.

**Install menu**
- An unsigned app's context menu now has one native Install submenu: Standard, Container, Container with Apple ID.
- Each option calls the same path as before, with the same eligibility gate and consent.
- The Sign pill is unchanged. The Library's "Install in Container" dialog for imported apps offers container installs only, so it is unchanged.

**Strings**
- 10 new strings, added to every translation template as additions only.
- The official Bulgarian pack is unchanged (sha256 begins `fdf40489`).

## Section 6: Containers functionality

The Build 84 audit (`docs/BUILD84-FEATURE-PARITY.md`) still describes Zag Store against LiveContainer and Helix. The following already exist and are carried forward unchanged:
- **Sessions:** guest switching and session management.
- **Profiles:** create, duplicate, back up, restore, import and export.
- **Updates:** per-app and batch refresh and update.
- **Per-profile settings:** window geometry and window mode.
- **Storage:** cache and storage statistics and cleanup.
- **Compatibility:** orientation and keyboard handling.
- **Launch:** the Build 85 launch-preparation speed-ups.
- **Recovery:** the "Closed by iOS" recovery offer.

Build 87 adds no new speculative features.

**Not enabled: the same app in two profiles at once, or more than two sessions.**
- Running one app in two profiles at once would need per-process launch seals and separated data paths for the same bundle.
- Neither change has been shown safe for lifecycle, data separation, launch-copy integrity or memory.
- The limit stays at two different apps, as an experimental option.

## Outstanding regression failures (documented, not changed for this release)

**`test-zag-zsign-ocsp-status`: 1 of 42 checks**
- The failing check is "just past nextUpdate, within the 5-minute allowance".
- The production check (`Zsign/src/zag_ocsp.cpp`, 5-minute skew) is correct.
- The cause is timing in the test, not a signing defect:
  - The test signs its responses with the wall clock.
  - It then compiles the library, including a sanitizer build.
  - It then evaluates at `time(NULL) + 24 h + 4 min`.
- If that compile takes more than about 60 seconds, the evaluation falls outside the allowance. The fix is to evaluate relative to the response's `thisUpdate`.
- The pinned Zsign submodule is left unchanged for this release.

**`test-zag-pairing-zloader-interop`: 4 checks**
- The four failing checks are the ones that do a real pairing with this Mac, using zLoader's sender at a pinned zLoader revision.
- They depend on that external checkout and on host state, not on Store code that changed.
- The pairing code is identical to Build 85 and Build 86, and the Build 86 pairing ran on the user's device.

## Limitations
- None of the Build 87 changes has been tested on a device yet. Drag and chrome behaviour was checked in the iOS 26.5 simulator using the real window controller and a scripted pan recognizer.
- The dock drag change has no native test, because the dock is SwiftUI hosted by UIKit; source checks cover it.
- iOS can still end guests in the background or under memory pressure. Memory and background time are not guaranteed.
