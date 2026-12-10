# Zag Transport Probe (research only)

A standalone diagnostic app with its own bundle identity
(`app.zagstore.research.transportprobe`). It is not Zag Store, does not
replace it, and cannot read Zag Store's data.

For each local address (127.0.0.1, ::1, the Wi-Fi address and, when a
`10.7.x.x` tunnel exists, the tunnel's own address and the reflected peer
10.7.0.1), it runs the device's own lockdown service through these stages and
reports the first that fails:

`tcp` → `idle` (kept open 2 s with nothing sent?) → `lockdown_query_type` →
`lockdown_get_value` (unauthenticated, version only) → `session` (TLS with the
imported existing pairing) → `identity` (device ID matches the pairing record;
the ID is never shown) → `inventory` (count) → `profiles` (count) →
`afc_connect` → `afc_write` (64-byte temporary file in /PublicStaging) →
`afc_cleanup` (removed, absence verified) → optional `afc_throughput`
(32 MiB temporary file, timed, removed and verified).

It never pairs, unpairs, installs or removes apps or profiles, and never
creates `/PublicStaging`. Reports contain stage names, timings, counts and
redacted error categories, never addresses, device names, identifiers or keys.

Build: `./build.sh` produces an unsigned `build/ZagTransportProbe-unsigned.ipa`
(Rust `idevice` at the same fork revision as `rust-core`, plus `swiftc`; no
Xcode project and no device interaction). Install it with Zag Store on the
target device like any other IPA. Then import the **existing** lockdown
pairing file through the app's Files picker.
