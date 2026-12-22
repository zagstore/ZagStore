# One installed Zag Store · feasibility decision

Investigation on 17 December 2026. Standalone release work is paused. Keep
the installed pair as the reference. No guest migration or signing changes.

## Decision

Keep Zag Store as the trusted app. Put container management in its UI and
investigate one embedded guest runner with its own process, private data
container and Keychain group. One installed app is plausible. Personal Team
slot accounting and full guest operation remain unverified. Keep the current
two-app path available on older systems and whenever isolation cannot be shown.

Do not load guest code in the Store process. The pinned runtime's
`LiveContainer/LCBootstrap.m` changes HOME and the main bundle, loads the guest
with dlopen and calls its entry point. The kernel still sees the launching app.
Relaunching in guest mode, another scene, a framework or the password hooks
do not change that identity. A guest could read Store files or use the Store's
Keychain privileges. Even without exporting a key, the Store uses a key reference
to sign in `ZagKeychainSigningKey.swift`. Export prevention alone cannot prevent
unauthorized signing. A signer extension serving unrestricted requests from
a guest-controlled parent has the same authorization problem.

Apple documents [process sandboxing](https://support.apple.com/guide/security/sec15bfe098e/web)
and [Keychain access checks](https://support.apple.com/en-ca/guide/security/secb0694df1a/web).
The existing device evidence in [Security](SECURITY.md) covers separate apps only.

## What the SDK and source establish

- An isolated arm64 type check with the iOS 26.5 SDK and Store target 16.4
  accepted an iOS 26 availability guard, application-scoped ExtensionFoundation
  point scope and [EXHostViewController](https://developer.apple.com/documentation/extensionkit/exhostviewcontroller)
  configured with an extension identity and scene. This permits a remote view.
  No deployment target change is necessary for an optional path.
- A separate iOS 26 extension-mode type check rejected UIApplication.shared.
  The upstream launch model and UIKit guest hooks depend on it. A hosted
  [extension scene](https://developer.apple.com/documentation/extensionkit/appextensionscene)
  does not promise an independent UIKit application lifecycle. The extension
  system controls termination. Compatibility of arbitrary guest entry points,
  windows, audio, transfers and resume is unproven. See Apple's
  [extension restrictions](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/ExtensionOverview.html).
- Upstream already has a child-process bootstrap in LiveProcess/main.m.
  Its Info.plist declares com.apple.ar.viewer. AppSceneViewController.m
  uses private scene handling and can pass the whole Documents directory.
  The bootstrap accepts custom payload paths and a SideStore service endpoint.
  Its entitlements include shared groups. Do not embed that target unchanged.
  Reuse the guest bootstrap and profile logic only where extension-safe.
- ZagStrictComponentSigning.swift discovers both Extensions and PlugIns.
  ZagFreeAccountProvisioner.swift plans the slot for the parent and IDs for
  all components. Budget one extra App ID and profile for a single runner,
  independent of guest count. The existing host adoption code removes
  extensions, the host signer requires zero extensions, and ZagContainerRefresh
  requires one profile. Keep these checks for the standalone host. An integrated
  Store needs its own complete parent and runner receipt, both profiles renewed
  and read back, and a verified runner signer before enabling guest launch.

## Smallest decision test before porting

1. Use a disposable development app and application-scoped extension, with
   synthetic data only. Verify Personal Team provisioning, one installed app
   slot by before/after inventory, two component profiles, distinct effective
   Keychain groups and process identities. No shared App Group or private
   Store bookmarks. Fail if a synthetic Store file, password or signing key is
   readable or usable from the child. Verify positive controls in each process.
2. Keep Apple ID, pairing, certificate imports, provisioning and signing in
   Store. Expose no signing or refresh service to the runner. Send only a
   validated signed package and bounded launch choices. Keep guest files,
   profile journals and backups in runner storage. Treat every reply and
   exported file as untrusted. All guests still share the runner's privileges.
3. Exercise a disposable Guest Probe through the public scene lifecycle,
   including quit, crash, relaunch, keyboard and data persistence. A simple
   SwiftUI extension view alone cannot establish guest compatibility. Stop on
   a lifecycle or isolation failure. Never fall back to running guests in Store.
4. Only after these gates, reuse the existing package verifier, management
   views, backup/restore, signing and refresh paths. Test replacement and both
   profile renewals. Existing packages target the old host identity and may
   require preparation for the runner. Copy validated backups without deleting
   originals. Old Keychain items do not follow a change of access group.
   Keep all five guests, seven profiles and the real renewal baseline intact.
