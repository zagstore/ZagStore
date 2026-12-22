# Untracked binary dependencies

The Release build links several prebuilt binaries that git ignores. `docs/BINARY-DEPENDENCIES.sha256` lists every file, with its SHA-256 checksum, relative to the repository root.

| Item | Used for | Rebuild from source |
|---|---|---|
| `IDeviceKitten/swift/IDevice.xcframework`, plus `idevice.h` in `swift/include`, `cpp/include` and `ffi` | the IDevice Swift package (device pairing and installation) | `just xcframework` in `IDeviceKitten` (Rust toolchain) |
| `RPPairingCore/ZagRPPairingCore.xcframework`, `RPPairingCore/build/` | `libzag_rppairing_core.a` (remote pairing) | `RPPairingCore/build-rust.sh` |
| `AppleAuthCore/zag-apple-bridge/target/aarch64-apple-ios/release/libzag_apple_bridge.a` | Apple ID signing bridge (`OTHER_LDFLAGS`) | `IPHONEOS_DEPLOYMENT_TARGET=16.4 cargo build --release --target aarch64-apple-ios` in `AppleAuthCore/zag-apple-bridge` |

Rebuilt Rust libraries differ from the archived ones only in symbol hashes.

## Archive

`~/Documents/ZagRecovery/binary-deps/build83-reconstructed/` holds:

- `zag-binary-deps.tar.gz` (sha256 `9bc76f5edca6e82bde97fe9b159227395cd4109b7a7b7fb623b2e44ac1e83c3e`);
- `SHA256SUMS`;
- a copy of the manifest.

## Restore a fresh clone

```sh
git clone -b feature/runtime-security-boundary ~/Documents/ZagRecovery/repo-bundles/<stamp>/parent.bundle ZagContainers-RuntimeSecurity
# then initialise the submodules from their bundles (see docs/RECOVERY-BUILD83.md)
scripts/zag-binary-deps.sh restore ~/Documents/ZagRecovery/binary-deps/build83-reconstructed
```

`restore` checks the archive checksum, extracts the archive and then verifies every file. Run `scripts/zag-binary-deps.sh verify` at any time to confirm the tree's copies. If a dependency is deliberately rebuilt, archive it to a new directory with `scripts/zag-binary-deps.sh archive DIR`. That also regenerates the manifest, so commit the manifest afterwards.
