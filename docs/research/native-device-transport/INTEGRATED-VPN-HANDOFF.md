# Integrated Zag VPN: phase 1 handoff

The working packet engine remains in research/transport-probe/tunnel.
The reference is commit 7caefdc713eacf826f5d10b7ea46f7dae14c8f35,
Exclude default and fixed MTU 1500. See the physical validation in its README.

This phase adds manual controls to Zag Store Settings > Features, visible only
when an embedded ZagTunnel.appex has the expected parent bundle identifier.
It uses the existing device-link monitor; the external VPN fallback is untouched.
No automatic activation, automatic disconnect, new entitlement, signer change,
Xcode extension target, or release packaging is enabled in this commit.
The Settings controller is not a complete integration until the extension is
built, embedded, and legitimately signed for the app. This source has not been
compiled against the iOS SDK in this environment.

Next gates:
1. Confirm the exact test signing method and inspect only signed app/extension
   metadata, never private keys or credentials; do not alter a working install.
2. Add an opt-in build target/packaging lane for the same provider sources,
   with a separate research app identity and legitimate provisioning. Verify
   the app and extension before installation. Keep the ordinary artifact
   extension-free for accounts that lack the capability.
3. Verify provider messaging separately; distinguish nil response, malformed
   JSON and timeout. Do not modify the working reflection path for this.
4. Validate manual connect, existing VPN fallback, authenticated device-service
   readiness and actual install, refresh, removal. Then design automatic
   connection with user consent and transaction ownership; do not interrupt a
   running installation or cellular-data restoration.
5. Validate legacy iOS 16, Wi-Fi/mobile data, cold starts and lifecycle; confirm
   free Apple ID capability separately. No production changes until approved.

## Phase 2 — isolated build lane (retired)

Superseded by the production integration: Zag VPN ships in Zag Store itself
(`ZagTunnel/`, `ZagVPNController`) and is packaged with
`scripts/zag-package-apptesters-vpn.sh`. The research script and the
ZAG_VPN_RESEARCH identity below were removed; the record is kept for history.
Pairing records the research build saved under ZagVPNResearchPairing are
never read by production builds.


`bash scripts/zag-build-vpn-research.sh /absolute/new/output-directory` builds
an unsigned candidate with app.zagstore.research.vpn and its .Tunnel provider.
It compiles the same provider source as Probe 0.3.6, not a fork. The host has a
separate native pairing name and directory when compiled with ZAG_VPN_RESEARCH.
The research bundle drops production URL/document handlers and disables the
automatic bootstrap flags. This reduces coexistence risks but does not prove
that all app behavior is isolated, and the exact signed identity must be
checked before installation. Do not re-sign with Stable's identifier or install
this output until signing and remaining coexistence checks pass. No changes
to normal Makefile, project build settings, release metadata, or signing policy.

Probe diagnostic errors now distinguish no data, empty data, unrecognised
response, and timeout. The working provider and routing settings are unchanged.
This is improved error reporting, not a demonstrated repair of provider IPC.
The iOS build and device signing have not yet been run.
