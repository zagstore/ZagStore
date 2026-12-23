# iLoader recent-release comparison (23 December 2026)
Reviewed upstream releases v2.3.7 through v2.4.5 (34 commits) including the three December/late November release diffs, exact release Cargo.lock, and relevant application Rust sources. Latest v2.4.5 tag 78b103f is dated 13 Dec. The Zag candidate uses the retained and hardened isideload 0.6.4 integration.

| iLoader change | Zag decision |
| --- | --- |
| isideload 0.6.3 in release lock | Zag candidate is already on 0.6.4 selective integration. |
| reqwest 0.13.5, SRP 0.7.0-rc.3, rustls-platform-verifier 0.7.1 | Already match. |
| rustls 0.23.48, rustls-webpki 0.103.17, plist 1.10.5 | Bring retained auth-engine dependencies to these exact tested lock versions; keep existing TLS policy/features. |
| Avoid keyring probe writes and identical saved-password writes | Zag has no equivalent keyring availability probe and stores validated developer sessions rather than passwords. Independently implement the equivalent unnecessary-write avoidance for a cached, server-validated session, including strict readback. Six synthetic offline tests cover new, unchanged, changed, deleted/replaced, wrong-account and bad-readback cases. |
| Apple TV SetProhibited | Already separated in Zag: native-usb Windows Wi-Fi configuration verifies an iPhone/iPad before any write; tvOS uses its own authenticated transport. No code change. |
| Updated third-party app pairing-file paths | Not part of the Zag Store install path; do not export pairing credentials to unrelated apps. |
| Extension profile reuse and increased memory defaults | Existing Zag per-extension profiles, runtime group and user-approved optional memory requests intentionally retained. |
| Changes to remote authentication provider and client identification/reset | Architecturally different; Zag retains its native provider and existing identity and account safeguards. No third-party fallback, identity substitution, or retry/reset in response to service refusal. |
| Translation additions and unrelated packaging or UI | Not needed for the login fix; leave current translation system and UX unchanged. |

This work is not a demonstrated fix for Apple -29004. It occurs before 2FA, session reuse or provisioning; the user's successful iLoader login is useful comparative evidence, not proof of why Apple rejected Zag. No credentials or live sign-in attempts in CI. No changes to public releases or feeds.

## Validation

CI run 51389474450 passed 6 saved-session tests, 16 auth tests, 8 network policy tests and the production example compile check. Exact lockfile dependency version changes: plist 1.10.3 -> 1.10.5, rustls 0.23.46 -> 0.23.48, rustls-webpki 0.103.16 -> 0.103.17. No other resolved package versions changed. Both platform-specific desktop.py variants passed the same six offline synthetic saved-session tests locally. The Windows package remains a candidate and requires fresh sign-in acceptance.

Windows TLS implementation also differs from upstream; Zag retains its existing strict transport policy. Receiving an Apple application-level response is not evidence of a failed TLS handshake. The iLoader account case-normalisation and unrelated client/provider changes are not treated as a demonstrated fix for -29004.
