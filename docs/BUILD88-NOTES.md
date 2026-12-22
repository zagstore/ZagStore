# Build 88: Zag Store 1.1.0 Beta 3 candidate

Baseline: Build 87, which the user tested on their iPhone. Specification: `docs/BUILD88-SPEC.md`.
The in-app label is now "1.1.0 Beta 3" (`ZAG_PRERELEASE_NUMBER=3`).

## Changes

**Floating window bar**
- **Left:** Close (red), Minimise (yellow) and Maximise/Restore (green), as standalone circles directly on the header.
  - No capsule, panel or glass sits behind them.
  - Each circle is 26 pt, inside a 44 pt touch target.
  - The symbol is always shown in dark ink, so colour is never the only cue.
  - Green shows plus to fill the screen and two overlapping windows to restore. The diagonal arrows are gone.
- **Right:** the guest's own icon and the signature-Z sliders, in one Liquid Glass capsule.
  - The icon's menu switches to another running session or opens Running Apps.
  - The sliders open the layout and Content Scale panel directly.
- **Removed:**
  - the app name chip;
  - its chevron;
  - its menu: the intermediary "Window Options" step;
  - the panel's duplicate Switch, Minimise and Close.
- **Drag surface:** an invisible area fills the space between the two groups, at least 44 pt wide in a 300 pt window. On iOS 26 an empty part of the bar hit-tests to nothing, so a touch there used to reach the guest instead of the move gesture.
- **Full screen:** the pill shows the same traffic lights beside the tools capsule.

**Dock and collapsed edge tab**
- A UIKit pan on the hosting view itself replaces Build 87's SwiftUI drag.
  - On device, Build 87's drag sat behind the dock's buttons, which took the touch first. The dock therefore moved only when the finger lifted.
- **During the drag:**
  - The pan is recognised alongside SwiftUI's own gestures, and cancels the button press once the finger starts moving.
  - Every update moves the real view, so its drawing and touch region move together, without animation.
- **Repositioning:** nothing else repositions the dock mid-drag, including rotation, edge updates and animations.
- **Saving:** the position settles, and is saved, once the finger lifts.

**Settings**
- The Containers row now shows the `zag.containers` glyph.
- SwiftUI's `Image("zag.containers")` draws nothing for this symbol asset (reproduced in the iOS 26.5 simulator). The asset now loads through UIKit, as the context menus already did.
- The same fix applies to the Containers empty states and the information sheet.

**Add to Home Screen**
- **Where:**
  - the guest context menus (both list styles);
  - the Your Workspace tiles;
  - both app management pages;
  - every profile's context and "…" menus.
- **Setup sheet:**
  - the app's original icon;
  - a name;
  - the profile;
  - Opens In: Profile Setting, Full Screen or Floating Window.
- **Apple Shortcuts:** step-by-step instructions, an Open Shortcuts button and a Save App Icon button.
  - The Save App Icon button exports the original icon PNG for the Home Screen icon.
- **Open Container action:**
  - App Intent in the app target: no extension, no entitlement.
  - Parameters: app, profile and window.
  - It lists only visible apps, and only while Containers is supported and on.
- **Copy Launch Link:** a fallback for other launchers.
- **Launch path:**
  - Every link is strictly validated: Zag Store's own install scheme, known fields once each, a `.app` folder name, a profile UUID and the window value.
  - It then goes to Apps → Containers and the existing open path, `openGuest` → `ZagGuestSwitch.open`.
  - That path applies, as for the Open button:
    - lock and hiding rules;
    - profile ownership;
    - the concurrency limit;
    - the low-memory refusal;
    - the launch claim;
    - `runApp`'s signing and launch checks.
- **Running session:** if the app is already running in that profile, its window comes back.
- **Updates and moves:** links name the app's folder, its bundle identifier and the profile UUID.
  - They survive Zag Store updates and guest re-signing.
  - An app reinstalled into another folder is found by its bundle identifier.
- **Removed app or profile:** Zag Store says so. It never opens another profile instead.
- **Window choice:** applied to that one opening only, for that profile, within 20 seconds.
- **Upstream review:**
  - LiveContainer's LaunchAppExtension and ShareExtension are not part of Zag Store, and were not added.
  - Upstream's web clip profile is not offered: Safari views reject its `data:` URL, which crashed in the iOS 26.5 simulator.
  - A loopback download into Safari was prototyped, but its behaviour in the simulator was inconsistent, so it is not shipped.

**Strings:** new strings were added to the catalogue and every translation template, as additions only. The official Bulgarian pack is unchanged.

## Tests (targeted)
- `scripts/build88/run-dock-drag-test.sh`: XCUITest real-finger drags on dock-shaped SwiftUI content hosted as the dock is, using the shipping `ZagDockDragController`.
  - Each drag starts on a SwiftUI button and is held at the end.
  - **Rail:** 113 frames sampled at 54 positions.
  - **Edge tab:** 136 frames at 72 positions.
  - Both: zero lag, drawn where the view is, no animation, touches land on the dock, one settle after lifting.
  - A tap still presses the button, and a drag does not.
- `scripts/build88/run-window-sim-test.sh`: the real window controller in the iOS 26.5 simulator.
  - Lights in order and colour, standalone, in 44 pt targets.
  - Green toggles between Full Screen and Restore.
  - Tools capsule in one glass.
  - Groups 4 pt from the edges, with at least 44 pt free between them.
  - A middle touch reaches the move gesture.
  - Plus Build 87's drag, resize and full-screen checks.
- `scripts/build88/run-home-screen-link-test.sh`: the shipping link code, with 35 checks.
  - It accepts valid links and rejects 21 hostile ones: other schemes, traversal, extra or duplicate fields, credentials, port, path, fragment, malformed values and oversize.
  - It resolves by folder or by bundle ID, and reports removed apps and profiles.
  - Created links round-trip.
- `scripts/build88/test_build88.py` and the earlier suites (Builds 84 to 87) for the code they cover. Their Build 87 window-bar assertions were updated to the Build 88 design.
- Runtime security, main-profile and guest-preference tests, translation sync and preservation, entitlements and signing (package script).

## Not tested
- No Build 88 change has been tested on a device.
- Shortcuts' discovery of the Open Container action, and the Home Screen flow, need iOS and the Shortcuts app.
- iOS can still end guests in the background or under memory pressure.
