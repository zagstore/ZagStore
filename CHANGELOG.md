# Changelog

This file tracks public Zag Store releases. Beta 2 and every later release require iOS/iPadOS 16.4 or later. Entries summarize published release notes, not independent physical-device verification. The distribution IPAs are unsigned.

## 1.1.0 Beta 3 (build 16): 23 December 2026

[Release notes](https://github.com/zagstore/zag-store-releases/releases/tag/v1.1.0-beta.3) · [Download](https://github.com/zagstore/zag-store-releases/releases/tag/v1.1.0-beta.3)

- Zag Containers: apps run in a separate Containers runtime process (based on LiveContainer, modified, AGPL-3.0), with Your Workspace, profiles per app, windows, the dock and a memory overview. Profiles share runtime storage and aren't separate iOS security sandboxes.
- Picture in Picture for Containers windows, from a window's options or automatically when leaving Zag Store. Presentation only: iOS doesn't pass touches to Picture in Picture.
- Four configurations from one build: Standard, Zag VPN, Containers, and Containers + Zag VPN. Updates keep the installed configuration.
- Settings → Acknowledgements names the LiveContainer and litehook modifications and links the corresponding source.
- Built with Xcode 27.2 and the iOS 27.2 SDK (native iPhone Duo support). Minimum iOS/iPadOS 16.4. Install Containers with Zag Loader 1.2.2.

## 1.0.1 (build 10), Stable: 10 December 2026

[Release notes](https://github.com/zagstore/ZagStore/releases/tag/v1.0.1) · [Download](https://github.com/zagstore/zag-store-releases/releases/tag/v1.0.1)

The first stable release.

- Stable is the default update channel. New installations use Stable; existing installations move from Beta to Stable once, and choosing Beta again afterwards is kept. Beta and Nightly are opt-in.
- Signed (Ed25519) update metadata on the Stable and Beta channels, each with its own sequence floor.
- Opening Software Update checks the selected channel automatically, with one full-screen presentation for every channel and no manual refresh.
- Activity: one timeline of app and Apple Account activity, with a summary, Needs Attention, Insights, search and CSV export.
- Devices: pairing, connection, signing and Developer Mode readiness, and Manage Storage.
- Sources: the Your Sources overview, and Sort By, Import and Export in one repository menu.
- Signing Setup accepts a modern encrypted pairing from Zag Loader 1.2.0 on supported devices without replacing an existing pairing.
- iPad: native bottom tabs and full-width search. More resilient startup and a portrait-only launch animation.
- Beta-channel installations of Beta 9 and earlier are offered 1.0.1 in the app. Betas set to Stable or Nightly must switch to Beta once, or install 1.0.1 manually.

Unsigned IPA `ZagStore-1.0.1.ipa`, SHA-256 `176fcb11dcd43401a03d9b0bbd8d3d1be7c2260767f8e66894d7944ee5e86311`. Source: [Source provenance](docs/SOURCE-PROVENANCE.md#101-build-10-stable).

## 1.0.0 Beta 9 (build 90010): 8 December 2026

[Release notes](https://github.com/zagstore/ZagStore/releases/tag/v1.0.0-beta.9) · [Download](https://github.com/zagstore/zag-store-releases/releases/tag/v1.0.0-beta.9)

- Improved Apple ID authentication transport and diagnostics.
- Improved local device pairing and connection handling.
- Refined the Software Update experience, Settings presentation and installed-app handling.
- Compatibility with Zag Loader 1.1.1.

Unsigned IPA SHA-256: `9aaeeb863420b56902b6fc6b1e4265b8cf479f15fc8e74bc027ad9219081f4f1`.

## 1.0.0 Beta 8 (build 8): 6 December 2026

[Release notes and download](https://github.com/zagstore/ZagStore/releases/tag/v1.0.0-beta.8)

- Unified PKCS#12 certificate acceptance policy, including modern and legacy formats and empty passwords.
- Improved certificate import, automatic signing configuration and signing errors.
- Corrected signing issues for certain Mach-O binaries.
- Added optional external archive handoff to TrollStore and TrollStore Lite.

Unsigned IPA SHA-256: `24043e15b88885c5ad518a2e46c4af9e1e07fd8ea7fb6ea1ab84527031ed7cfd`.

## 1.0.0 Beta 7 (build 7): 4 December 2026

[Release notes and download](https://github.com/zagstore/ZagStore/releases/tag/v1.0.0-beta.7)

- Introduced Today, animated editorial content and Zag Motion 2.
- Added automatic signing setup from the website, guided onboarding and featured repositories.
- Revised Apple ID self-update workflow (end-to-end device validation pending at release).
- Improved navigation, Games, Apps, news caching and reliability.
- Made Beta the default update channel for new users.

Unsigned IPA SHA-256: `ddaf56a8f0277154c352a200df1a61336590e7014668fb5ea13d4378bfd9b1b0`.

## 1.0.0 Beta 6 (build 6): 2 December 2026

[Release notes and download](https://github.com/zagstore/ZagStore/releases/tag/v1.0.0-beta.6)

- Introduced Zag Loader integration and automatic Apple ID Signing Setup.
- Improved multiple Apple ID session management, account-aware signing and renewal.
- Improved Refresh All, batch operations and Home Screen shortcuts.
- Strengthened authenticated update metadata validation.

Unsigned IPA SHA-256: `6a0110580a6449dc053b2b6d85d3f3271b5218ac8f815dfd300e785fc7cc533c`.

## 1.0.0 Beta 5 (build 5): 27 November 2026

[Release notes and download](https://github.com/zagstore/ZagStore/releases/tag/v1.0.0-beta.5)

- Introduced native Apple ID signing alongside certificate signing.
- Added multiple remembered accounts and original signing-owner retention.
- Added unified Refresh All, eligible profile-only renewal, automatic refresh and expiry reminders.
- Improved signing identity information, installation management and Quick Actions/Shortcuts.

Unsigned IPA SHA-256: `58581b8c8801fe5ea1b17ed4f3d987889a7d823ef247c5f0ab34d1f1855076ed`.

## 1.0.0 Beta 4 (build 4): 18 November 2026

[Release notes and download](https://github.com/zagstore/ZagStore/releases/tag/v1.0.0-beta.4)

- Rebuilt Software Update with measured progress, real download size and expandable release notes.
- Added Restart to Complete, native Up to Date presentation and installed-version confirmation.
- Refined version information, welcome, pairing repair and offline launch behavior.
- The refreshed build dated 17 November retains build 4; existing build 4 installations are not offered it as an in-app update.

Refreshed unsigned IPA: `ZagStore-1.0.0-beta.4-29db51a3.ipa`. SHA-256: `0788c347f702100f74a1253ad443d6e630c92673faa9422580aed73c024ed236`.

## 1.0.0 Beta 3 (build 3): 15 November 2026

Privacy and update-integrity improvements. [Release](https://github.com/zagstore/ZagStore/releases/tag/v1.0.0-beta.3)

- Added anonymous foreground usage sessions for website activity statistics, with a separate opt-out in **Settings > Privacy**. A fresh random ID is used for each session; no persistent device identifier or installed-app list is sent.
- Strengthened self-update downloads with bounded-memory streaming and package-integrity checks during import; stale prepared update state is discarded.
- Added automated tests covering usage-session reporting, self-update integrity, import integrity and update-metadata conformance.
- Updated repository/documentation links for the `zagstore` GitHub organisation.
- Incremented the Beta build number to **3**; the Beta update trust key remains `zag-v2-2026-b`.

**Unsigned IPA:** `ZagStore-1.0.0-beta.3.ipa` (must be signed with your own certificate and provisioning profile). SHA-256: `da743f30f32723ab2bb16051734caa109fd75d1fdaa292cdcb70c968d582f741`.

**Verified source commit:** [`87539ba2`](https://github.com/zagstore/ZagStore/commit/87539ba2a2dc18b652e4996d3c803916e2d5f137). This is the source commit recorded in the published Beta 3 release notes.

## 1.0.0 Beta 2 (build 2): 13 November 2026

Maintenance and update infrastructure release. [Release](https://github.com/zagstore/ZagStore/releases/tag/v1.0.0-beta.2)

- Beta channel update information is signed with the new key `zag-v2-2026-b`, which replaces the retired `zag-v2-2026-a`.
- Signature, expiry and anti-rollback checks stay in place, now with the new key.
- Clearer messages when update information has expired, isn't valid yet, or is signed with a key this version doesn't trust.
- Beta 1 can't verify the new key, so it won't offer this update in the app. Install Beta 2 manually; later Betas arrive in the app.

Unsigned IPA: `ZagStore-1.0.0-unsigned.ipa`, SHA-256 `5bb93c02230a97f3b4eb2c22e4f98ba15f4c5cf71602c2035de139ed81193cd6`. Its exact source is recorded in [Source provenance](docs/SOURCE-PROVENANCE.md).

## 1.0.0 Beta 1 (build 2): 15 October 2026

- First Zag Store beta: Stable, Beta and Nightly channel selection, and manual update checks.
