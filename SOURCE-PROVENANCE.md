# Source provenance: Zag Store 1.0.0 Beta 8 (certificate compatibility)

> Historical record of the Beta 8 candidate, kept as written. Beta 8 has since been published. Provenance for every published release, including 1.0.1, is in [docs/SOURCE-PROVENANCE.md](docs/SOURCE-PROVENANCE.md).

Local candidate only. Nothing on this branch has been pushed, published,
deployed or merged.

## Baseline: Beta 7 (Build 7)

| | |
|---|---|
| App commit | `7926b2049f007246ae29dfb2c64279ee550d8d11` (`release/beta7-build7`, "Today's Picks: apply the card pill fill…") |
| Zsign | `2174a554ea8f16f8d1cf1133887bd13d8558ca93` |
| IDeviceKitten | `67739e9017ef869315e20a2db0647b39ac61bfd4` |
| Built with | `make iphoneos ZAG_BUILD_NUMBER=7 ZAG_BYOC_HANDOFF=yes`, Xcode 26.5 (17F42), iOS SDK 26.5 |
| Executable UUID | `9B4FA549-3DF5-35FB-A108-CD87FA7B5C59` |
| Published IPA | `ZagStore-1.0.0-beta.7.ipa`, SHA-256 `ddaf56a8f0277154c352a200df1a61336590e7014668fb5ea13d4378bfd9b1b0` |

The Beta 7 commit, the build output directory
(`ZagStore-BYOC-Handover/native/output/beta7-build7.cdsKa02f`) and the
published IPA are unchanged. This branch starts from the same commit.

### Secrets audit (before any Beta 8 change)

gitleaks 8.30.1, redacted output:

- the 30 commits from the last public commit `6d44e013` to `7926b204`: no findings;
- the unpublished IDeviceKitten commit: no findings;
- the whole working tree: six generic-pattern matches, all in files already
  public at `6d44e013` (or in the IDeviceKitten submodule's upstream code), and
  all variable names or test fixtures (`let key: P256…PrivateKey`, placeholder
  tokens in tests), not credentials.

The only certificate in the tree is Apple's public root
(`AppleAuthCore/zag-isideload/src/assets/apple_root.cer`). The two development
team identifiers in `project.pbxproj` were already public. The 40-hex strings
in the Beta 7 diff are Git commit IDs. No signing credential, password,
private key, token or device identifier is added by this branch: every
certificate used in its tests is synthetic and generated at test time.

## Beta 8 changes

| Component | Source |
|---|---|
| App | this branch, `beta8/certificate-compatibility`, from `7926b204` |
| Zsign | `74225793b81d1d27cb01ec4890bd44ab45ebffe0` (`zag-pkcs12-compatibility`, parent `2174a554`; not pushed) |
| IDeviceKitten | unchanged, `67739e90` |
| OpenSSL (Swift package) | krzyzanowskim/OpenSSL 3.6.5000, revision `0a6149bff4fb00921ce0ec1811f726b166638095`, now pinned identically in `Feather.xcodeproj` and `Feather.xcworkspace` (`Package.resolved`) |

PR #70 (`fix/pkcs12-provider-compatibility`) is not merged. Only these parts were
ported, by patch, and then reworked: the failed-save rollback in
`Storage+Certificate.swift` and `CertificateFileHandler.swift`, and the
recoverable-failure UI in `CertificatesAddView.swift` (Retry Validation, no
autocapitalisation, dismissal on success). Its provider loading was replaced by
`zag::ensureOpenSSLProviders()` in Zsign.

## Native artifacts

The Rust and C libraries are built from sources this branch does not change.
They were copied from the Beta 7 build checkout (`ZagStore-Build7/source`):

| Artifact | SHA-256 |
|---|---|
| `RPPairingCore/build/device/libzag_rppairing_core.a` | `ce8836355c1699665a4f05a39aba35688f5d7211c7af7cd381befd5150d3b345` |
| `AppleAuthCore/zag-apple-bridge/target/aarch64-apple-ios/release/libzag_apple_bridge.a` | `bde3b5dab1f434e0f948f89f6c1886ade2e1329b72ba32e4c0624501c116595c` |
| `IDeviceKitten/swift/IDevice.xcframework/ios-arm64/libidevice_ffi.a` | `0f928ff9b83f0acb5eba3b5c39e88e51c1c45d176fa5b4a321fd865956749f4c` |

`make iphoneos` still runs Cargo on the Apple bridge (`--locked`), which
verifies or rebuilds it from source.

## Build

```
make clean
make iphoneos ZAG_BUILD_NUMBER=8 ZAG_BYOC_HANDOFF=yes
```

`scripts/zag-build-beta8-candidate.sh` runs this and checks the result. A
build with `-DZAG_PKCS12_DIAGNOSTICS` is a test harness
(`scripts/zag-build-pkcs12-device-harness.sh`) and is never released.
