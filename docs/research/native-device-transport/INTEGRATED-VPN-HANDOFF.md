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
