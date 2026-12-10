# Section 3 audit: transport assumptions in Zag Store

Source: main `8ed0f17a` (identical in these files to the 1.0.1 source
`1467628b`), IDeviceKitten `8a4d2270`. Line numbers are at those revisions.

## 1. How a device operation reaches the device

```
Zag Store (sandboxed app)
  │  TCP to <peer>:49152 (iOS 17+)          TCP to <peer>:62078 (iOS 16)
  ▼                                          ▼
utun (LocalDevVPN NEPacketTunnelProvider: swap IPv4 src <-> dst)
  │  packet re-enters this iPhone's own TCP stack, source = <peer>,
  │  destination = tunnel address (10.7.1.1 default; 10.7.0.0 StosVPN)
  ▼
remotepairingd :49152                       lockdownd :62078
  │ Pair-Verify (saved RP pairing)            │ pairing record + heartbeat
  │ CDTunnel → TLS-PSK tunnel → RSD           │ StartService
  ▼                                          ▼
installation_proxy · AFC · misagent · house_arrest · springboard (icons)
```

From the iOS 17+ path, only **two outer TCP connections** use the peer
address: the control connection to 49152 and the `createListener` tunnel port.
RSD and every service then run inside the TLS-PSK tunnel on addresses the
iPhone assigns (commit `d7e6daaf`, confirmed in `rust-core/src/lib.rs`
lines 732-792 and 2319-2360). The transport therefore affects reachability
of two sockets. It does not affect pairing, signing, ownership or any service
protocol.

## 2. Hard-coded peer addresses (9 literals)

| Location | Use |
|---|---|
| `Feather/RPPairing/ZagRPPairingCore.swift:798, 849, 898, 1061, 1136` | default `deviceIP: "10.7.0.1"` for inventory, icons, profiles, install, uninstall |
| `Feather/Utilities/ZagSelfUpdateCoordinator.swift:1460` | self-update passes `"10.7.0.1"` explicitly |
| `Feather/Views/Library/LibraryView.swift:1579` | uninstall passes `"10.7.0.1"` explicitly |
| `Feather/Utilities/ZagDeviceLink.swift:10` | `peerAddress`, used by `ZagLockdownProbe` (12, 20, 66) and `ZagDeveloperAccountLive` (78) |
| `Feather/Utilities/ZagDeviceTransport.swift:29` | `peerAddress` for the transport decision and legacy error text |

Ports: `ZagDeviceLink.swift:11-15`, `ZagDeviceTransport.swift:30-31` (62078,
49152); `rust-core/src/lib.rs:626` defaults the control port to 49152. A
user-editable control port already exists (`InstallationView`).

**In IDeviceKitten (iOS 16 path, not modified here):**
`Sources/IDeviceSwift/Heartbeat/Heartbeat.swift:50` fixes `ipAddress = "10.7.0.1"`;
`Heartbeat+checks.swift:53` accepts only interfaces whose address starts with
`10.7.`; `Heartbeat+checks.swift:84` binds the socket to that unique interface
with `IP_BOUND_IF` on iOS < 17. Any configurable peer for iOS 16 needs an
approved IDeviceKitten change.

## 3. Interface assumptions and readiness checks

| Location | Assumption |
|---|---|
| `ZagDeviceLink.swift:415-421` `ZagTunnelInterface.isLocalDevTunnel` | VPN ready ⇔ an interface named `utun*` with a `10.7.x.x` address |
| `ZagLocalVPNMonitor.swift` (394 lines) | `NWPathMonitor` + a 3 s probe of `10.7.0.1:49152`; drives the toolbar badge |
| `ZagLockdownProbe.swift:12-102` | TCP probe of `peerAddress:62078` |
| `ZagTransportTrace.swift:137` | diagnostic text "no LocalDevVPN interface (utun with a 10.7.x.x address)" |
| `ZagMobileDataInstallFlow` / `ZagMobileDataInstallCoordinator` | Mobile Data Fix: iOS classifies the tunnel as cellular when Wi-Fi is absent, and services that prohibit cellular refuse the reflected connection, so Mobile Data is switched off through a Shortcut for the duration |
| `rust-core/src/lib.rs` `bind_loopback_listeners`, `is_same_pairing_device` | Zag's own pairing host listens on lo0 only and requires both ends to be loopback. This is **correct and must stay**: it is the protection against off-device pairing, not a transport assumption |

User-facing wording: 67 lines across 21 Swift files name LocalDevVPN
(onboarding, Devices, Installation settings, legacy installation text,
Activity, deep links, error text at `ZagRPPairingCore.swift:2080`).

## 4. Dependency map: what can stay unchanged

| Component | Transport-dependent? | Under a provider-neutral transport |
|---|---|---|
| RP pairing records, Pair-Verify, TLS-PSK, RSD (`rust-core`) | No: only the `device_ip` argument | unchanged; already a parameter on all 9 FFI entry points |
| Legacy lockdown pairing and heartbeat (IDeviceKitten) | **Yes**: fixed `10.7.0.1`, `10.7.` interface filter | needs a configurable host and interface (approved change) |
| Installation proxy install/upgrade, uninstall (`zag_gate4_install`, `zag_gate4_uninstall`) | No | unchanged |
| AFC staging (`PublicStaging`) | No | unchanged |
| misagent profile install and readback (`zag_install_profiles`, `zag_installed_profiles`, lib.rs:1955) → profile-only renewal | No | unchanged |
| Inventory and icons (`zag_installed_apps`, `zag_installed_app_icons`) | No | unchanged |
| house_arrest pairing handoff (`zag_house_arrest_*`), `ZagPairingHandoffReceiver` | No (text only) | unchanged |
| Signing: Zsign, free-account adapter, imported certificates, Anisette | No | unchanged; never touches the network path to the device |
| `ZagBatchCoordinator` (Update All, Refresh All), `ZagSelfUpdateCoordinator`, renewal | Only through the literal at 1460 and readiness | take the endpoint from the transport |
| `ZagRunningInstallation`, shared device queue | No | unchanged |
| `ZagLocalVPNMonitor`, `ZagTunnelInterface`, `ZagLockdownProbe` | **Yes** | become the readiness half of the transport (TRANSPORT-ABSTRACTION.md) |
| Mobile Data Fix | **Yes**, provider-specific | retained for reflectors that iOS classifies as cellular; a provider reports whether it needs it |

## 5. Existing performance instrumentation

`ZagSigningDiagnostics.elapsed` already records:

- full path: "Original IPA lookup and extraction", "Copy app bundle",
  "Full provisioning", "Mach-O signing and signature verification",
  "Full installation verification", "Full signing device inventory and
  profile readback", "Full re-sign device queue wait", "Full signing total";
- free-account install: "Rebuild IPA", "Transfer IPA and reinstall"
  (`ZagFreeAccountRPPairingInstaller.swift:61-63`);
- profile-only: "Installed app inventory", "Scoped developer discovery",
  "Renew and validate profiles", "Shared device queue, profile install and
  readback", "Persist verified expiry", "Profile-only attempt total",
  "Certificate profile-only total";
- batch: "Refresh All wall time".

`ZagPerformanceMetrics` covers UI and self-update stages
(`selfUpdateStage`). Rust callbacks 208/209 give transfer percentage and
staged-and-verified.

Gaps, to fill by measurement and not by rewriting:

- Zsign does not separate resource hashing (CodeResources) from Mach-O
  signing; both sit inside one interval.
- Connection setup (TCP, Pair-Verify, CDTunnel, RSD) is not split from
  transfer inside "Transfer IPA and reinstall".
- Installation processing on the device is not observable. iOS sends no
  progress while Zag Store is in the foreground
  (`docs/validation/update-verified-staging-and-transfer-cadence.md`).

One concrete candidate: `ZagFreeAccountRPPairingInstaller.swift:130` zips the
signed payload with `.DefaultCompression` (deflate) before sending it over a
local reflector, and `installd` then inflates it again. The TrollStore path
(`ZagTrollStoreImportedInstall.swift:50`) already uses `.NoCompression`.
Measure both on a large app before changing anything.
