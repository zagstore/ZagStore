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

## Native on-device pairing (v0.3.0)

The probe no longer requires an imported record on iOS 17+. It embeds Zag
Store's **unmodified** device core (`RPPairingCore/rust-core`, compiled in via
`build.rs` as `zagcore`) and reuses its native pairing engine
(`zag_rppairing_start_scoped`) and authenticated RemotePairing probe
(`zag_gate2_probe`) rather than reimplementing either.

**Pairing needs no VPN.** The engine binds listeners on loopback (`lo0`),
advertises `_remotepairing-pairable-host._tcp` on `lo0` only (the exact
`DNSServiceRegister` the Stable app uses), and **the device connects in**; the
app is the pairing host and shows the code at callback 4. No outbound device
connection and no tunnel are involved in pair-setup. Credentials are written
to this app's container (`rppairing.plist`), excluded from backup, and used by
nothing else.

**The authenticated session is where a tunnel may be required.** After
pairing, *Run Authenticated RemotePairing Probe* resolves the device's own
`_remotepairing._tcp` port and runs `zag_gate2_probe` outbound against it —
first over loopback (self-contained), then, if a `10.7.x.x` tunnel is present,
against `10.7.0.1`. This is the step our 4 Nov evidence showed the device
resetting at pair-verify over loopback (os error 54). The probe reports which
candidate reaches which gate2 step (101–113; 103 = pair-verify, 113 = PASS).

So the dependency is explicit: **pair-setup is self-contained; the outbound
session is not, on modern iOS.** Pair first with no VPN, then run the
authenticated probe once with a tunnel and once without to localise the wall.

Credentials created on-device do **not** unpair or alter Stable Zag Store:
this app has its own container and its own pairing record. *Delete Native
Credentials* removes only this app's copy. Trust shown in Settings is removed
there, as usual.
