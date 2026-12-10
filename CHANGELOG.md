# Changelog

This file tracks public Zag Store releases. Beta 2 through Beta 8 require iOS/iPadOS 16.4 or later. Entries summarize published release notes, not independent physical-device verification. The distribution IPAs are unsigned.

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
