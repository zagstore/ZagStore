# Phase 2 §6: integrated Zag tunnel feasibility (design only, not implemented)

## 1. What it is

A minimal `NEPacketTunnelProvider` app extension (`<zag bundle id>.Tunnel`).
It does what LocalDevVPN does: one `/32` tunnel address, one `/32` included
route to the peer, `excludedRoutes = [.default()]`, and an IPv4 source and
destination swap with an address filter. Unlike a third-party app, the
containing app can change the addresses at run time through
`NETunnelProviderProtocol.providerConfiguration`, including in-subnet `/32`s
derived from the current Wi-Fi network if the iOS 26.4+ rule is confirmed.
It is written from scratch. LocalDevVPN/StosVPN code is not copied, because
their licence forbids rebranded redistribution.

## 2. Who can legitimately run it

| Signing route | Network Extension entitlement | Verdict |
|---|---|---|
| Free Apple ID (Personal Team) | not grantable (`validTeamTypes` excludes `XCODE_FREE_PROGRAM`) | **impossible** |
| Paid Apple Developer Program, development profile | yes, on an explicit App ID with the capability enabled; no approval needed | feasible |
| Ad hoc / Enterprise distribution profile | capability available | feasible, but Zag's imported-identity matcher only accepts development certificates today (`identityIsDevelopment`) |
| App Store | permitted category | not applicable to Zag Store |
| TrollStore | entitlements honoured without a profile | optional; supported iOS versions only |

## 3. Proving authorisation (a certificate is not evidence)

Authorisation is a property of the **provisioning profiles**. Zag Store
already has the check: `ZagImportedIdentityProfileMatch.evaluate`
(`Feather/Utilities/FreeAccount/ZagImportedIdentityProfileMatch.swift:72`).
In order, it checks:

1. the profile's CMS signature is verified;
2. the certificate is a development certificate;
3. the certificate's DER hash is in `DeveloperCertificates`;
4. the team matches;
5. the device is in `ProvisionedDevices`;
6. the profile has not expired;
7. the bundle ID matches the profile's `application-identifier`;
8. every requested entitlement is granted **by value**, failing closed.

For the tunnel, run it **twice**, once per bundle:

- the app profile must grant `com.apple.developer.networking.networkextension`
  containing `packet-tunnel-provider`;
- the `.Tunnel` appex profile must grant the same, and its
  `application-identifier` must be the explicit appex ID. Wildcard App IDs
  cannot carry Network Extensions, so a wildcard profile is rejected.

Both checks happen **before** offering the tunnel and before signing.

The final, authoritative proof is on the device:
`NETunnelProviderManager.saveToPreferences` succeeds (iOS asks once to add
the VPN), and `startVPNTunnel` reaches `.connected`. If either fails, Zag
discards the tunnel option and falls back to another provider. It never
injects entitlements.

## 4. Packaging: keep the standard IPA free-signable

Proven in code: Zag Store's free-account service refuses any app containing
extensions (`ZagDeveloperAccountService.swift:72`, `guard !app.hasExtensions`).
A tunnel extension in the standard IPA would also need a second App ID, which
the free team does not have to spare (3 App IDs).

**So the standard Zag Store IPA never contains the extension.** Options:

| Option | Free users | Certificate users | Self-update | Verdict |
|---|---|---|---|---|
| A. Standard IPA + separate "Zag Store with Tunnel" IPA (same bundle ID, extra `PlugIns/ZagTunnel.appex`), as a second asset in the same signed release | unaffected | install the tunnel flavour once | the self-update keeps the installed flavour: manifests list both assets, and the coordinator picks by the presence of the appex | **recommended** |
| B. One IPA, and Zag strips the appex when the identity is not authorised | would work for signing, but ships unused code to everyone and makes the free path depend on correct stripping | works | simple | acceptable fallback |
| C. Separate companion tunnel app | unaffected | a second app to sign and renew, its own App ID | independent | only if A fails; the owner prefers no separate app |

Option A requires release-tooling changes (two assets per release, both
recorded in the signed manifest with their own digests). This does not weaken
manifest signing; it adds a field. This is a 1.1.x item and is not touched in
this phase.

## 5. Legitimate distribution arrangements

- The paid team that owns the certificate enables Network Extensions on two
  explicit App IDs (app and `.Tunnel`) and creates matching development
  profiles. Zag Store imports both. That is the whole arrangement: no Zag
  server, no shared certificates.
- BYOC (server-side signing with a customer's certificate) can apply the
  same two profiles. The customer's team must own them; Zag cannot lend its
  own entitlement to another team's certificate.
- Enterprise certificates are for the enterprise's own employees, under
  Apple's programme terms. Zag Store should not present an Enterprise tunnel
  build as a general distribution route.

## 6. Recommendation

Build it after the WireGuard provider, for certificate users. It is the only
provider that can follow per-network in-subnet addresses on iOS 26.4+ if
that rule is confirmed. It is never the free-account answer.
