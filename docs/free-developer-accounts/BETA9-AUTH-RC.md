# Beta 9 release candidate 90009 (2026-12-08)

RC 90009 is the designated Beta 9 release candidate. It carries the 90006 sign-in path (consolidated in RC 90008), a fix for the app-update regression, and two Software Update refinements. Zag Loader 1.1.1 (4) has the same sign-in behaviour. Nothing here is merged, pushed or published. Findings and evidence for sign-in: [APPLE-AUTH-SIGNIN-503-CONNECTION.md](APPLE-AUTH-SIGNIN-503-CONNECTION.md).

| | |
|---|---|
| Source | `beta9/auth-rc` at `779a6156` |
| Artifact | `beta9-rc-90009/ZagStore-Beta9-RC-90009-unsigned.ipa` |
| SHA-256 | `c7764ce30502bc0067d14de543ce1f98d49da1328d59ed45294813dedbf5ccc4` |
| Version | 1.0.0 (90009), `app.zagstore.ios` |
| Compared with 90008 | Same User-Agent strings (`.macLegacy`), same entitlements; Info.plist differs only in CFBundleVersion |

## Zag Store: branch `beta9/auth-rc`
Base `9f08f30e` (Beta 9 candidate 90004). Merges cleanly into `beta9/duo-sdk-independent` (`git merge-tree`, no conflicts).

| Commit | Change |
|---|---|
| `2ae839f4` and earlier on `beta9/auth-503-transport` | One fresh HTTP/1.1 connection per Apple request; no cookies; no retries of a 503 |
| `3f181df1` | Per-request diagnostics: status, content type, body size, connection, protocol, transactions, duration, clock offset |
| `b208c0c4` | 90005 findings |
| `fec361e4` | Retry-After stated when Apple sends it; a 503 after an accepted 2FA code explained |
| `070cc870` | 90006 findings, facts separated from open questions |
| `a8d653a5`, `528ba1e3` | A stored device identity is replaced only when apple-auth cannot load it (confirmed local corruption). A 503, a 429, a lost connection or an unexpected 200 never replaces it |
| `83cd86e2` | RC notes |
| `308efa3d` | zag-isideload: edge-stub tests moved out of `src/` (RC 90008) |
| `31328e22` | **Updates always install and modify the existing installation** (see below) |
| `779a6156` | Software Update, up to date: native checkmark and More Details (see below) |

Unchanged from 90006: the `.macLegacy` client-info and User-Agent, native Anisette, the bundle identifier, Keychain groups, entitlements and signing.

The real-Mac User-Agent change (90007) remains on `beta9/auth-503-ua` only. It is built (`beta9-candidate-90007-ua/`) but not installed.

### Update regression: root cause and fix (`31328e22`)
**Symptom.** Tapping Update in the avatar popup showed Preparing, then returned to Update. The app then appeared twice on the Apps page, both rows offering Update.

**Evidence** (read-only copy of the installed build 8's data, 2026-12-08):
- `signing_options.post_installAppAfterSigned = false` (Install After Signing off).
- New Signed records at 13:07–13:08: Documents 8.23.2 beside the installed 8.22.9, and TOR VPN 12.9 (twice) beside the installed 12.5.
- The activity history shows these updates as Signed, never Installed.

**Cause.**
1. Every update entry point uses `ZagUpdateTransactionManager.prepare` and then `installPreparedUpdate`. These are the avatar popup, the Apps page, Update All, Sources, context menus, Home Screen quick actions and Shortcuts.
2. With Install After Signing off, `prepare` saved the signed update without installing it. Both the certificate and the Apple ID branches did this. It cleared the stage, and `installPreparedUpdate` returned false. The pill therefore returned to Update, with no error.
3. The saved copy had the installed app's bundle identifier and no pending-installation marker. The Apps page counted it as installed, so it showed a second row. The device still reported the old version, so both rows matched the same available update.
4. A failed preparation does not create a visible record: a failed installation keeps its staged record hidden.

**Not an RC regression.** The same code is in published Beta 8 (`35ad7701`). Between Beta 8 and the RC base, only wording changed in these files. The bug appears once Install After Signing is turned off, from any entry point.

**Second defect.** When the same update was already in progress, `prepare` returned without calling its completion. Update All awaits that completion (`prepareAsync`), so it could wait forever.

**Fix.**
- **Always install.** An update always installs through the manager's verified path. Install After Signing now governs manual signing only.
- **Identity is preserved.** The signing method and owner come from the existing installation: the native Apple ID owner, or the single certificate that signed the installed version. Data is kept because the identifier is unchanged.
- **One operation per installation** (`ZagUpdateOperationGuard`), across every entry point and every update record for the same installed bundle identifier. A second request fails with "… is already being updated".
- **In-progress requests report an error.** They no longer go silent.
- **Existing duplicates** (`ZagInstalledRecordReconciliation`):
  - Of several Installed-looking records under one identifier, only the one matching the version the device reports stays Installed. When several match, the newest is kept.
  - The rest are listed as signed copies.
  - Nothing is deleted, uninstalled, re-signed or revoked.
  - A group without a device report, or without a matching record, is left as it was.
  - After the next successful update, the existing completion removes the superseded copies, as before.
- **Unchanged.** Success updates the record, removes the update and refreshes every surface. Failure keeps the original record and version and shows the error.

**Tests.** `scripts/test-zag-update-reconciliation.sh` passes 12 unit tests built on the device's real records, plus source checks:
- no sign-only update path;
- the guard is checked before any download;
- failure deletes nothing;
- every entry point uses the shared transaction path.

It does not drive the UI or a restart: that is the device validation below.

### Software Update refinements (`779a6156`)
Measured against iOS 27.3 Settings at Dynamic Type xLarge, on simulator renders in light and dark mode:
- **Checkmark:** `checkmark.circle.fill`, regular weight, system grey, with the check cut out to the background. Disc 155 px (native 153), check 71×71 px (native 70×69), stroke 12 px (native 12).
- **More Details:** a centred button with no chevron, in body text, in the window's theme tint like every Settings row, so it follows a theme change. Gap below the release 82 px (native 82), was 114.

Since 90004, More Details has been a Button. In Beta 8 it was a NavigationLink, which made the whole row a navigation cell with a leading label and a chevron.

### Build
```
cd ~/Documents/ZagStore-Beta9-LocalPairing-kdTCwI/auth-503   # reuses its build products
git checkout -q --detach 779a6156
T=~/Documents/ZagStore-Beta9-LocalPairing-kdTCwI/test-build.wXO16SHA
TMPDIR=$T/tmp make iphoneos ZAG_BUILD_NUMBER=90009 > $T/candidate-90009-final-build.log 2>&1
git checkout -q beta9/auth-503-transport
```

Superseded: RC 90008 (`308efa3d`), SHA-256 `552befdf7da615e781c294d0b3ac0a6b431a8b4094e77c84631b7fb619c91a68`.

### In-place update of the existing installation (prepared, not installed)
`beta9-rc-90009/inplace-com.cwd43.gu29/Payload/Feather.app` is 90009 re-signed as an update of the installed Zag Store, verified against the installed build 8. Build 8's evidence is its own stored self-signed copy, `Documents/Signed/22B60360…/Feather.app`, read from the device.

| | Installed build 8 | 90009 in-place |
|---|---|---|
| Bundle identifier | `com.cwd43.gu29` | `com.cwd43.gu29` |
| Certificate | iPhone Distribution: Youtan Wu (7S3MGZK59N) | the same identity |
| Profile | `00008130-000E3D9C2110001C_BXGL`, expires 2027-09-23, this iPhone only | byte-identical |
| Entitlements | the profile's | identical, including `keychain-access-groups` `7S3MGZK59N.*` and app group `group.zunbengege.top` |

Data continuity:
- **Core Data:** the model is unchanged since Beta 8.
- **Store-load failures:** 90009 no longer resets the library on a store-load failure (Beta 8 deleted the store and files).
- **Apple ID sessions:** the one-time migration copies the legacy session to its per-account scope and does not delete it.
- **Keychain:** items are kept, because the team and access groups are unchanged.

No extensions. The only Info.plist changes from build 8 are the version and the local-network wording.

Install, when approved. This updates in place and does not uninstall:
```
xcrun devicectl device install app --device 8A6BBCC0-EA51-5B93-AF9C-578A9D39F89D \
  ~/Documents/ZagStore-Beta9-LocalPairing-kdTCwI/beta9-rc-90009/inplace-com.cwd43.gu29/Payload/Feather.app
```

Device validation:
1. Before updating, note the two Documents and TOR VPN rows.
2. **After launch:**
   - Documents (8.22.9) and TOR VPN (12.5) each show once, with Update;
   - the 8.23.2 and 12.9 copies show as signed copies;
   - Apple ID, certificates, sources and settings are intact.
3. **Avatar popup:** Update Documents. Expected: Preparing → Installing → Open; one row, 8.23.2, no Update.
4. **Apps page:** the same for TOR VPN. Double-tap or start it from a second surface: the second request reports "already being updated".
5. Relaunch: still one row each.

## Zag Loader 1.1.1 (4): branch `loader/auth-503-connection`
Base `c4198ff1`, the published corresponding source of Zag Loader 1.1.0 (3). The published Intel app was built from `ZagLoader-tvOS` `17bf9259`, whose app code is identical (only build configuration differs). Submodules are at the published pins: IDeviceKitten `47476ac2`, Zsign `b0435b48`, IDeviceKit-Zag `d2f04a81`.

| Commit | Change |
|---|---|
| `7427033c` | Desktop ADI provisioning: one connection per Apple request; a 503 is not retried |
| `c6894abb` | GrandSlam client: HTTP/1.1 only, no connection reuse |
| `8e40c772` | Privacy-safe trace of each Apple request (same operation names as Zag Store) |
| `1e2ffa9c` | Trace in diagnostics; Retry-After and post-2FA guidance shown to the person |
| `d2cdd036` | Desktop provisioning trace; a failed provisioning keeps the stored identity |
| `52320737` | Version as a build parameter, so this candidate is 1.1.1 (4), newer than 1.1.0 (3) in the update feed |
| `ed292264` | zag-isideload: edge-stub tests moved out of `src/` |
| `ca393253` | About link: `https://github.com/zagstore/ZagLoader` |

Final package, `loader-candidate-1.1.1-4/`, built from `ca393253`:
- **App:** `Zag Loader.app`, 1.1.1 (4), x86_64, macOS 13.0 minimum. It uses the published update feed and key, and native Anisette only.
- **DMG:** `Zag-Loader-1.1.1.dmg`, SHA-256 `e8257949680df59349f054da3d7fa9b5e92d90c2025879a180d09cfd578f9d2d`.
- **Compared with the published 1.1.0:** the same 1,843 files; only the version differs in Info.plist; the same helper capabilities.
- **Tests:** Python 241 passed (1 skipped), native USB 22, Rust 59 + 22 + 1, fork check and desktop transport tests passed.

Unchanged:
- the `.macLegacy` identity sent by `DesktopAnisette.swift`;
- the native provider: the app sets `ZAG_ANISETTE_URL` empty and has no fallback to a remote service;
- the bundle identifier `app.zagstore.installer`;
- the update feed and its signing key;
- the macOS 13.0 minimum.

Status: built and verified, independent of Zag Store 90009. It is ad-hoc signed and not notarized. Developer ID signing, notarization, the arm64 build (CI) and the signed appcast belong to the publication step, and none of those have been run. Its live sign-in is still part of the first-time validation below.

### Build (Intel, as the published Intel 1.1.0 was)
The configuration is the published one, from `.github/workflows/zloader-arm64-candidate.yml`. The Python runtime is the pinned, hash-checked CPython 3.14.10 from `bootstrap-python.sh`.
```
cd ~/Documents/ZagStore-Beta9-LocalPairing-kdTCwI/loader-503
git -c protocol.file.allow=always submodule update --init   # URLs pointed at ~/Documents/ZagLoader-tvOS's copies
export ZAG_LAUNCH_PUBLIC_KEY='mmrUMaubenBt8Glyy3kp0+Cku33hlZuMlXPh2ki/ij4=' ZAG_PAIRING_HANDOFF_DEV=1 \
  ZAG_LOCAL_CANDIDATE_DEV=1 ZAG_LOADER_ANALYTICS_ENABLED=1 ZAG_PUBLIC_DESKTOP_UPDATES=1 \
  ZAG_TVOS_DEVELOPMENT=1 ZAG_TVOS_PUBLIC_RELEASE=1 MACOSX_DEPLOYMENT_TARGET=13.0 \
  PYTHONDONTWRITEBYTECODE=1 ZAG_LOADER_VERSION=1.1.1 ZAG_LOADER_BUILD=4
bash tools/zag-loader/build-1.0.0-candidate.sh \
  ~/Library/Caches/app.zagstore.desktop-installer-ui/python-3.14.10-x86_64 \
  ~/Documents/ZagStore-Beta9-LocalPairing-kdTCwI/loader-candidate-1.1.1-4/"Zag Loader.app"
```
The DMG is `hdiutil create -volname "Zag Loader" -fs APFS -format UDZO`, matching the published layout.

## Release notes (draft)
**Zag Store Beta 9**
- Signing in with an Apple ID is more reliable. Each request to Apple uses its own connection, as Apple's sign-in service expects.
- If Apple asks you to wait, Zag Store tells you how long.
- If Apple accepts your verification code but does not finish signing in, Zag Store says so. Nothing on your device is changed, and signing in again later may not need a new code.
- A temporary Apple outage no longer causes Zag Store to set up a new device identity. Your existing identity, and the trust Apple gave it, are kept.
- **Updating an app installs it and keeps a single entry**, whether you start from your account, the Apps page or Update All. Before, with Install After Signing off, an update was only signed and could appear as a second copy of the app. Existing duplicates are tidied without deleting anything.
- The Software Update page matches iOS more closely.

**Zag Loader**
- The same connection handling and messages as Zag Store for Apple sign-in and Mac setup.
- A failed Mac setup leaves the existing setup in place.
- Sign-in diagnostics list each Apple request's result, without account details.

## Regression results (offline, 2026-12-08)
**Sign-in and platform:** 19 suites on `83cd86e2`. The later `308efa3d` was test-only Rust, re-verified with `cargo test` and the fork check.
- **Pass:**
  - `apple-auth-corrupt-state`, `on-device-anisette`, `native-signin`;
  - `free-account-authentication`, `free-account-sign-in`, `free-account-foundation`, `free-account-keychain`, `free-account-portal`;
  - `developer-services`, `apple-accounts`, `account-transfer-diagnosis`;
  - `pairing-handoff`, `local-pairing-removal`, `apple-bridge`, `isideload-fork`.
- **Environment:** `free-account-signing` and `existing-account` need the git refs `public/main` and `zag-free-account-signing`, which are absent here.
- **As at baseline:** `native-signing-readiness` (its compile set lacks `ZagDeviceWording`). `pairing-zloader-interop` gives 36 passes and 4 failures, the same with the baseline, the published pair and the candidate.

**Updates:** 15 suites on `31328e22`.
- **Pass (11):**
  - `update-reconciliation` (new), `batch-policy`, `installed-release`, `repository-refresh`, `import-integrity`;
  - `update-card-status`, `update-choreography`, `update-presentation`, `update-progress-and-message`, `update-transfer-presentation`, `up-to-date-presentation`.
- **Fail (4):** they fail identically on `308efa3d` (RC 90008, before the fix). Each checks the source against a stale expectation; none finds a behaviour change in 90009.

| Suite | Failing check | Why | Release implication |
|---|---|---|---|
| `account-activity` | Account popup differs from baseline `6d44e013` beyond the approved route change | Three lines: the popup observes `ZagSelfUpdateAvailability` instead of the whole `ZagSelfUpdateCoordinator` (a re-render reduction in 90004). The suite's frozen baseline predates it | None. Same behaviour; the update-path popup is covered by `update-reconciliation` |
| `background-refresh` | "Games shows only the newest build's result" | Looks for a helper `indexState.accepts(generation:)` that no Beta 8 or Beta 9 revision has. The behaviour is inline: `latestIndexGeneration == generation` (`TabEnum.swift:1226`), unchanged since Beta 8 | None |
| `pairing-interface` | Expects the literal `"Pair This iPhone"` | 90004 made device wording iPad-aware: `"Pair This \(ZagDeviceWording.noun)"`, which still reads "Pair This iPhone" on iPhone | None |
| `device-link` | (1) Sources row job state must be `@ObservedObject`; (2) reads `Tunnel & Pairing/TunnelView.swift` | (1) The Sources row reads the shared `ZagInstallJobs` through `private let jobs`, as published Beta 8 does. (2) That file is not in Beta 8 or Beta 9 | None. Shipped Beta 8 behaviour; the expectations come from unmerged work |

These suites need their expectations updated before they can gate a release. That is test maintenance, deferred so the RC source stays fixed.

## Native iPad pairing discovery: status
Open, unchanged since 2026-12-08 07:24. Pairing code is identical from 90004 to 90009.
- **Target iPad:** an iPad 8th generation running iPadOS 26.7.3.
  - It browses for `_remotepairing-pairable-host._tcp` on Wi-Fi and USB.
  - It holds the advert in its mDNS cache.
  - It never delivers a browse result to remotepairingdeviced, and Settings › Developer Mode never lists Zag Store.
- **Ruled out:**
  - loss on the network;
  - the USB connection;
  - the advert's record set.
- **Not established:** whether the cause is the interface filter, the OS version or UI gating.
- **Comparison:** Mac-hosted probes appear on neighbouring iPhones but not on this iPad.
- **Evidence:** `ipad-diagnostics/` (logarchives, packet captures, `browse-usb-off-20261208-072408/ANALYSIS.md`).
- **Release position:** Beta 9 does not claim native iPad discovery. No advertiser change ships without iPad log evidence.

## Validation
### Physical (pending)
- The in-place update and duplicate checks above, on the iPhone 15 Pro Max.
- Software Update: the theme tint of More Details on the device.

### First-time users: controlled live plan (not started; needs approval)
The environment is prepared in `first-time-validation/` (README, plus 90008 signed for the profile's second device). The sign-in code of 90009 is identical to 90008's.
Purpose: observe the post-2FA path, which no build has yet completed, on an identity Apple has never seen.

1. **Device:** a test iPhone with no Zag Store data. Do not use the iPhone that holds the 90006 session and Zag Store build 8.
2. **Account:** a test Apple ID with 2FA and one trusted device, not used with any Zag build or other sideloading tool. Record only "fresh: yes".
3. **Build:** the RC, installed fresh; then one sign-in by its owner.
4. **Record:**
   - the "Device identity" and "Sign-in" log lines (trace only);
   - whether 2FA was asked;
   - the final stage and status;
   - Retry-After;
   - whether Teams shows the Personal Team.
5. **Stop rules:** at the first failure, stop. There is no second sign-in that day and no new identity. With a post-2FA 503, the follow-up is one sign-in on the **same** identity after the person chooses to retry, matching 2026-11-24 and 2026-12-08.
6. **Repeat for Zag Loader** on a Mac with no Loader Keychain items for that account. Use a second fresh account, not the first.
7. **Decision:**
   - If the RC completes 2FA on a fresh identity, the post-2FA question is closed.
   - If it fails at `reauth-srp-complete` again, 90007 (User-Agent consistency) is the next single change to test, on another fresh account.

## Known limitations
- **Zag Loader:** ad-hoc signed, not notarized; the arm64 build is CI-only.
- **Tests:**
  - `pairing-zloader-interop` has 4 failures, also present at baseline;
  - two suites need git refs absent here;
  - `native-signing-readiness` fails, as at baseline;
  - the four update suites above have stale expectations.
- **Sign-in:** the post-2FA path on a fresh identity is unvalidated.
- **Test profiles:**
  - the Auth Check profile expires 2026-12-15 and its second device is not connected;
  - the in-place profile expires 2027-09-23.
- **Update feeds:** they still reference `zagorskey/zag-store-releases`, now `zagstore/zag-store-releases`. Raw files resolve; the releases page redirects. Left unchanged as release infrastructure.
- **Native iPad discovery:** open, as above.
