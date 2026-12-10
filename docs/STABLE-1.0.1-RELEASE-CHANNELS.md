# First stable release, 1.0.1 (Build 10): release-channel audit (9 December 2026)

Owner decision: Zag Store **1.0.1 (Build 10)** is the first stable public release, not Beta 10. Nothing has been published and no production system has changed.

## Channel architecture in shipped builds (Beta 8 `35ad7701`, Beta 9 `de4747d6`, identical)

| Selected channel (Settings → Release Channel) | Discovery | Integrity of the metadata |
|---|---|---|
| Beta (`"beta"`; also the default when nothing was chosen) | `releases/v2/beta.json`, Ed25519-signed, pinned key, expiry, per-channel replay store (Keychain service `…production-beta`) | signed |
| Stable (stored as `"off"`) | v1 `releases/stable.json`, plain JSON over HTTPS | **unsigned**: GitHub/TLS plus the SHA-256 inside that unsigned file |
| Nightly | v1 `releases/nightly.json` | **unsigned** |

Neither v1 stable nor v1 nightly is published (only v1 `beta.json` and v2 exist), so Stable and Nightly users currently see "No release published". The installation path does not require an authenticated channel, so a v1 manifest would be acted on.

## How each existing installation reaches 1.0.1 (10)

| Installed, channel | Route | Result |
|---|---|---|
| Beta 2–9, **Beta** (the default and almost everyone) | Next signed beta manifest (sequence 18) names the stable IPA `v1.0.1/ZagStore-1.0.1.ipa`, payload channel `beta` | **Offered and installed in place.** 1.0.1 > 1.0.0 in the version comparison; the asset URL, build and signature are valid for Beta 8, Beta 9 and the current validator (tested); identity, SHA-256, replay and downgrade checks are unchanged. |
| Beta 2–9, **Stable** | v1 `stable.json` only | Not reachable without publishing **unsigned** metadata. Recommended: do not publish it. Ask these users to select Beta once, or reinstall manually. |
| Beta 2–9, **Nightly** | v1 `nightly.json` only | Same as Stable. |
| 1.0.1 and later, any channel | v2 signed manifest of that channel | Stable users need `releases/v2/stable.json` to be published (signed, its own sequence from 1). Until then they see "No release published". |

Beta 1 cannot verify the current key and was already a manual-install case.

App data survives because every route is an in-place update with the same bundle identifier, team and signing route as before.

## Source changes for 1.0.1 (this candidate)

- `Feather.xcconfig`: `FEATHER_PROJECT_VERSION=1.0.1`, `ZAG_RELEASE_CHANNEL=stable`. Project `CURRENT_PROJECT_VERSION = 10`.
- `ZagSelfUpdateCoordinator`:
  - **Every channel is discovered through signed v2 metadata.** Stable and Nightly no longer use unsigned v1 manifests. A missing v2 manifest (HTTP 404) reports "No release published" and never falls back to v1.
  - Separate replay stores per channel. Beta keeps its existing Keychain service, so the replay history of upgraded installations (sequence 17 and above) carries over.
  - The post-update splash names the verified executable's own channel (`ZagReleaseChannel`), so a stable release delivered through the beta manifest reads "Updated to 1.0.1 Stable 10", in the existing three-group design, not "Beta".
  - The default for installations that never chose a channel **stays Beta**, so no existing beta subscriber is moved silently.
- Settings footer for the stable build: "Version 1.0.1 (Build 10)" (existing `ZagInstalledRelease` rule for stable builds).
- `ops/releases/zag-public-release-policy.py --stable --build 10`: stable naming (`v1.0.1`, `ZagStore-1.0.1.ipa`), `ZagReleaseChannel` stable, no "Beta" in the notes or GitHub name, not a prerelease, payload channel stable or beta, and a beta build is never allowed on the stable manifest.
- `scripts/zag-build-release-candidate.sh`: candidates `ZagStore-1.0.1-10-candidate-<UTC timestamp>-<source digest>.ipa` plus `PROVENANCE.json`, with the dSYM kept in `~/Documents/ZagStore-Symbols/`. Info.plist stays 1.0.1 (10), so an approved candidate can be published byte-identically.

## Before publication (owner decisions and production work, not done)

1. Publish signed beta manifest sequence 18 naming `v1.0.1/ZagStore-1.0.1.ipa`. Optionally also a signed `v2/stable.json` (stable sequence 1).
2. Decide what to tell Beta 2–9 users who selected Stable or Nightly: switch to Beta once (recommended), or a manual install. Publishing unsigned v1 `stable.json` is not recommended.
3. Decide the default channel for **new** installations of 1.0.1 (currently Beta). Changing it to Stable for fresh installs only would need an install-history signal and a published `v2/stable.json` first.
4. `zag-release-unified.py` and the server staging and activation utilities are beta-only. They derive `v{version}-beta.{build}` and the website's "Zag Store … Beta …" label. They need a stable mode, reviewed separately, before 1.0.1 is deployed.
5. The Devices and Activity redesign is not started, as agreed.
