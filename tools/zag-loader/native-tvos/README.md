# zag-tvos — native Apple TV transport (Phase 2)

A self-contained Rust module and CLI for Apple TV discovery, explicit PIN
pairing, authenticated inspection and, in development builds only, gated
installation of a validated, signed tvOS IPA. It never removes or replaces
apps, and it is not wired into the Zag Loader GUI. The USB helper's
iPhone/iPad eligibility checks are unchanged. tvOS provisioning and signing
live in `../tvos_signing.py`.

| Step | Service / API |
| --- | --- |
| Discovery | System Bonjour (`dns_sd`): `_remotepairing-manual-pairing._tcp` and `_remotepairing._tcp` |
| Pairing | Handshake, a pair-verify attempt with the new host identity (it must fail), `pairVerifyFailed`, then host-initiated SRP pair-setup with the PIN shown on the TV. This is the order both reference clients use; tvOS closes the connection when pair-setup comes first. |
| Reconnect | Pair-verify over `_remotepairing._tcp`, with both sides' Ed25519 identities checked |
| Tunnel | `createListener`, then TLS-PSK CDTunnel and the userspace TCP stack (IDeviceKit-Zag `zag-tvos-security`, submodule `deps/IDeviceKit-Zag`) |
| Read | RSD properties (`OSVersion`, `HWModel`, `UniqueDeviceID`, …) and the Installation Proxy `Lookup` |
| Install (dev) | AFC upload to `PublicStaging`, Installation Proxy `Install`, then `Lookup` |

## Commands

```sh
zag-tvos discover                    # Apple TVs offering PIN pairing
zag-tvos pair --target AppleTV4K2021 # asks for the on-screen PIN (echo off)
zag-tvos inspect                     # reconnect, RSD, device info, app inventory
zag-tvos list                        # saved pairings (no secrets)
zag-tvos capabilities                # whether this build can install
zag-tvos keychain-migrate --device ID  # opt-in: move a pairing's secrets to the login Keychain
zag-tvos install --device ID --udid UDID --ipa signed.ipa --sha256 HEX  # native-install-dev builds only
```

Options:
- `--store DIR`: the pairing directory. The default is `~/Library/Application Support/app.zagstore.desktop-installer/tvos-pairings`.
- `--seconds N`: the Bonjour browse window, 1 to 30 seconds.
- `--device ID|NAME`: selects a saved pairing for `inspect`.
- `--replace`: allows pairing a device that already has a saved pairing.
- `--keychain`: needed to read a pairing after `keychain-migrate`.

Each command prints one JSON report (`zag-tvos-diagnostics/1`) with per-stage
results and a stable error `code`.

Transport failures are split into:
- `peer_closed`: EOF;
- `connection_reset`;
- `timeout`;
- `malformed_frame`: not an RPPairing frame;
- `malformed_response`: a valid frame with unexpected content.

`pair` and `inspect` also include `wire`, the control-connection frames with envelope metadata only:
- direction, byte length, sequence number and `originatedBy`;
- the message key path, the pairing kind, `startNewSession` and the TLV state;
- socket outcomes.

Payloads, PINs, keys, proofs, identifiers and the host name are never recorded. The exit status is 0 on success, 1 on failure and 2 on bad usage.

## Security properties

- **Target binding:**
  - A pairing target must match exactly one manual-pairing advertisement, by instance, `name` or `identifier`.
  - That advertisement's `model` must be `AppleTV<n>,<n>`.
  - Duplicate answers across interfaces are merged; conflicting ones are reported as ambiguous.
  - On reconnect, the tunnel service is selected only by an `authTag` that validates with the stored device altIRK.
- **Peer authentication:**
  - Pair-setup verifies the SRP server proof and the device's M6 signature, then stores the device's identifier, long-term key and altIRK.
  - Pair-verify decrypts M2 and verifies the device's signature against that key before sending the host proof.
  - RSD must then report `DeviceClass` `AppleTV` and the paired UDID.
- **Tunnel (IDeviceKit-Zag fork):** the server's TLS Finished must follow a ChangeCipherSpec and verify; CBC padding and MACs are checked in constant time without panics; device plists over 32 MiB are refused before allocation; no pairing material is logged even at debug level. `tests/tls_psk_openssl.rs` checks interoperability with OpenSSL 3 `s_server` and rejects a wrong PSK.
- **RSD identity:** `DeviceClass` `AppleTV`, an `AppleTV<n>,<n>` product and a well-formed `UniqueDeviceID` equal to the paired one are all mandatory.
- **Pairing refusals:** authentication (`pairing_rejected`, `pin_rejected`, `not_paired_on_device`), `device_backoff` (with its retry delay), `device_max_tries`, `device_unavailable`, `device_busy` and `device_error` are distinct. Only an authentication refusal counts as the expected pair-verify decline before pair-setup.
- **Discovery:** reconnects stop browsing as soon as an advertisement's `authTag` validates. Endpoints that pass pair-verify and the RSD check are cached for 6 hours (`<id>.endpoint`, `0600`); a cached endpoint that fails for any reason is dropped and the device rediscovered, never re-paired.
- **No silent re-pairing:** a failed reconnect returns `not_paired_on_device` or `peer_identity_mismatch`. Pairing happens only via `pair`, and existing records are replaced only with `--replace`.
- **Storage:**
  - One JSON record per device, holding a fresh host identity for that device.
  - The directory must be owner-only (`0700`) and records `0600`.
  - Writes are atomic: an `O_EXCL` temporary file, fsync, rename, then a directory fsync.
  - Symlinked records are not followed. Wrong owner or mode is refused.
  - Records from other tools are never read.
  - Optional Keychain vault (`keychain-migrate`): secrets move to a non-synchronising login-Keychain item bound to the record id and host key, and the file keeps only public identity (`zag-tvos-pairing/2`). The vault write is read back before the file is rewritten; a failure leaves the file record untouched. The `SecretVault` trait lets an iOS build supply its own backend.
- **Logging:**
  - PINs come from secure terminal entry or the GUI stdin pipe, never from arguments, and are never printed.
  - The fork no longer logs pairing files, decrypted TLVs, SRP proofs or plist values, and this crate still installs no `tracing` subscriber. A test enforces it.

## Development installation

Built only with `--features native-install-dev`. `install` requires:
- `--udid` equal to the saved pairing's UDID and to the UDID RSD reports over the authenticated tunnel;
- `--sha256` equal to the IPA's digest; the same in-memory bytes are validated and uploaded;
- an independent check of the signed IPA (`src/ipa.rs`): tvOS-only platforms and device family, every Mach-O a signed tvOS arm64 build, `MinimumOSVersion` no newer than the Apple TV, an embedded tvOS profile for this UDID and App ID that has not expired, only supported direct application extensions;
- fresh installation, or an explicitly authorized in-place reinstall/update of the exact mapped imported bundle, with inventory rechecked before writing; downgrades are refused;
- explicit operator confirmation via the terminal or GUI pipe.

The Installation Proxy inventory must then show the bundle with the expected build. `fixture/build.sh` builds the unsigned, original test app (`app.zagstore.tvos.fixture`, renamed to `app.zagstore.tvos.<TEAM>.fixture` when signed); Xcode's tvOS SDK is a build-time tool only.

## Tests

```sh
cargo test --offline --manifest-path tools/zag-loader/native-tvos/Cargo.toml --features native-install-dev
```

The OpenSSL interoperability test needs OpenSSL 3 (`ZAG_OPENSSL_PREFIX`, or Homebrew's `openssl@3`). Set `ZAG_TVOS_FIXTURE_IPA` to a `fixture/build.sh` output to parse a real archive as well.

A simulated Apple TV (`src/pairing/mock.rs`) exercises PIN pairing and reconnection. Like tvOS, it drops the connection on pair-setup without a declined pair-verify, and on bad envelope sequence numbers or `originatedBy`. It also covers:
- wrong PINs and non-Apple TV identities;
- forged or missing signatures, impostor keys and wrong identifiers;
- revoked pairings, malformed frames and responses, and silent peers (timeouts).
