# Modern pairing handoff — development spike

Baselines: Loader 1.1.1 source `09d0d90961113a6e0f152e7d275e9b16bcfdcf1e`; approved Store Beta 9 source `a8957436b341de763eceb5c137beb314f8e6d879`. These histories diverge; do not merge wholesale or modify release tags.

The standalone probe pins the same IDeviceKit-Zag revision as the Beta 9 RemotePairing core. It is not part of the packaged loader. No existing dependency or build setting is changed. It requires an explicitly selected, USB-connected, already trusted iPhone or iPad; verifies the live device identity; opens the USB RemotePairing service and checks its initial control-channel response. It does not create, verify, replace, export or delete any RemotePairing credentials. No raw response or pairing material is printed.

Run from this directory on macOS with Rust installed:

    cargo test
    cargo build --release
    ./target/release/zag-modern-pairing-probe <UDID>

A positive result establishes availability of the control channel, not successful creation, file compatibility, VPN reachability or app installation. A failure is not proof that the OS lacks RemotePairing support.

## Release gates

1. Confirm the probe on iPadOS 26.7.3. Next implement explicit, consented creation of a unique dedicated RemotePairing identity and verify it on a fresh authenticated session. Never use the host's existing credentials as the app's new identity or overwrite a working record. No raw keys in diagnostics.
2. Inspect Store's pinned parser and identity storage. Verify format, host identity, device binding, key correspondence and live authentication before committing replacement; rollback on failure. Keep the existing iOS 16 Lockdown handoff unchanged until regression tests pass. Separate OS transport selection from pairing-creation capability. Treat iOS 17.0–17.3 and later OS boundaries as hypotheses requiring device or upstream evidence.
3. Extend the authenticated, encrypted handoff and typed protocol, preserving old clients. No cross-device handoff, ambiguous mixed records, silent fallback to pairing creation, or unverified activation. No signing certificate changes.
4. Unified Manage Pairing File button above Manage Certificates; same manager via selected device context menu. Consolidate existing Prepare, Import, Validate, Export and Repair actions; retire the iOS 16 banner only after functional parity. Support existing installations without reinstall where verified and explicitly authorised.
5. Refraction dialogs for all app-owned confirmations, results, error and privacy surfaces; consistent enabled hand cursor and keyboard navigation. Keep OS-controlled security prompts and file panels native.
6. Visible shortcut hints and menu commands from one command registry; preserve existing shortcuts and disabled-state guards. No destructive shortcut confirmation.
7. Localisation: bundled English, German, French, Spanish, Bulgarian, Italian; flag next to Loader title, variant submenus via BCP 47 tags; persist choice with System Default. Independently versioned data-only translation packs with English fallback, typed placeholders, plural handling, bounded inputs, signed manifests, rollback protection and safe atomic installation. Credit contributors by approved display name/link; do not invent attributions. Community updates via reviewed PRs and validation tooling. Separate native menu handling from dynamic application text.
8. No release until real-device, regression, packaging and localised layout testing. Target Loader 1.2.0 and Store Beta 10.

The probe has not yet been compiled or exercised on physical hardware at the time of this commit.

## Dedicated identity creation test (explicit write)

The capability probe passed on iPad11,6, iPadOS 26.7.3 (USB trust, identity and control channel). The new standalone binary is a separate development-only test. It reserves a new mode-0600 file in a private directory, creates a uniquely named pairing over the already-trusted USB service, checks peer UDID and model, writes the candidate locally and verifies the saved record in a fresh USB session. This creates an additional pairing on the device; it does not unpair, replace system trust, sign, install or transfer an app. It never guesses an external PIN or automatically retries creation. An interrupted operation can leave a partial file or an additional device-side pairing; do not retry blindly. A saved candidate is sensitive even if verification fails. Never paste its contents or upload it.

    umask 077
    PRIVATE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/zag-rp-test.XXXXXXXX")"
    cargo test
    cargo build --release --bin zag-modern-pairing-create
    ./target/release/zag-modern-pairing-create --create <UDID> "$PRIVATE_DIR/pairing.plist"

The creation test is not packaged, compiled or hardware-verified at commit time. USB pair-verify does not prove local VPN tunnel compatibility. The version floor is a test policy, not a claim of exhaustive device support.
