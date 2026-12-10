# Source provenance

This page records which source each published Zag Store build was made from. Each release's complete corresponding source is public, including every submodule.

## 1.0.1 (build 10), Stable

| | |
| --- | --- |
| Release | [`v1.0.1`](https://github.com/zagstore/ZagStore/releases/tag/v1.0.1), published 10 December 2026 |
| Unsigned IPA | [`ZagStore-1.0.1.ipa`](https://github.com/zagstore/zag-store-releases/releases/download/v1.0.1/ZagStore-1.0.1.ipa) ([SHA-256 file](https://github.com/zagstore/zag-store-releases/releases/download/v1.0.1/ZagStore-1.0.1.ipa.sha256)) |
| IPA SHA-256 | `176fcb11dcd43401a03d9b0bbd8d3d1be7c2260767f8e66894d7944ee5e86311` |
| Executable UUID | `58A5CEE1-5986-39CE-9251-7607D2383B19` |
| App source | `1467628b19f95da91bfe92e7b2930543d2338712` (tag `v1.0.1`) |
| Source fingerprint | `10868844f081` |
| `Zsign` | [zagorskey/Zsign-Zag](https://github.com/zagorskey/Zsign-Zag) `b1fe76fd813b1f6293f83f772f0d4072a090800c` |
| `IDeviceKitten` | [zagorskey/IDeviceKit-Zag](https://github.com/zagorskey/IDeviceKit-Zag) `8a4d227094f522717465550800e461f9edbecb7a` |
| Built with | `scripts/zag-build-release-candidate.sh`: Xcode 26.5 (17F42), Release configuration, `CURRENT_PROJECT_VERSION=10`, `ZAG_BYOC_HANDOFF`, unsigned |
| Signed metadata | `releases/v2/stable.json` sequence 1 and `releases/v2/beta.json` sequence 18 in [zag-store-releases](https://github.com/zagstore/zag-store-releases), both naming this IPA |

The build was made from a working tree without Git. Its identity is the **source fingerprint**: the first 12 hex digits of the SHA-256 of the sorted `shasum -a 256` listing of every file under `Feather`, `AltSourceKit/Sources` and `NimbleKit/Sources`, plus `Feather.xcodeproj/project.pbxproj` and `Feather.xcconfig` (excluding `.DS_Store` and `xcuserdata`). To check it:

```bash
git clone https://github.com/zagstore/ZagStore.git && cd ZagStore && git checkout v1.0.1
find Feather AltSourceKit/Sources NimbleKit/Sources Feather.xcodeproj/project.pbxproj Feather.xcconfig \
  -type f ! -name '.DS_Store' ! -path '*/xcuserdata/*' -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-12
# 10868844f081
```

Earlier 1.0.1 candidates built the same morning have different fingerprints and were not published. Release-tooling changes made after the build (stable and beta channel support, and a passphrase-protected signing key in `scripts/zag-sign-metadata-v2.py`) are separate later commits; they are not part of the application and don't change the fingerprint.

## 1.0.0 Beta 9 (build 90010)

| | |
| --- | --- |
| Release | [`v1.0.0-beta.9`](https://github.com/zagstore/ZagStore/releases/tag/v1.0.0-beta.9) |
| IPA SHA-256 | `9aaeeb863420b56902b6fc6b1e4265b8cf479f15fc8e74bc027ad9219081f4f1` |
| App source | `a8957436b341de763eceb5c137beb314f8e6d879` (original build revision `de4747d66a437a1a92fc0fc23da0816b609aec61`) |
| `Zsign` / `IDeviceKitten` | `b1fe76fd813b1f6293f83f772f0d4072a090800c` / `8a4d227094f522717465550800e461f9edbecb7a` |

## 1.0.0 Beta 8 (build 8)

| | |
| --- | --- |
| Release | [`v1.0.0-beta.8`](https://github.com/zagstore/ZagStore/releases/tag/v1.0.0-beta.8) |
| IPA SHA-256 | `24043e15b88885c5ad518a2e46c4af9e1e07fd8ea7fb6ea1ab84527031ed7cfd` |
| App source | `35ad77019138b96034d40c5a5e11e02aab9eacab` (original build revision `f0db5770d01cd88fb4b57501b2fc29accf63edd5`) |
| `Zsign` / `IDeviceKitten` | `b1fe76fd813b1f6293f83f772f0d4072a090800c` / `8a4d227094f522717465550800e461f9edbecb7a` |

## 1.0.0 Beta 2 (build 2)

| | |
| --- | --- |
| Release | [`v1.0.0-beta.2`](https://github.com/zagstore/zag-store/releases/tag/v1.0.0-beta.2) |
| Unsigned IPA | [`ZagStore-1.0.0-unsigned.ipa`](https://github.com/zagorskey/zag-store-releases/releases/download/v1.0.0-beta.2/ZagStore-1.0.0-unsigned.ipa) |
| IPA SHA-256 | `5bb93c02230a97f3b4eb2c22e4f98ba15f4c5cf71602c2035de139ed81193cd6` |
| App source | `a2a2475a1d63706423fa2f5442e4de2cfe1811ec`, merged into `main` by `afb85da912f81aca128239063debb87668c6be90` |
| `Zsign` | [zagorskey/Zsign-Zag](https://github.com/zagorskey/Zsign-Zag) `ab5791658466abc5ebf43fa329dec308acecb922` (tag `zag-1.0.0-beta.2`) |
| `IDeviceKitten` | [zagorskey/IDeviceKit-Zag](https://github.com/zagorskey/IDeviceKit-Zag) `47476ac2a220d30fe89c8b12992197d0aaf7d61d` |
| Rust `idevice` crate | [zagorskey/IDeviceKit-Zag](https://github.com/zagorskey/IDeviceKit-Zag) `191f36cae9b08b21b6610452fb1771880b4eae45` |

### Why the commit hashes differ from the build

The IPA was built from commit `293def6f` in Zag Store's earlier private repository. When the project moved to this public repository, that repository's history was rewritten once to remove personal data: a real device identifier used as a test value, and a personal email address in commit metadata. Rewriting history changes commit hashes, so:

- `293def6f` (private) corresponds to `a2a2475a` (here). Their trees differ in one test file only: `scripts/ZagDeviceLinkTests.swift` uses the synthetic identifier `00008130-0001A2B3C4D5E6F7` in place of the real one. That file isn't compiled into the app.
- Zag Store's private Zsign fork at `fc414a4` corresponds to `ab579165` in Zsign-Zag. Both have the same source tree, `d2d1add935828466d69ae10c59a0a8433218cb7c`. Zsign-Zag holds upstream Zsign-Package history up to `6ffe703` and one commit with Zag Store's changes.
- Upstream Feather history, before Zag Store, kept its original hashes.

Later commits on `main` change only documentation and the Zsign submodule's repository and pin, whose source tree is identical. The app source is unchanged.

## Licences

Zag Store is licensed under the GNU General Public License v3.0 ([LICENSE](../LICENSE)). Zsign-Zag keeps its upstream licence files unchanged: Zsign's MIT licence (`LICENSE`) and the Apache License 2.0 that covers the LiveContainer code it carries (`LICENSE_LC`). Components and their licences are listed in [ACKNOWLEDGEMENTS.md](../ACKNOWLEDGEMENTS.md).
