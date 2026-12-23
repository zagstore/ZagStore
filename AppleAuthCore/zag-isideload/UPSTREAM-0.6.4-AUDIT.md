# Authentication upstream audit — 23 December 2026

## Reproduction and release gate

Zag Loader 1.2.2 (7) and private Windows 1.2.3 (8) both reached Apple lookup and SRP init, but the affected user received Apple application error -29004. The user reported successful sign-in in iLoader 2.4.5 with the same Apple ID. Whether it used a fresh sign-in rather than cached credentials is not independently verified. Do not publish 1.2.3 as an authentication fix or launch another full build based solely on this audit.

## Exact upstream references

- Existing upstream base: nab138/isideload 0.5.2, `326e56229d0727cb6e7b34c8cf03e37e2cd3e17d`. The historical PROVENANCE.md comment contains a different suffix; the GitHub source at this verified commit identifies itself as 0.5.2.
- iLoader v2.4.5: its Cargo.lock pins isideload 0.6.3. Source `72047a9617b06d4ffee584b74519adad62f8a870` identifies itself as 0.6.3.
- Target: isideload 0.6.4, upstream `aa13fece9b77eee5f16c682a1e36d3306a9befc9`.
- Upstream diff: https://github.com/nab138/isideload/compare/326e56229d0727cb6e7b34c8cf03e37e2cd3e17d...aa13fece9b77eee5f16c682a1e36d3306a9befc9
- iLoader authentication path: https://github.com/nab138/iloader/blob/v2.4.5/src-tauri/src/account.rs

## Findings

0.5.2 to 0.6.3: upstream initial login logic is identical in its first 100 lines. The init helper changes its binary public-key argument from a Vec reference to a byte slice. GrandSlam's base-header construction is unchanged. Upstream primarily reorganized two-factor code, improved SMS trusted-number error handling, changed remote provider code and updated dependencies. Both use SRP 0.7.0-rc.3. The Windows candidate already makes plist byte data explicit and retains its security-hardened network policy.

The 0.6.3 to 0.6.4 comparison has just one source behavior change: filtering iOS certificate listings when the certificate type has no platform. That runs after authentication, not at SRP init. Zag uses development certificates and must check certificate eligibility and inventory behavior before adopting the upstream filter. Do not hide or revoke existing valid certificates as part of this migration.

The two current clients differ in provider architecture: iLoader uses RemoteV3AnisetteProvider and Zag uses its local ADI adapter. Native provider identity consistency is already checked against the configured header values before returning the snapshot. The successful iLoader report does not identify a proven native ADI defect. Do not copy another program's device identity, rotate refused identities, transfer ADI snapshots, or retry refusals automatically.

## 0.6.4 migration acceptance

This audit sets 0.6.4 as the source target, not an installed dependency or a completed rebase. The existing manifest and lockfile still identify Zag's 0.5.2-based fork. Preserve the trimmed architecture, native provider, existing signing and certificate semantics, host allowlists, mandatory TLS validation, redacted logging, offline-by-default feature and existing credential storage.

Reconcile changed retained modules and dependencies instead of wholesale replacing the fork. Test the existing initial SRP fixtures, exact CPD wire types, SMS trusted-number handling, credential-dialog validation, and certificate inventory. Regenerate provenance and licence inventory for any adopted code/dependencies and check the locked production-feature compile. First verify authorization with a single ordinary fresh sign-in in a private candidate; do not require the reporting end user to repeatedly install builds. Do not declare -29004 fixed unless verified against Apple's service.
