# Zag Loader 1.2.3 (8) for Windows: release candidate record (R4)

**Not published.** Publication, update-feed signing and the website need
explicit approval.

| | |
|---|---|
| Source | ZagStore-CI `candidate/loader-auth-064-windows`, R4 code `6ee72d74`, built at `83552807` |
| CI | run 51445851925, artifact 17711155964 (`…-auth064-accounts-r4`) |
| Physical validation | passed 23 Dec 2026: accounts at launch, upgrade and restart persistence, session reuse, account menus, Sign Out, re-authentication |
| Pending | physical validation of the -29004 recovery (automated coverage accepted; see `../diagnostics/ADI-Recovery-Validation.md`) |

| File | Purpose |
|---|---|
| `SHA256SUMS.txt` | installer and portable ZIP exactly as built by CI |
| `portable-files.sha256` | SHA-256 of all 574 files in the portable ZIP (all entries use `/`) |

Provenance checks:
- Helpers other than `zag_desktop.exe` match the approved 1.2.2 (7) payload
  (verified by digest in CI).
- `zag_desktop.exe` was rebuilt from this source (Windows-only diagnostics,
  `--locked`; no Cargo.lock or Cargo.toml change since 12d82baa, so the
  bundled Rust crate notices still apply).
- `apple_auth_client.dll` (libplist) is byte-identical to 1.2.2, so the
  published 1.2.2 libplist LGPL relinking archive applies unchanged.
- `licenses/` contains the full notice set, including the libplist LGPL
  notice, the Rust crate notices and index, and the Inno Setup licence.
- The installer is not Authenticode-signed, as for earlier releases. It
  embeds compile timestamps; its installed files equal the ZIP payload.
