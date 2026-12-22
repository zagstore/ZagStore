# Remaining validation and production integration plan

Baseline: Build 65 (`RUNTIME-CHECKPOINT-BUILD65.md`). Goal: one installed Zag Store, with conventional IPAs
running only in the separately signed LiveProcess extension, on free Apple accounts, with persistent guest data and
credential isolation. Route A stays lab-only. Route C is not approved and is not part of this plan.

## What is proven, and what is not

| Area | Status |
|---|---|
| Guest executes in LiveProcess from a sealed launch copy; UIKit and SwiftUI render and respond | Proven (B64, B65) |
| Guest data persists across guest relaunch and Store restart | Proven (B65) |
| Guest data and installs survive in-place Store updates | Proven by the in-place updates from Build 61 to 65: PlainUIKit and its data were kept |
| Store Keychain group unreachable from guest code | Proven (DENIED) |
| Complete credential enumeration | **Unverified** |
| Malformed IPC rejected by the host | **Unverified** (offline tests only) |
| **In-Store install of a conventional IPA** (validate, patch, sign with the Store's key, seal, install) | **Unverified in the integrated app.** Both test guests were sealed by dev Zag Store and imported through the lab-only path |
| Certificate change or 7-day renewal while guests are installed | Unverified |
| Update, removal with data kept, backup and restore, profiles | Offline tests only |

The in-Store install path is the largest gap. It is the production route for "conventional IPAs", and nothing on
the device has exercised it yet.

## Part A: validation on the installed Build 65 (no build)

Run each on the device and send the Launch Report text, or put it in iCloud Drive `Newest/65`. Only the Guest Probe
is used for anything that changes or removes data. PlainUIKit is only launched.

| # | Test | Pass criterion |
|---|---|---|
| A1 | Launch Report of a Probe launch | `guest-app-group-data`: "redirected into the guest's private data folder"; stage 2 "yes"; no alert |
| A2 | Windows: minimise, restore from the dock, drag, resize, rotate, close, relaunch | Each works; with no guest showing, the Store responds everywhere |
| A3 | Launch PlainUIKit while the Probe runs | Refused: one guest at a time |
| A4 | Switch light and dark appearance, browse the list, launch both guests | Neither refused; the reports show "verified" |
| A5 | Probe: "Quit and return to host"; then close the Lab from the app switcher while the Probe runs, and relaunch | No stale "still running" refusal; the counters keep counting |
| A6 | Probe profiles: add a second profile, launch it, write a note | Counters start at 1, separate note; the first profile unchanged |
| A7 | Probe data backup, then restore | Counters and note restored |
| A8 | Re-import the same Probe package (replace) | Data kept; launch "verified" with the new record |
| A9 | Remove the Probe keeping its data, then re-import | Data comes back |
| A10 | Remove the Probe including data, then re-import | Fresh data; no leftover launch copy or icon cache |

A8–A10 change only the Probe. A9 and A10 can be skipped if you'd rather keep the Probe as installed.

## Part B: items that need a build or a new guest package (decide before building)

| # | Item | Why | What it needs |
|---|---|---|---|
| B1 | **Integrated in-Store install** of an unsigned conventional IPA (`PlainUIKit-unsigned.ipa`, `ZagGuestProbe-Build55-unsigned.ipa`) | Production route; never run in the integrated app | A Lab build where the Store holds a signing identity in its protected storage. Today the Lab uses dev Store packages. Decision: which identity the Lab may use, without exporting keys or touching dev Zag Store |
| B2 | **Malformed IPC** | Unverified | A separate `ZAG_RUNTIME_SECURITY_LAB` candidate, which has the host fixture plus the synthetic credential. One lab build, never shipped |
| B3 | **Wider credential enumeration** | "None detected" covers only what the probe checks | A new probe build that checks every Keychain class and access group it can reach, the runtime App Group, known Store paths (expected: sandbox-denied), and shared defaults suites. It reports only names and statuses, never secret values. It has to be sealed by dev Zag Store as before (your step) |
| B4 | **Certificate change and renewal** | After the Lab's certificate changes, guests signed by the old one may stop loading | Observe at the next natural renewal. In production, `ZagContainerRefresh` re-signs guests; that path has to be validated together with B1 |
| B5 | Deferred correctness items | Production quality | Guest app extensions (off), extra scenes (`requestSceneSessionActivation`, not implemented), guest crash reporting in the Launch Report |

Recommended order: B1 (it gates production), then B2 and B3 in one security-lab candidate. B4 happens when renewal
does.

## Part C: production integration

Each phase ends at a gate, and nothing moves to production repositories without your approval.

1. **Freeze the baseline.** Build 65 sources and tags are the reference. Production work goes on a new branch from
   `fe3227ea`; the lab branch keeps receiving lab-only fixes.
2. **Remove lab-only behaviour from production builds.**
   - `ZAG_RUNTIME_LAB_LEGACY_IMPORT`: the signed lab-package import and the legacy-target rule. Lab only, never in
     production.
   - `ZAG_RUNTIME_SECURITY_LAB`: the synthetic credential and the IPC fixture.
   - The lab identity `com.cwd43.gu29`.
   - Gate: a production build check that fails if any lab string or symbol appears in the products ("Import Signed
     Lab Package", `ZagLab.`, `ZagRuntimeLabLegacyImport`, the lab bundle identifier).
3. **Production identity and entitlements.**
   - Integrated detection already keys on the production prefix `app.zagstore.ios` or the `ZagRuntimeAppGroup`
     declaration.
   - Needed: a LiveProcess extension App ID under the production app, and the runtime App Group
     `group.app.zagstore.runtime.<TEAM>`. No other new entitlements.
   - Free accounts: the app with its extension uses one installation slot and two App IDs. That cost and the App
     Group availability have to be stated in the onboarding and confirmed with a fresh free account (the Lab's App IDs
     already exist, so the Lab can't show the first-time cost).
   - Gate: the entitlement diff is limited to the extension and the App Group.
4. **The in-Store install path in the integrated Store (B1).** IPA → validate → patch → sign with the Store's
   protected key → seal → install record → launch. This includes `ZagContainerRefresh` after a certificate change.
   - Gate: B1 and B4 pass on the device.
5. **Diagnostics policy.** Keep the Launch Reports, which hold stage names and reasons only, never credentials, as a
   support tool. Decide whether the visual-confirmation buttons ship; recommended: only behind a diagnostics setting.
   Keep the LiveProcess checkpoint files bounded and pruned (already 30 files).
6. **Migration for existing users.** Users with the retired standalone Zag Containers host keep their data there:
   sandboxes can't be read across apps. Offer per-guest data export in the old host and import in the Store through
   the existing archive path. Guests themselves are reinstalled from their IPAs, so no signed bundle moves between
   apps.
7. **Release validation matrix.**
   - Supported iOS versions (the hosting-controller path on iOS 17 and later; the presenter path below that, which is
     untested on the device), iPhone and iPad.
   - Free and paid accounts, a 7-day renewal cycle, Store update over an existing install, low storage, and a guest
     crash.
   - Repeat the Part A tests on the production build.
8. **Security sign-off.**
   - Proven: Keychain group denial, B2 (malformed IPC), and B3 (enumeration).
   - Re-run: the static suite, plus the seal, launch-copy, identity, icon and presentation harnesses.
   - Confirm the TPRO denial count stays 0, and the `mmap` workaround and the library-validation bypass stay off.
   - Gate: no open finding before release.

## Decisions needed from you
1. Approve Part A as written, and say whether A9–A10 (removal tests) may run on the Probe.
2. For B1: which signing identity the integrated Lab may hold, under the existing constraints.
3. Whether to prepare the B2 + B3 security-lab candidate after B1, and the new probe package for B3.
4. Whether the diagnostics screens ship in production, or stay behind a setting.
