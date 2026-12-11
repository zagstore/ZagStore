# Zag Probe (research only)

A standalone diagnostic app, bundle ID `app.zagstore.research.transportprobe`
(unchanged so upgrades retain the app container). It does not replace Stable.
No app installation, profile installation, system unpairing, or production
changes are performed by the diagnostic.

## Pairing identity correction in 0.3.4

The old Probe passed "Zag Store" to the shared pairing engine. Its dependency
generates UUID v3 identifiers from the host name (DNS namespace), so both apps
advertised the same identifier despite separate private keys. Pairing the old
Probe could invalidate Stable's pairing. A separate container was not enough.

The new host is **Zag Probe**, with identifier
`c1e983e1-d431-396d-8c7b-d986d4aa0b51` (Stable's "Zag Store" identifier is
`d6b55103-f567-3f9d-826f-0d04fb3cfd74`). Credentials and the host IRK are stored
under a separate `zag-probe-identity-v1` directory. Old Probe records remain
untouched but are never read or reused. The app validates the new pairing
record's identifier before running authenticated tests. Re-pair Stable normally
if the previous Probe already displaced its trust; no automatic trust removal
is performed. Coexistence of the new identities still needs physical validation.

## iOS 16 legacy lockdown

Import the existing trusted lockdown pairing file using the Files picker.
Use Wi-Fi on, mobile data off, VPN off. Run Stage Probe with the speed test off
and the temporary staging test on (or off for read-only diagnostics).
The probe measures TCP, idle survival, QueryType, public version GetValue,
authenticated StartSession, device identity, app inventory, profile readback
and AFC. Optional temporary staging writes are removed and checked.
This path does not create or revoke a pairing record. Copy Full Report.
A second run with the VPN enabled is a positive control if necessary.

## iOS 17+ RemotePairing

Native pairing on the phone has been physically demonstrated without a VPN.
In Developer Mode settings choose Pair with Zag Probe, not Zag Store. Once
paired, the authenticated probe uses the saved credentials across local
IPv4/IPv6 and scoped interface endpoints; the optional LocalDevVPN peer is
a control. Stage 114 marks initial handshake completion; 104 marks actual
credential validation; 113 marks temporary staging cleanup.

On iOS 27.3, Probe 0.3.3 connected over all five tested self-addresses, but
the initial handshake reset before any response; the earlier VPN control
passed all stages. This does not prove all possible transports impossible.

The inbound PairableHost implementation only implements the handshake and
PIN-authorised pair-setup; it is not an implemented RSD transport. Do not
assume it can be repurposed as one. CoreDeviceProxy is a separate lockdown
service route, not a proven VPN-free path.

Build: `bash tests/check-endpoints.sh` then `zsh build.sh`.
The build writes `build/ZagTransportProbe-unsigned.ipa`. No device interaction
or signing occurs during build. Reports may include device names and local
network addresses; review before sharing. Never share pairing files or PINs.


## Optional integrated VPN experiment (0.3.5)

The ordinary build remains 0.3.4, with no extension. The opt-in build
(`ZAG_PROBE_TUNNEL=1 zsh build.sh`) writes to build-tunnel and adds a
small native packet-tunnel provider. It uses only a /32 route to 10.7.0.1,
no default route, DNS, remote server, or automatic VPN activation.
The UI only manages its own configuration. Existing Probe pairing storage
is unchanged.

Run host regression tests first:
```sh
bash tests/check-endpoints.sh
bash tests/check-tunnel.sh
```

Before signing, use the exact two explicit, device-specific provisioning
profiles for app.zagstore.research.transportprobe and its .Tunnel extension.
Both must grant packet-tunnel-provider. The preflight verifies the CMS
chain against a supplied trusted Apple CA bundle and checks the profile
relationship. It intentionally rejects a reused single-profile identity:
```sh
python3 tunnel/preflight.py APP.mobileprovision EXT.mobileprovision --apple-ca-file APPLE-CA.pem
```
This is not a signing tool. Use standard Xcode signing with authorised
profiles for the two targets. Do not sign the Probe using Stable's explicit
bundle ID, duplicate mismatched provisioning profiles or copy third-party
entitlements. An installed FlareStore accepting a different arrangement
does not prove normal provisioning is available for the Probe.
The optional build is unsigned, not ready for device installation until
signing requirements are satisfied. No production code or signer changes.

## VPN compatibility matrix (0.3.6, build 9)

Baseline remains the 0.3.5 route and fixed 1500 MTU. The new UI can explicitly
exclude the default IPv4 route and independently leave MTU to iOS. The
peer /32, fixed interface address, packet filter and pairing code are unchanged.
Stop the VPN before changing either setting. Start applies the selection;
Refresh VPN status reloads the saved configuration. Read VPN counters obtains
an aggregate snapshot via the provider session; no packet payloads, addresses,
credentials or network identifiers are collected. Reflected means prepared
for reinjection, not proof of delivery; rejected writes counts failed batches.

Once properly provisioned, use the same existing Probe pairing and Wi-Fi
throughout. Run the baseline first, then change only default exclusion, then
return to baseline routing and change only MTU. Test both changes together
only if needed. Capture the active settings, authenticated probe's last stage,
and counter snapshot for each trial. Stop if the baseline passes all stages.
A green VPN status or successful TLS-PSK alone is not proof of RSD access.

Reference: the publicly available LocalDevVPN provider uses explicit default
exclusion and does not force an MTU (reviewed upstream commit
7b4ebe74c42ec05a02f91b44c62c42b1cfd9240d). These are standard NetworkExtension
settings; no upstream packet-processing code is imported. This experiment
does not change the profile preflight, grant entitlements, or resolve
provisioning. No production deployment.

## Physical validation — 11 December 2026

Probe 0.3.6 build 9 at 7caefdc713eacf826f5d10b7ea46f7dae14c8f35
was installed by the tester on iOS 27.3 (24C65). With its own VPN configured
as Exclude default / MTU 1500, the authenticated probe reached stages
104–113: credential verification, TLS-PSK, 76 RSD services, app inventory,
AFC, and temporary staging write/read/delete. The tester then confirmed an
actual app installation in existing Zag Store using the Probe VPN.
Baseline initially failed at port 62504; the successful trial used 49152.
Route exclusion is therefore the selected reference, not a proven sole cause.
The provider diagnostic snapshot was unavailable even on the successful trial;
the precise reason and exact installed signature/profile arrangement have not
been established. No repeat pairing or change to the working provider is needed.
FlareStore reached TLS-PSK but timed out at RSD in one control trial;
LocalDevVPN reached all stages. These are single-device results, not claims of
universal compatibility or free-account entitlement availability.
