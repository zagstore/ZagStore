# Beta 10 release numbering recovery (9 December 2026)

> **Decision (9 December 2026):** the owner approved 1.0.1 (Build 10), published as the first **stable** release rather than Beta 10. See `STABLE-1.0.1-RELEASE-CHANNELS.md` for how beta subscribers receive it. The ordering analysis below is unchanged: 1.0.1 (10) is offered to Beta 5–9.

Local investigation only. Nothing has been published, pushed or deployed.

## Evidence

| Item | Value |
|---|---|
| Public Beta 9 IPA | `ZagStore-1.0.0-beta.9.ipa`, SHA-256 `9aaeeb863420b56902b6fc6b1e4265b8cf479f15fc8e74bc027ad9219081f4f1` |
| Info.plist | `CFBundleShortVersionString` 1.0.0, `CFBundleVersion` 90010, `MinimumOSVersion` 16.4, `ZagReleaseChannel` beta |
| Executable UUID | `DBA81EB5-DB6D-34AF-A769-7EEE7D0A7686`; its dSYM is kept in `~/Documents/ZagStore-Symbols/` |
| Built from | `de4747d66a437a1a92fc0fc23da0816b609aec61` (`beta9/auth-rc`); the published IPA is byte-identical to `beta9-rc-90010/ZagStore-Beta9-RC-90010-unsigned.ipa` |
| Corresponding source commit | `a8957436` ("Publish corresponding source for Zag Store 1.0.0 Beta 9") |
| Signed manifest | beta v2, sequence 17, version 1.0.0, build "90010", the SHA-256 above |

The updater code (`ZagSelfUpdateCoordinator.swift`, `ZagPostUpdateMessage.swift`) is byte-identical in `de4747d6` and in the Beta 10 baseline `745270e0`.

## How installed apps decide (Beta 9 and Beta 10 alike)

1. **Discovery** (`ZagSelfUpdateCoordinator.checkAuthenticatedV2Channel`, lines 108-111): after Ed25519 verification, expiry and sequence checks (`ZagUpdateV2Discovery`, `ZagUpdateRollbackStore`), the release is offered only if `currentVersion < version`, or the versions are equal and `currentBuild < build`. Both comparisons use `String.compare(_:options: .numeric)`.
2. **Preparation** (lines 801-805): the same check again ("a signed manifest is not authorization to downgrade or reinstall").
3. **Handoff** (line 648, `ZagPostUpdateMessage.isReleaseAdvance`): the same rule.
4. **Artifact identity** (lines 735-740, 882-886): the downloaded IPA's `CFBundleShortVersionString` and `CFBundleVersion` must equal the signed manifest's.
5. **Replay** (`ZagUpdateRollbackStore`): a sequence lower than the highest accepted is rejected; the same sequence must carry the same payload digest.
6. **Strict payload** (`ZagUpdateMetadataV2.validatePayload`): exactly the twelve known keys. Adding any field (for example a release ordinal) makes Beta 9 reject the whole manifest.

The signed sequence orders manifests, not releases. Renewals of the same release raise it too, and the IPA does not carry it. Using it for release ordering would let any validly signed older release count as newer. It cannot replace the version/build check, and Beta 9 does not use it for ordering.

## Can Beta 9 update to 1.0.0 (10)?

No. Beta 9 compares "1.0.0" with "1.0.0" (same) and then "90010" with "10": 90010 is higher, so there is no update. No manifest can change this without falsifying the build, which Beta 9 then rejects in step 4. If a 1.0.0 (10) manifest were published at sequence 18, Beta 9 would accept and store sequence 18 and then report **up to date**, so its users would be stranded without being told.

`scripts/test-zag-release-order-matrix.sh` compiles the production `ZagPostUpdateMessage.swift`, from both the published Beta 9 source and the current tree, and runs the matrix through Foundation:

| Transition | Offered in the app |
|---|---|
| Beta 8 1.0.0 (8) → 1.0.0 (90010) | yes |
| Beta 8 1.0.0 (8) → 1.0.0 (10) | yes |
| Beta 9 1.0.0 (90010) → 1.0.0 (10) | **no** |
| Beta 9 1.0.0 (90010) → 1.0.1 (10) | yes |
| 1.0.0 (10) → 1.0.0 (11), 1.0.1 (10) → 1.0.1 (11) | yes |
| same version and build | no |
| 1.0.1 (10) → 1.0.0 (8) | no |

## Other installation paths

| Path | Lower build, same marketing version | Enforced by |
|---|---|---|
| In-app self-update (Apple ID free/paid team, imported certificate) | refused | our updater (above); Zsign has no version gate |
| Official source / repository update list | not shown as an update | our `SourcesViewModel._isRepositoryReleaseNewer` (same ordering) |
| Desktop Zag Installer `--upgrade` | refused ("not newer than the installed build") | `tools/zag-installer/zag_installer.py` `check_destination` |
| Website BYOC / OTA deployment | refused by `zag-release-unified.py` ("Release downgrade rejected") against the server's 1.0.0 (90010) | our release tooling |
| TrollStore handoff | no check on our side | TrollStore itself (not verified) |
| Zag Loader | source not in this workspace; not inspected or modified | unknown |
| Direct IPA / Xcode / OTA install by iOS | iOS is widely observed to allow a lower `CFBundleVersion` for development- and ad hoc-signed apps with the same bundle ID and team, keeping the data container | iOS (**not verified on a device in this work**) |

App data survives an in-place install only when the bundle identifier and team (and therefore the data container and keychain access group) stay the same. That holds for all in-app routes, which keep the current identifier.

## Options

| Option | Beta 9 users in-app | Beta 8 users in-app | Cost |
|---|---|---|---|
| **A. 1.0.1 (10), then 1.0.1 (11), (12)…** | offered | offered | Marketing version changes once. No client, manifest-format or exception change; passes every existing gate. |
| B. 1.0.0 (10) with a manual reinstall for Beta 9 users | not offered; "up to date" | offered | Beta 9 users must install the IPA by hand. The server and desktop installer reject it without exceptions. The Beta 1 → 2 precedent applies. |
| C. Transitional 1.0.0 (90011) whose updater accepts a later 1.0.0 (10) | offered (90011 only) | offered | Another inflated public build. It needs new client ordering logic with an authenticated migration rule, and two releases. Not recommended. |
| D. Authenticated migration field in the manifest | impossible: Beta 9 rejects unknown keys | — | — |

**Recommendation: A.** It is the only option that gives every existing installation a direct, in-place, data-preserving update. It needs no exception records and no weakening of downgrade, replay or signature checks, and it restores build = beta number from Beta 10 onwards. It needs the owner's approval, because it changes the marketing version, so `Feather.xcconfig` (`FEATHER_PROJECT_VERSION=1.0.0`) is deliberately left unchanged.

## Why 90010 reached production

- 900xx numbers were the local candidate convention (90004 … 90010), recorded in `SOURCE.txt` files.
- Beta 9 was not deployed with `ops/releases/zag-release-unified.py`. That tool derives the tag from the build (`v1.0.0-beta.{build}`), so it could not have published `v1.0.0-beta.9` with build 90010. Beta 9 used one-off scripts (`zag-production-beta9.py`, `finish-beta9.py`, `zag-source-publish-beta9.py`) that pinned the expected identity to `('1.0.0','90010')` and checked consistency against that pin.
- No rule anywhere tied the build to the beta number. The release notes even said "Internal build: 90010."

## Safeguards added

- `ops/releases/zag-public-release-policy.py`: offline gate covering build = beta number, no internal candidate numbers (≥ 1000), the IPA's Info.plist, the manifest ↔ IPA match, public file naming, release notes, strictly increasing sequence, renewal vs binary replacement, ordering under the installed-app rule, and the website registry, official source and GitHub release. It lists which published Betas will be offered the release.
- `ops/releases/zag-release-exceptions.json`: owner-approved exceptions, each bound to one artifact's SHA-256. It contains only the historical Beta 9 record, which authorises nothing new.
- `zag-release-unified.py` now runs the gate, and also refuses a release that the current one would not offer in the app.
- Tests: `ops/releases/test-public-release-policy.py` (17, including the real Beta 9 artifact, which the gate rejects twice). The matrix above is in `scripts/test-zag-release-order-matrix.sh`.
