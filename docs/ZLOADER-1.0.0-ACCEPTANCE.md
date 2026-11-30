# zLoader 1.0.0 (build 1) — release acceptance

Scope: macOS 13 or later, iPhone and iPad only. No Apple TV, tvOS install,
or tvOS pairing support in 1.0.0. No onboarding panel. Default language:
English; additional translations and artwork for apps without a local IPA
preview are follow-up work. Device artwork and optional cached imported IPA
artwork do not require network lookups.

## Reproducible candidate

Run `bash tools/zag-installer/build-1.0.0-candidate.sh PRIVATE_PYTHON_STAGE NEW_APP_PATH`
from a clean, reviewed checkout on a native macOS host. Set
`ZAG_PAIRING_HANDOFF_DEV=1` only for controlled pairing acceptance.
The script builds the native helper, runs Rust and Python tests, compiles and
tests the actual pairing encryption helper, packages the app and audits
architecture, minimum deployment target and ad-hoc code signature. These
checks do not validate physical installation, trust, notarization or release
feed distribution. Each architecture must use its own native private runtime.

## Physical acceptance (record results, do not infer success)

- Intel macOS 13+ and Apple Silicon macOS 13+: cold launch, idle CPU,
  window close/reopen, sleep/wake, menu visibility, no repeated redraws.
- iPhone and iPad on supported current OS: USB and trusted Wi-Fi discovery,
  exact target selection, disconnect/reconnect, free Apple ID, 2FA, install,
  upgrade, imported IPA, certificate management, multiple accounts and
  original-owner profile renewal. Verify protected app identities.
- iPhone and iPad on iOS/iPadOS 16.4–16.7.x: use the receiver-enabled Zag
  Store build verified against its independently supplied hash; existing
  manual pairing remains available. Test new dedicated host, preserve Mac
  trust, decline, replace/keep existing pairing, interrupted USB delivery,
  staged versus activated state, LocalDevVPN, self-renewal without the Mac.
- No silent retries of certificate creation, no credentials or pairing
  records in logs, no wrong-device install, no automatic host export.
- Background refresh and notification opt-ins: check per-device and all
  device renewal, original account, expiry notification, cancellation,
  and no unintended operations when disabled.
- Sparkle cold-start check and private test upgrade: signed archive/feed,
  uninterrupted identity, successful restart and rollback plan.
- Incompatible platform and device family IPA: reject before provisioning.
  Apple TV devices remain unsupported; no device writes on discovery.

## Release blockers

Do not publish a public feed or tag from this local script. Pairing integration
remains off by default until physical acceptance. A universal app or
architecture-specific distributions require independent Intel and ARM
runtime/embedded helper verification. Developer ID signing, notarization,
stapling, Gatekeeper checks, signed Sparkle artifacts and an independently
verified release manifest are separate release steps. Do not claim public
readiness from a locally ad-hoc signed candidate.

## Private distribution rehearsal

After the candidate has built successfully, run:

```sh
bash tools/zag-installer/rehearse-1.0.0-distribution.sh VERIFIED_RC_APP NEW_PRIVATE_OUTPUT_DIRECTORY
```

This verifies the existing launch-preview trust configuration, produces and
checks the signed ZIP, notes and appcast, performs tamper rejection tests,
and creates a read-only verified DMG and checksums for the current CPU.
It never changes the source bundle, publishes the feed, or replaces an app.
Optional branded Finder layout remains available separately through
`build-desktop-dmg.sh --private-launch --premium`.
The private archive is not suitable for the shared public feed. Build and
validate on each native architecture independently; do not label an Intel
candidate universal. A public release requires a separate authorized
production configuration and signing/notarization acceptance.
