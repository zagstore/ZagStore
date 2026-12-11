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
