# Zag Containers (Phase 1: runtime foundation)

This is the development host for running compatible iOS apps ("guests") inside a single installed
host app. A guest does not take an app slot of its own.

## Layout

| Path | What |
| --- | --- |
| `LiveContainer/` | Upstream [LiveContainer](https://github.com/LiveContainer/LiveContainer), pinned submodule (5c4900e1, 2026-12-11). AGPL-3.0, unmodified in git. This is the execution engine. |
| `patches/` | Zag changes applied over the pinned upstream (`apply.sh`, idempotent). `0001` adds a pre-signed guest mode: JIT-less execution without the host holding a certificate. |
| `Tools/patcher/` | `zcpatch`: LiveContainer's own `LCMachOUtils.m`, built unmodified for the Mac (a shim header replaces the runtime-only parts). |
| `Tools/zag-containers.py` | `prepare` (safe import, validation, patch, metadata, signing), `push`, `launch`. |
| `TestGuest/` | Guest Probe: a real SwiftUI guest. It records launches in UserDefaults and in a Documents file, and reports any signing material it can see. |

## Security model (what is and is not claimed)

- **Shared sandbox:** guests run inside the host process and share the host's iOS sandbox,
  entitlements and keychain access group. Separation between guests is by data folder only. There is
  no iOS-level sandbox per guest.
- **No signing material in the host:** a guest is therefore treated as if it can read anything the
  host can. For that reason the host holds no certificate, private key, Apple ID session or pairing
  record. Guests are signed outside the host by the team that signed the host; dyld enforces the
  signature and the team.
- **Integration direction:** Zag Store keeps its identities in its own app and sandbox. It prepares
  and signs guests and hands them to the Containers host through a shared container. It never runs
  guest code itself.

## Licensing

- **Upstream licences:** LiveContainer and Helix are both AGPL-3.0, and Zag Store is GPL-3.0.
  Section 13 of each licence permits combining them.
- **The host:** it is a separate app, a LiveContainer derivative, distributed under AGPL-3.0 with
  full corresponding source, including `patches/`. Upstream copyright and attribution are kept, in
  the submodule's own `LICENSE`.
- **Zag Store:** it remains GPL-3.0.
- **Helix:** used as a design reference only. No Helix code is included.

## Phase 1 status

Done:
- the import, validation, patching and signing pipeline, with tests
  (`Tools/test-zag-containers-prepare.sh`);
- the test guest;
- the host compiles for iOS (Xcode 26.5) with the Zag patch.

Pending:
- installing the host on a device needs a provisioning profile for a development team;
- end-to-end launch and persistence on a device.
