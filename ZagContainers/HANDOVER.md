# Zag Containers handover

**Priority 3.** The dedicated management screen replaces the tab bar. Keep the
internal executable name `LiveContainer` and runtime URL scheme for native adoption
and guest launching. The host display name and all localized bundle names are
Zag Containers. Build 3.8.16 uses the same development bundle identifier.

## Combined device checkpoint · 17 December 2026

The test iPhone received the existing Phase 4 Store and host IPAs from
`4f9953ad` in place. The native installation receipt confirmed the original
owner, signer, one profile and host build 3.8.16. All five guests and seven
profile directories retained their links and defaults. The tester confirmed
the single-screen interface. Imported source rows remain by design.

- Files → invalid signature fixture was refused. Apple ID installation replaced
  Guest Probe 1.1 with 1.3, and Return to Zag Store acknowledged success.
  The installed executable matched the test Store signer and host identifier.
- Default retained the earlier five launches, reached 7/7 on 1.1, and progressed
  through 8/8 to 9/9 after replacement. Work progressed from 1/1 to 2/2 and
  Default (restored) from 5/5 to 6/6. Each journal retained its full prior prefix.
  Both test password types matched on returning to Default. See [Security](SECURITY.md).
- Guest Probe 2 updated from 1.0 to 1.4 with the imported certificate. It matched
  the original host signer and retained its journal through 4/4 launches. Both
  password markers matched after the second launch. No credential findings
  across 528 readable files.
  Two permission gaps remain documented in [Security](SECURITY.md).
- The tester confirmed that iTorrent 2.3.0, Aidoku 0.9.1 and Delta 1.6 reached
  their main screens on this build. Transfers, source downloads and emulation
  were outside this launch check.
- Device validation of automatic renewal remains pending. The latest receipt showed
  23 December 2026 22:11:27 UTC expiry. Automatic eligibility begins 21 December
  22:11:27 UTC unless another renewal changes expiry. The dev Store switch was
  enabled and verified on 17 December. Keep the test account paired and the
  tunnel available. After iOS runs the task, verify the automatic success marker,
  an advanced host expiry, unchanged signer and the original signing time
  (16 December 2026 22:11:27 UTC). Compare the five apps, seven profile mappings
  and four probe journals against this baseline before and after relaunch.
  The receipt passed offline window and retry checks, and the signed Store passed
  the background task lifecycle tests. There was no previous automatic success
  marker. Manual refresh is separate.
- Xcode 26.5 compiled the portable fallback. On the Xcode 27.2 runner use the same
  isolated Release settings, then run `python3 ZagContainers/Tools/check-duo-dev.py
  <Feather.app> <build.log>` against the resulting app and compiler log. The checker
  rejected the 26.5 pair as expected. No native Duo claim or publication.

For repeat testing set `ZAG_PROFILE_CHECK=1`, `ZAG_PROBE_VERSION`, `ZAG_PROBE_ID`
and `ZAG_PROBE_OUT` when running `ZagContainers/TestGuest/build.sh`. Use the existing
guest identifiers. Keep device receipts, reports and signed artifacts outside Git.

**Phase 4 update.** Priority 1 is implemented on the development branch. See [Apple ID dev setup](APPLE-ID-DEV.md).
The isolated Store was built with Xcode 26.5, signed with the original test identity,
installed in place and launched on the paired phone. The original signed host IPA
is staged in the dev Store’s Documents folder as `ZagContainers-Phase3-dev-24dc5952.ipa`.
The dedicated Apple ID signed in and pairing succeeded. The initial setup reached
Apple's certificate request and received 7460. The recovery build successfully linked the original signer
on the phone and installed the host in place. The native receipt confirmed one
profile for the original team and unsuffixed host ID, with the signer retained.
Manual profile-only renewal advanced the verified expiry by 255 seconds without
changing the signing timestamp. The automatic batch selects the same verified host
receipt within the existing 48-hour window and permits only profile renewal.
Selection passed offline with the device receipt. An iOS-scheduled run remains
unobserved. Zsign-Zag is pinned at `0c189fc`.
After renewal, the tester confirmed installation of Guest Probe 1.1. The replaced
executable matched the renewed host signer and code identifier. Its three profile
links pointed to existing directories. The tester launched Guest Probe after replacement and confirmed its existing data was preserved.
All five guest bundle directories and seven data directories remained present.
Only Guest Probe’s bundle metadata changed during guest replacement.
Keep all five guests installed. The Phase 3 notes below describe the original baseline.

**Phase 3 state.** Phases 1–3 are complete and device-verified.
- Branch: `feature/zag-containers` (worktree `~/Documents/ZagStore-Containers`).
- Zsign submodule: Zsign-Zag `feature/zag-containers` at 7864867.
- Status tables: `README.md`. Security review: `SECURITY.md`.

## Ground rules (from the project owner)

- **Test environment:** use only the dedicated free test team **FTB8PRW638** and its test Apple ID,
  and the isolated dev environment. No other team, no real credentials.
- **No production:** no production deploys, releases or store changes.
- **Leave other work alone:** don't touch the dynamic-language branch. Keep all Zag Store features
  and native Duo support; Duo code is gated by `ZAG_FOLDABLE_SDK`, which needs SDK 27.1+.
- **Compatibility:** Zag Store keeps iOS 16.4; the host keeps iOS 15.
- **Security:** the host must never hold certificates, keys, passwords, Apple ID sessions or
  pairing records. Never call data profiles security sandboxes.
- **Way of working:** keep builds and cosmetics minimal. Commit and push validated milestones only.
  Keep personal details out of commits.

## Architecture

```
Zag Store (Feather/)                          Zag Containers host (LiveContainer + Host/Zag)
  Utilities/ZagContainers/
    ZagContainerInstallAction  long-press "Install in Container"
      preflight: canOpenURL(zagcontainers) → hello → compare cert SHA-1/team
      prepare:   ZagContainerGuestPreparer (validate, strip, ZagLCPatch, Zsign per Mach-O
                 with identifier = host bundle id, guest libraries without entitlements blob)
      package:   ZagContainerGuestPackage (.zagguest: manifest + SHA-256 per file)
    ZagContainerHandoff  loopback server (127.0.0.1, one-time token) ──► ZagHandoff.fetch
                         zagcontainers://install?port&token&size&sha256      ZagContainersView.confirm
                         ◄── zagstore-<bundle id>://containers-host (hello)  ZagGuestInstaller (staged, atomic swap)
                                                                             ZagHostLibrary (profiles, backup, recovery)
```

- **Host sources:** Zag-owned code is in `ZagContainers/Host/Zag/*.swift`. `patches/apply.sh`
  applies the patches and copies that folder into `LiveContainer/LiveContainerSwiftUI/Zag/`, which
  Xcode compiles automatically. Edit `Host/Zag`, never the copy.
- **Upstream edits** live in the ordered patches. Patch 0004 builds on 0002.
  The submodule working tree is dirty by design. Keep the pinned commit.
- **Vendored patcher:** `Feather/Utilities/ZagContainers/ZagLCPatch.m` is generated by
  `Tools/vendor-lc-patcher.py` from the pinned LiveContainer.

## Build, sign, install (dev)

These paths are examples; the scratch folder is temporary.
- **Host:**
  1. `bash ZagContainers/patches/apply.sh`
  2. `xcodebuild -project ZagContainers/LiveContainer/LiveContainer.xcodeproj -scheme LiveContainer -configuration Debug -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO LIVECONTAINER_BUNDLE_IDENTIFIER=app.zagstore.containers.dev build`
  3. `ZagContainers/Tools/dev-sign-app.sh <LiveContainer.app> <host profile> <identity SHA-1> <out>`
  4. Package the signed app in `Payload` and update through the dev Store as above.
- **Zag Store dev copy:**
  1. `xcodebuild -project Feather.xcodeproj -scheme Feather -configuration Release … CODE_SIGNING_ALLOWED=NO FEATHER_PRODUCT_BUNDLE_IDENTIFIER=app.zagstore.containers.storedev`
  2. Sign the same way with the storedev profile.
  3. Update the existing dev Store in place and reuse the linked test identity.
- **Profiles:** obtain them with a one-target stub Xcode project per bundle ID
  (`-allowProvisioningUpdates`, test team).
- **Mac tests:** `ZagContainers/Tools/test-zag-containers-native.sh` must print `ALL PASSED`. It
  covers the preparer, package, installer and backups, plus every refusal.

## Gotchas learned on device

- **Guest signing:**
  - Guests must be signed per Mach-O with the **host's** bundle identifier. Bundle-signed guests
    fail with "code signature invalid".
  - Guest libraries must have **no** entitlements blob. An empty XML blob makes iOS refuse the
    dlopen (Zsign `m_bOmitLibraryEntitlements`).
- **Data folders:** LiveContainer turns a guest's data `tmp` into a symlink, so never recreate
  existing data items.
- **Reply scheme:** the shared `zagstore` scheme reaches whichever Zag Store iOS picks, including a
  production install. Replies use `zagstore-<bundle id>`.
- **Deleting guests:** deleting a guest with LiveContainer's own "Apps" tab deletes its data. The
  Zag screen offers "Remove App, Keep Data".
- **Free account limits:** 3 sideloaded apps per device and 10 app IDs per week. Profiles expire
  after 7 days; the current host profile expires 2026-12-23.

## Historical Phase 3 backlog (see Phase 4 updates above)

1. **Host renewal:** sign and refresh the host through Zag Store's own pipeline
   (`ZagNativeAccountInstall` / free-account provisioner, Zag Store automatic refresh). Nothing is
   wired yet; today renewal is manual re-signing with the same bundle ID.
2. **Apple ID signing:** "Install in Container" works only with an imported certificate (p12 and
   the host's profile). Signing guests through the Apple ID (free account) path is not implemented.
3. **Keychain separation:** guests share one keychain group on a free profile (`SECURITY.md` §5).
4. **Remaining stock tabs:** the LiveContainer "Apps" and "Settings" tabs are still present. The
   Zag screen replaces their main uses.
5. **App icon:** the host still has the LiveContainer icon; only the name is branded.
6. **Duo:** builds of Zag Store with Duo enabled need Xcode 27.2 (private-repo CI). Not run.
7. **Compatibility:** only 3 third-party apps tested. Apps needing JIT, extensions, App Groups,
   iCloud or push are expected to fail or lose those features.
