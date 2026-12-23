<div align="center">

<a href="https://zagstore.app">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/hero-dark.svg">
    <img src="docs/assets/readme/hero-light.svg" width="100%" alt="Zag Store. Discover more. Make it yours. Apple ID and certificate signing, with Zag Loader and on-device app management.">
  </picture>
</a>

<br>

[![Stable](https://img.shields.io/badge/status-stable-4777f8?style=flat-square)](https://zagstore.app/how-it-works/)
[![Stable: 1.0.1](https://img.shields.io/badge/stable-1.0.1-4777f8?style=flat-square)](https://github.com/zagstore/ZagStore/releases/tag/v1.0.1)
[![Beta: 1.1.0 Beta 3 (Build 16)](https://img.shields.io/badge/beta-1.1.0%20Beta%203%20%28Build%2016%29-e35cd6?style=flat-square)](https://github.com/zagstore/zag-store-releases/releases/tag/v1.1.0-beta.3)
[![iOS 16.4+](https://img.shields.io/badge/iOS%20%26%20iPadOS-16.4%2B-0f1729?style=flat-square&logo=apple&logoColor=white)](docs/INSTALL.md#requirements)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-Liquid%20Glass-13d5ed?style=flat-square&logo=swift&logoColor=white)](docs/FEATURES.md)
[![Rust pairing core](https://img.shields.io/badge/pairing%20core-Rust-bc44e5?style=flat-square&logo=rust&logoColor=white)](RPPairingCore)
[![GPL-3.0](https://img.shields.io/badge/licence-GPL--3.0-35cba5?style=flat-square)](LICENSE)

[**zagstore.app**](https://zagstore.app) &nbsp;·&nbsp; [Discord](https://discord.zagstore.app) &nbsp;·&nbsp; [Install](https://zagstore.app/install/) &nbsp;·&nbsp; [Zag Loader](https://zagloader.zagstore.app/) &nbsp;·&nbsp; [Stable](https://github.com/zagstore/ZagStore/releases/tag/v1.0.1) &nbsp;·&nbsp; [Latest beta](https://github.com/zagstore/zag-store-releases/releases/tag/v1.1.0-beta.2) &nbsp;·&nbsp; [Features](docs/FEATURES.md) &nbsp;·&nbsp; [From Feather](docs/FROM-FEATHER.md) &nbsp;·&nbsp; [Build](docs/BUILDING.md) &nbsp;·&nbsp; [Security](SECURITY.md)

</div>

<br>

**Zag Store is a native app store for iPhone and iPad, built around your own Apple ID or signing certificate.** Discover apps and games from your repositories, sign and install eligible apps on your device, and manage updates and renewal in one place.

> [!NOTE]
> **New in [1.1.0 Beta 3](#zag-store-110-beta-3-build-16): Zag Containers.** Run apps signed for Zag Store in its Containers runtime, a separate process based on [LiveContainer](https://github.com/LiveContainer/LiveContainer), with Your Workspace, profiles, windows, the dock and Picture in Picture. Beta 3 comes in four configurations: Standard, Zag VPN, Containers and Containers + Zag VPN. Install Containers with your Apple ID using [Zag Loader 1.2.2](https://zagloader.zagstore.app/).

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/apple-ids-dark.svg">
  <img src="docs/assets/readme/apple-ids-light.svg" width="100%" alt="One store. Multiple Apple IDs. Choose an active account and renew using the original signing identity.">
</picture>

**One store. Multiple Apple IDs. Your own certificates.** Zag Store lets you connect more than one Apple ID and choose the active account for new installations without forgetting the signing account of your previously installed apps.

<table>
<tr>
<td width="33%" valign="top">

**Choose your active account**

Switch between remembered Apple IDs for new app signing. Signed-in accounts remain available until you sign out.

</td>
<td width="33%" valign="top">

**Keep each app's identity**

Installed apps retain the original Apple ID and team. Switching accounts does not move an existing app to another signing identity.

</td>
<td width="33%" valign="top">

**Refresh together**

Refresh All renews eligible apps under their original accounts or compatible certificates. Reauthenticate when needed.

</td>
</tr>
</table>

Free Apple ID signing remains subject to Apple's Personal Team limits, verification and periodic renewal. Multiple accounts do not remove those limits.

<br>

## Zag Store 1.1.0 Beta 3 (Build 16)

Released 23 December 2026, in four configurations with the same version and build. Beta 3 introduces **Zag Containers**: run apps signed for Zag Store in Zag Store's Containers runtime, a separate process based on LiveContainer. Install it with your Apple ID using [Zag Loader 1.2.2](https://zagloader.zagstore.app/) on Windows and Mac.

| Configuration | Build | For | Downloads |
| --- | --- | --- | --- |
| **Zag Store** | 16 | Free Apple ID signing with Zag Loader, or your own certificate | [Unsigned IPA](https://github.com/zagstore/zag-store-releases/releases/download/v1.1.0-beta.3/ZagStore-1.1.0-beta.3.ipa) · [SHA-256](https://github.com/zagstore/zag-store-releases/releases/download/v1.1.0-beta.3/ZagStore-1.1.0-beta.3.ipa.sha256) |
| **Zag Store + VPN** | 16 | A certificate and provisioning profile that grant Packet Tunnel | [Unsigned IPA](https://github.com/zagstore/zag-store-releases/releases/download/v1.1.0-beta.3/ZagStore-1.1.0-beta.3-vpn.ipa) · [SHA-256](https://github.com/zagstore/zag-store-releases/releases/download/v1.1.0-beta.3/ZagStore-1.1.0-beta.3-vpn.ipa.sha256) |
| **Zag Store + Containers** | 16 | Apple ID signing with Zag Loader 1.2.2 (Include Zag Containers); Developer Mode on | [Unsigned IPA](https://github.com/zagstore/zag-store-releases/releases/download/v1.1.0-beta.3/ZagStore-1.1.0-beta.3-containers.ipa) · [SHA-256](https://github.com/zagstore/zag-store-releases/releases/download/v1.1.0-beta.3/ZagStore-1.1.0-beta.3-containers.ipa.sha256) |
| **Containers + VPN** | 16 | Development signing whose profile also grants Packet Tunnel | [Unsigned IPA](https://github.com/zagstore/zag-store-releases/releases/download/v1.1.0-beta.3/ZagStore-1.1.0-beta.3-containers-vpn.ipa) · [SHA-256](https://github.com/zagstore/zag-store-releases/releases/download/v1.1.0-beta.3/ZagStore-1.1.0-beta.3-containers-vpn.ipa.sha256) |
| **Stable 1.0.1** | 10 | Everyone who prefers the Stable channel | [Stable downloads](https://github.com/zagstore/zag-store-releases/releases/tag/v1.0.1) |

- **Zag Containers.** Your Workspace, profiles per app, windows with layouts and content scale, the dock and a memory overview. Apps never run inside Zag Store itself. Profiles share runtime storage: they keep app data apart for convenience, but they aren't separate iOS security sandboxes.
- **Picture in Picture for Containers windows**, from a window's options or automatically when leaving Zag Store. iOS doesn't pass touches to Picture in Picture.
- **Configurations are kept on update.** A Zag VPN or Containers installation is never silently replaced by one without it.
- **Native iPhone Duo support**, built with Xcode 27.2 and the iOS 27.2 SDK. The Duo layouts haven't been tested on foldable hardware for this build.
- **Built on LiveContainer.** Zag Containers is based on [LiveContainer](https://github.com/LiveContainer/LiveContainer) by its contributors, with [litehook](https://github.com/LiveContainer/litehook) by Lars Fröder, both modified and keeping their AGPL-3.0 and MIT licences. Corresponding source: [ZagContainers-LiveContainer](https://github.com/zagstore/ZagContainers-LiveContainer/tree/v1.1.0-beta.3) and [ZagContainers-litehook](https://github.com/zagstore/ZagContainers-litehook/tree/v1.1.0-beta.3), also linked from Settings → Acknowledgements.

**Choosing a configuration.** Use the selector on [zagstore.app/install](https://zagstore.app/install/). With an Apple ID, use Zag Loader 1.2.2 and choose whether to include Containers; Zag VPN isn't possible with an Apple ID, because Apple grants Packet Tunnel only to paid developer profiles. With your own certificate, install from Safari; Containers needs the development signing that Zag Loader sets up.

[Read the beta release notes](https://github.com/zagstore/zag-store-releases/releases/tag/v1.1.0-beta.3) · [All beta downloads](https://github.com/zagstore/zag-store-releases/releases/tag/v1.1.0-beta.3) · [Install](https://zagstore.app/install/)

> [!IMPORTANT]
> Choose **Beta** in Zag Loader 1.2.2's release channel to get Zag Store 1.1.0 Beta 3 (Build 16), and turn on **Include Zag Containers** if you want it. Existing Beta installations are offered Build 16 in **Settings → Software Update**, in the configuration they already use. Stable 1.0.1 remains available; Nightly has no published build yet.

## Zag Store 1.0.1: the first stable release

- **Stable release channel.** Stable 1.0.1 installations follow the Stable channel. Updating from a beta moves you to Stable once; choose Beta again in **Settings → Software Update → Release Channel** to keep receiving betas. Stable and Beta both use Ed25519-signed update metadata.
- **Automatic update discovery.** Opening Software Update checks the selected channel straight away, with the same full-screen presentation on every channel and no manual refresh.
- **Activity and Insights.** One timeline of app and Apple Account activity, grouped by day, with a summary, Needs Attention, Insights, search and CSV export.
- **Devices and Storage.** Pairing, connection, signing and Developer Mode readiness, and Manage Storage, which never offers signed apps, certificates, pairing records or account data for removal.
- **Sources overview.** Your Sources summarises your repositories and their apps; Sort By, Import and Export share one menu.
- **iPad layout.** Native bottom tabs and full-width search on the main pages.
- **Modern pairing from Zag Loader.** Signing Setup can receive an encrypted pairing from Zag Loader 1.2.0 on supported devices, without replacing an existing pairing.

[Read the release notes](https://github.com/zagstore/ZagStore/releases/tag/v1.0.1).

> [!WARNING]
> **LocalDevVPN is currently not available on the App Store.** As of 10 December 2026, its App Store listing no longer loads, so it may not be possible to download it. For Stable 1.0.1, direct installation of apps from inside Zag Store uses LocalDevVPN and Developer Mode. The beta also offers a separate integrated Zag VPN edition for compatible signing credentials. If LocalDevVPN is already installed on your device, keep it. Installing Zag Store itself from Safari or with Zag Loader does not use LocalDevVPN.

## Download Zag Loader

<a href="https://zagloader.zagstore.app/">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/loader-download-dark.svg">
  <img src="docs/assets/readme/loader-download-light.svg" width="100%" alt="Download Zag Loader 1.2.1, the native desktop companion for Zag Store on Windows and Mac.">
</picture>
</a>

<div align="center">

<a href="https://zagstore.app/wp-json/zag-analytics/v1/loader/download-windows">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/download-windows-dark.svg">
  <img src="docs/assets/readme/download-windows-light.svg" width="32%" alt="Windows (x64). Download installer. Windows 10 version 2004 or later.">
</picture>
</a>
<a href="https://zagstore.app/wp-json/zag-analytics/v1/loader/download-arm64">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/download-arm64-dark.svg">
  <img src="docs/assets/readme/download-arm64-light.svg" width="32%" alt="Download DMG for Apple Silicon (ARM64)">
</picture>
</a>
<a href="https://zagstore.app/wp-json/zag-analytics/v1/loader/download">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/download-intel-dark.svg">
  <img src="docs/assets/readme/download-intel-light.svg" width="32%" alt="Download DMG for Intel (x86_64)">
</picture>
</a>

<sub>Windows 10 version 2004 or later (x64): <a href="https://zagstore.app/wp-json/zag-analytics/v1/loader/download-windows">installer</a> or <a href="https://zagstore.app/wp-json/zag-analytics/v1/loader/download-windows-portable">portable</a> · macOS 13 or later: Apple Silicon or Intel · Linux coming soon</sub>

[**Official Zag Loader website →**](https://zagloader.zagstore.app/) &nbsp;·&nbsp; [How it works](https://zagloader.zagstore.app/#getting-started)

</div>

Use [Zag Loader 1.2.2](https://zagloader.zagstore.app/) (Build 7) on Windows or Mac to install Zag Store with your own Apple ID and complete Signing Setup in the same flow. Choose the **Beta** release channel to install Zag Store 1.1.0 Beta 3 (Build 16), and turn on **Include Zag Containers** for Zag Containers. The Windows installer is not Authenticode-signed, and the macOS builds are ad-hoc signed and not notarised; check the SHA-256 checksums on the official website.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/zloader-121-windows-dark.png">
  <img src="docs/assets/readme/zloader-121-windows-light.png" width="100%" alt="Zag Loader 1.2.1 on Windows, with connected devices and Apple ID signing accounts">
</picture>

<p align="center"><sub>Zag Loader 1.2.1 (6) on Windows.</sub></p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/zloader-121-macos-dark.png">
  <img src="docs/assets/readme/zloader-121-macos-light.png" width="100%" alt="Zag Loader 1.2.1 on macOS, with connected devices and Apple ID signing accounts">
</picture>

<p align="center"><sub>Zag Loader 1.2.1 (6) on macOS. Both screenshots use example email addresses.</sub></p>

**Already have a compatible signing certificate?** [Install Zag Store directly from Safari](https://zagstore.app/install/) or download the unsigned IPA for [Stable 1.0.1](https://github.com/zagstore/zag-store-releases/releases/tag/v1.0.1) or [Beta 3 (Build 16)](https://github.com/zagstore/zag-store-releases/releases/tag/v1.1.0-beta.3), in the Standard or VPN configuration.

<a href="https://zagstore.app/source/">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/official-source-dark.svg">
  <img src="docs/assets/readme/official-source-light.svg" width="100%" alt="Official Zag Store Source. Already using a compatible sideloading application? Add Zag Store directly from our official source. View source.">
</picture>
</a>

**Source URL:** `https://zagstore.app/repo.json` ([View official source](https://zagstore.app/source/)).

<sub>Third-party installation and refresh compatibility is still being validated. Safari and Zag Loader remain the recommended installation methods.</sub>

<br>

It began as a fork of [Feather](https://github.com/claration/Feather). Since then it has been rebuilt into its own product: a redesigned SwiftUI app, an on-device pairing core written in Rust, a website that can sign and deliver the app straight to Safari, and a release system with cryptographically signed update metadata.

<table>
<tr>
<td width="33%" valign="top">

**🧭 Install from Safari** <sub>in testing</sub><br>
<sub>Open <a href="https://zagstore.app/install/">zagstore.app</a> on the iPhone itself, add your certificate, and install. No computer, cable or companion app.</sub>

</td>
<td width="33%" valign="top">

**📱 One device**<br>
<sub>Zag Store pairs with the device it runs on. No second phone, no desktop utility and, on iOS 17 or later, no pairing file.</sub>

</td>
<td width="33%" valign="top">

**📶 Wi-Fi optional**<br>
<sub>Install apps on Wi-Fi or mobile data. On mobile data, an Apple Shortcut switches Mobile Data off for the install, with your approval.</sub>

</td>
</tr>
</table>

> [!IMPORTANT]
> **What Zag Store doesn't change.** You still need a valid Apple signing identity and provisioning profile. Use supported Apple ID signing (subject to Apple's Personal Team restrictions) or bring your own compatible certificate and profile. iOS still verifies every signature and profile. Direct installation from the app requires Developer Mode and a compatible device-services tunnel: LocalDevVPN on Stable, or a compatible external VPN or integrated Zag VPN on Beta. [See the LocalDevVPN availability warning](#zag-store-101-the-first-stable-release). [What's needed, step by step →](docs/INSTALL.md#what-each-step-needs)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/editorial-spread-dark.png">
  <img src="docs/assets/readme/editorial-spread-light.png" width="100%" alt="Zag Store and Zag Loader product showcase: six iPhone screens and the Zag Loader 1.1.0 interface with Apple TV support.">
</picture>

<p align="center"><sub>Promotional mockup based on Zag Store screenshots. Interface details may differ from the actual app.</sub></p>

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/chapter-01-dark.svg">
  <img src="docs/assets/readme/chapter-01-light.svg" width="100%" alt="01. A new identity. From Feather's foundation to a visual language of its own.">
</picture>

Zag Store doesn't just rename Feather. It has its own name, its own iconography and its own visual language, shared with [zagstore.app](https://zagstore.app): a refracted cyan-to-magenta spectrum on deep midnight and pearl surfaces.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/app-icons-dark.png">
  <img src="docs/assets/readme/app-icons-light.png" width="100%" alt="Zag Store app icons: Official, Liquid Glass, Burning Wood, Matrix and Neon Flux.">
</picture>

- **Seven original app icons.** Official, Liquid Glass, Burning Wood, Matrix, Golden Reserve, Sterling and Neon Flux, each with light and dark variants.
- **A cinematic launch.** A branded splash plays on cold launch. Tap to skip it. Its sound can be turned off and respects the silent switch.
- **Your colours, in Display P3.** Feather's accent presets, retuned with Native, Violet and Matrix, plus a custom colour. Every theme is rendered as wide-gamut Display P3 colour. Wallpapers, and Light, Dark or Automatic mode.
- **Zag Store Designer.** Live-preview controls for headers, row styles, separators, and standard and update badges.

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/chapter-02-dark.svg">
  <img src="docs/assets/readme/chapter-02-light.svg" width="100%" alt="02. Reimagining the iOS experience. Liquid Glass, a dock you arrange, discovery that feels native.">
</picture>

Feather's four tabs (Sources, Library, Settings and Certificates) became a **customisable five-slot dock**. Choose any five of seven destinations, in any order:

<table>
<tr>
<td width="50%" valign="top">

### ✦ Discover
Spotlights, interest collections and fresh releases from all your repositories, with promotional artwork and screenshot galleries.

</td>
<td width="50%" valign="top">

### ◎ Sources
Every AltStore-format repository you follow, with the Your Sources overview, app counts, last-refresh times and background refresh, and each installed app traced back to the repository it came from.

</td>
</tr>
<tr>
<td width="50%" valign="top">

### ▣ Apps
Your signed and installed apps, with update badges and the installed versions read from the device.

</td>
<td width="50%" valign="top">

### ◆ Games
Genre shelves and a separate Emulators collection, with native scope controls.

</td>
</tr>
<tr>
<td width="50%" valign="top">

### ◷ Activity
One timeline of installs, updates, signings and refreshes, including Apple Account activity, with Needs Attention and Insights.

</td>
<td width="50%" valign="top">

### ⌁ Devices and Settings
Optional dock tabs: pairing, connection and signing readiness with Manage Storage, or Settings, one tap away.

</td>
</tr>
</table>

- **Liquid Glass, done natively.** On iOS 26, Zag Store uses SwiftUI's own glass effects and system controls. The dock can also shrink as you scroll.
- **One search experience.** The same native search field everywhere, with **voice search** where iOS offers dictation.
- **Made for iPad.** Native bottom tabs and full-width search on the main pages.
- **Redesigned management.** Certificate management shows status at a glance, and signing options and every Settings screen have been rebuilt.
- **Consistent details.** Layout, spacing, animation and refresh behaviour are aligned across every screen.

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/chapter-03-dark.svg">
  <img src="docs/assets/readme/chapter-03-light.svg" width="100%" alt="03. Installation, unobstructed. Safari install. No second device. No cable. Pairing on the device.">
</picture>

Getting sideloaded apps onto an iPhone has usually meant a computer, a cable and a companion app. Zag Store offers different routes depending on your signing identity. The Safari certificate-based route can get Zag Store onto your device without a computer. The following diagrams illustrate that route, not the Zag Loader Apple ID workflow. **Step one** gets Zag Store onto your device.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/journey-dark.svg">
  <img src="docs/assets/readme/journey-light.svg" width="100%" alt="Step one: open zagstore.app in Safari, add your own certificate and provisioning profile, the isolated signing service signs your copy and delivers it by a private, expiring link, and iOS installs it after verifying the signature and profile.">
</picture>

**Step two** installs apps from inside Zag Store, with no other device involved.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/pairing-dark.svg">
  <img src="docs/assets/readme/pairing-light.svg" width="100%" alt="Step two: Zag Store pairs with its own device using a pairing code, installs over Wi-Fi or mobile data through LocalDevVPN and the iOS device services, and keeps pairing credentials on the device.">
</picture>

<details>
<summary><b>Exactly what "Wi-Fi optional" means</b></summary>

<br>

- **On Wi-Fi**, Zag Store installs directly through LocalDevVPN's on-device connection.
- **On mobile data**, iOS refuses that local connection while Mobile Data is switched on. Zag Store detects this from the installer's own response. With your approval, it then runs the official *Zag Mobile Data Toggle* Shortcut to turn Mobile Data off for the install and back on afterwards. Zag Store never asks for anything else.
- **Downloading** an app still needs an internet connection. Automatic downloads of Zag Store's own updates wait for Wi-Fi by design.
- **iOS 16.4 to 16.7** use the older installation method, which needs a pairing file created on a computer.

</details>

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/chapter-04-dark.svg">
  <img src="docs/assets/readme/chapter-04-light.svg" width="100%" alt="04. Engineering beneath the surface. Isolated signing, verified delivery, signed update metadata.">
</picture>

### Native Apple ID signing and Zag Loader

[Zag Loader 1.2.2](https://zagloader.zagstore.app/) installs Zag Store from Windows or macOS and completes Signing Setup with it: the Apple ID signing identity and the device pairing are handed to Zag Store in one guided flow, and an interrupted setup can be resumed without reinstalling.

- **Your own Apple ID.** Sign eligible apps using Apple Personal Team provisioning; Apple's account verification and signing limits still apply.
- **Multiple remembered Apple IDs.** Choose an active account for new installations while keeping the original signing account associated with each app.
- **Account-aware renewal.** Refresh eligible apps using their original signing account or compatible certificate. Where supported, profile-only renewal avoids reinstalling the app.
- **Unified batch actions.** Refresh All and Update All, including supported Home Screen actions and Shortcuts.
- **Authenticated delivery.** Zag Loader uses signed Zag Store release metadata to identify and verify the official IPA.

### The Safari signing service

The website installer is backed by a dedicated signing service that is part of the Zag Store ecosystem. Its source is not part of this repository.

- **Bring your own certificate.** Zag Store never provides, shares or rents certificates. Your `.p12`, password and profile travel over an encrypted connection to sign one copy of the app. The installer page doesn't save them.
- **Isolated work.** A gateway accepts requests. Signing runs in separate, sandboxed worker services, and preview and production run as separate environments.
- **Strict validation.** Credential frames are validated strictly. Every result is bound to its signing job, its bundle identifier and the SHA-256 of the signed artifact, and anything malformed, tampered with or mismatched is rejected.
- **Scoped delivery.** Every install link is private, scoped to its signing job, and expires.
- **Fail closed.** When a check can't be completed, the job stops; it doesn't fall back to a weaker path.
- **Regression-tested.** The service is tested against malformed input, wrong identities, tampered artifacts, expired credentials and incompatible protocol versions.

### Signing and installing on the device

- **[Zsign](https://github.com/zhlynn/zsign) on the device.** Signing inside the app happens on your iPhone. Your certificates stay in the app.
- **A Rust pairing core.** [`RPPairingCore`](RPPairingCore) (2,273 lines of Rust on [idevice](https://github.com/jkcoxson/idevice)) handles remote pairing, Pair-Verify, the TLS-PSK tunnel, RSD, the installation proxy and AFC.
- **Built-in health checks.** A diagnostic tests every stage of that chain, and a connection trace explains failures. Copied reports include the network type, timings and the first failing step, but never device names, pairing records, certificate material or keys.

### Self-updating, with integrity

| | Status |
| --- | --- |
| In-app update detection, release notes and update indicators | ✅ Available |
| Channels: **Stable** (default), **Beta** (opt-in) and **Nightly** (opt-in; no release published) | ✅ Available |
| Automatic checks on launch and on return, with Wi-Fi-only automatic downloads | ✅ Available |
| Opening Software Update checks the selected channel, reusing a verified result for five minutes | ✅ Available |
| SHA-256 verification of every downloaded update | ✅ Available |
| **Ed25519-signed update metadata**, with per-channel sequence numbers, expiry, rollback protection and strict schema checks | ✅ Active on **Stable** and **Beta** |

Signing and installing an update always waits for your approval.

### Performance and size

- **Opt-in, on-device instrumentation.** Records launch milestones and per-phase repository refresh timings, with median and p95 reports. It's [off by default and sends nothing](docs/PERFORMANCE-DIAGNOSTICS.md).
- **Less unnecessary work.** Repository refreshes no longer re-render views that don't read them. Startup reconciliation runs independently of navigation, and screenshot galleries decode thumbnails instead of full-size images.
- **A smaller package.** Release asset storage and Swift code size were optimised. The [measured comparison](docs/IPA-SIZE-INVESTIGATION-2026-11-03.md) saved 1.14 MiB. The unsigned 1.0.1 release IPA is about **60 MiB**.

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/chapter-05-dark.svg">
  <img src="docs/assets/readme/chapter-05-light.svg" width="100%" alt="05. Beyond the app. A website, a catalogue and installation insights, built as one product.">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/ecosystem-dark.svg">
  <img src="docs/assets/readme/ecosystem-light.svg" width="100%" alt="The Zag Store ecosystem: the iOS app in this repository, zagstore.app, a private signing service, public release channels and server-side installation insights.">
</picture>

Zag Store is an ecosystem spanning the iOS app, its website and the Zag Loader desktop companion. The app is open source here. [zagstore.app](https://zagstore.app) provides:

- a searchable catalogue that recognises the same app across repositories and lists it once;
- a repository directory;
- the Safari installer.

Behind the website are the signing service and installation insights that help the project understand how website installations perform.

### Privacy and your control

The privacy features run in two places. This section says which is which.

| | Where it runs | Your control |
| --- | --- | --- |
| Certificates, profiles and pairing credentials used by the app | On your device | Import, choose per app, remove. Unpair at any time |
| Performance diagnostics | On your device | Off by default. Nothing is sent |
| Signing from Safari | Zag Store's signing service | You upload your certificate for that one signing. The page doesn't save it |
| Signing and download events, with installation attribution | Server-side | Recorded for website installs |
| Network classification of signing requests (for example, recognising VPN providers) | Server-side, using a third-party IP-reputation service | Applies to website signings |
| First-launch report | Sent once by copies installed from the website | **On by default; turn it off in Settings and nothing is sent.** It contains the website download's installation code, the app version and build, iOS version and build, and device model. The server stores it without your IP address |
| Jailbreak status (yes, no or unknown, rootless or rootful) | Sent once, only if you turn it on | **Off by default.** Never which files, tweaks or apps were found |

Jailbreak statistics are published only as weekly totals of at least 10 devices, and individual results are deleted within 30 days. Reports never include installed-app lists or hardware identifiers.

> [!NOTE]
> Feather describes itself as having no tracking or analytics. Zag Store differs: it reports website installations as described above. You can turn off the first-launch report, and jailbreak status is opt-in.

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/chapter-06-dark.svg">
  <img src="docs/assets/readme/chapter-06-light.svg" width="100%" alt="06. The road ahead. What is in testing, what is planned, and what is not promised yet.">
</picture>

| | Status |
| --- | --- |
| The iOS app: discovery, sources, signing, installation, self-update | 🟢 Stable: [1.0.1](https://github.com/zagstore/ZagStore/releases/tag/v1.0.1) |
| Installing Zag Store from Safari with your own certificate | 🟠 In testing, as shown on [zagstore.app](https://zagstore.app/how-it-works/) |
| Developer diagnostics: controlled test install, House Arrest browser, update-signature diagnostics | 🟡 Experimental |
| Ed25519-signed metadata for the Stable and Beta channels | 🟢 Stable |
| Native Apple ID signing and multiple remembered accounts | 🟢 Stable |
| Zag Loader desktop companion | 🟢 Released: [1.2.2 (7)](https://github.com/zagstore/ZagLoader/releases/tag/v1.2.2) for Windows x64 (installer and portable) and macOS Intel and Apple Silicon; Linux planned |
| A downloadable unsigned IPA, with its SHA-256 checksum | 🟢 [Stable 1.0.1](https://github.com/zagstore/zag-store-releases/releases/tag/v1.0.1) · 🟣 [Beta 3 (Build 16), all four configurations](https://github.com/zagstore/zag-store-releases/releases/tag/v1.1.0-beta.3) |
| Streamlined Signing Setup with identity transfer, pairing handoff and resumable setup | 🟣 Beta 2 |
| Integrated Zag VPN and experimental localisation | 🟣 Beta |
| Native foldable implementation | 🟣 Beta 3 (Build 16), built with the iOS 27.2 SDK; physical Duo testing pending |
| Installing catalogue apps directly from zagstore.app | 🔵 Planned |
| Pages for every repository app on the website | 🔵 Planned |
| Optional accounts and settings sync | 🔵 Planned |

🟢 **Stable**: in the current stable release. 🟣 **Beta**: available on the opt-in Beta channel, still being refined. 🟠 **In testing**: live, being verified end to end. 🟡 **Experimental**: tools for diagnosing problems, which may change or be removed. 🔵 **Planned**: not available yet. Planned items aren't promises. They ship when they're ready and verified.

<br>

## From Feather to Zag Store

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/evolution-dark.svg">
  <img src="docs/assets/readme/evolution-light.svg" width="100%" alt="From Feather 2.9.0 to Zag Store: Swift source grew from 10,224 to 50,332 lines; 2,071 commits since the fork; 74 new Swift files; 46 Feather files reworked; 2,273 lines of Rust pairing core; 40 host test suites.">
</picture>

Zag Store stands on the work of [Feather](https://github.com/claration/Feather), created by [Samara (claration)](https://github.com/claration) and its contributors. Feather's signing engine, repository support, tweak injection and much of its foundation remain at Zag Store's core, and we're grateful for them.

The comparison below was checked against Feather's source at **v2.9.0**, the fork point, and at Feather's `main` branch as of 1 November 2026 (`31ab6de`). Feather is actively developed, so this may change.

| | Feather | Zag Store |
| --- | --- | --- |
| **Getting the app** | Download the `.ipa` or add its AltSource, then sideload it your own way | The same, **plus** signing and installing straight from Safari at zagstore.app |
| **On-device installation** | *Server* (local HTTPS with `itms-services`) or *IDevice* (pairing file from a computer + LocalDevVPN) | **On-device pairing with a code** on iOS 17 and later; pairing file on iOS 16.4 to 16.7. Feather's Server mode is not included |
| **Installing on mobile data** | No mobile-data handling for pairing-based installs in the source | **Mobile Data Fix:** a verified Shortcut turns Mobile Data off for the install, with approval |
| **Navigation** | Four tabs | **Customisable five-slot dock** from seven destinations |
| **Discovery** | Sources and Library | **Discover, Games, Activity**, interest collections, promotional artwork, screenshot galleries |
| **Search** | Search fields | Unified native search with **voice input** |
| **Updating the store itself** | Not built in | **Stable / Beta / Nightly channels**, SHA-256 checks, Ed25519-signed metadata on Stable and Beta |
| **App updates from sources** | ✅ Built in | ✅ Inherited, with startup reconciliation and update badges |
| **Signing, tweaks, AltStore repositories** | ✅ Built in | ✅ Inherited |
| **Appearance** | Accent presets, alternate Feather icons | Seven original icons, retuned presets, custom colour, wallpapers, Designer, cinematic splash |
| **Analytics** | None | Website-install reporting ([details](#privacy-and-your-control)) |

Read the full, evidence-based account in **[From Feather to Zag Store](docs/FROM-FEATHER.md)**.

<br>

## Get started

### With your Apple ID

1. **Download [Zag Loader 1.2.1](https://zagloader.zagstore.app/).**
   - **Windows 10 version 2004 or later (x64):** run the installer, which installs for your account without administrator rights, or extract the portable package. For USB connections, install Apple's [Apple Devices app](https://apps.microsoft.com/detail/9np83lwlpz9k). The installer is not Authenticode-signed, so SmartScreen may warn you; check the checksum first.
   - **macOS 13 or later:** choose Apple Silicon or Intel, open the DMG and move Zag Loader to Applications. It is ad-hoc signed and not notarised, so macOS may ask you to confirm before it opens.
2. **Choose the Beta release channel** in Zag Loader to install Zag Store 1.1.0 Beta 3 (Build 16).
3. **Connect your iPhone or iPad**, trust the computer, and sign in with your Apple ID.
4. **Install Zag Store and follow the Signing Setup prompts.** Zag Loader hands your signing identity and the device pairing to Zag Store. If setup is interrupted, choose to resume Signing Setup in Zag Loader; you don't need to reinstall Zag Store.

Apple's Personal Team limits, account verification and periodic renewal still apply.

### With your certificate

1. **On your iPhone or iPad, open [zagstore.app/install](https://zagstore.app/install/) in Safari.** Add your signing certificate (`.p12`), its password and a provisioning profile that includes the device, then tap *Sign Zag Store*.
2. **Install** when iOS asks, and open Zag Store.
3. **For direct installs**, turn on Developer Mode, configure a compatible tunnel (LocalDevVPN on Stable, or external/integrated VPN on Beta), and complete pairing. See the [availability warning](#zag-store-101-the-first-stable-release).

The [installation guide](docs/INSTALL.md) covers requirements, mobile data, older iOS versions and troubleshooting.

**Prefer to sign it yourself?** Download the unsigned IPA from the **[Stable distribution release](https://github.com/zagstore/zag-store-releases/releases/tag/v1.0.1)** or **[Beta 3 (Build 16) distribution release](https://github.com/zagstore/zag-store-releases/releases/tag/v1.1.0-beta.3)** (all four configurations), check its SHA-256 checksum, and sign and install it with a compatible tool you trust. The [installation guide](docs/INSTALL.md#alternative-sign-the-unsigned-ipa-yourself) explains how.

## Build from source

```bash
git clone --recurse-submodules https://github.com/zagstore/ZagStore.git
cd ZagStore
bash RPPairingCore/build-rust.sh   # the Rust pairing core, once
make iphoneos                       # → packages/ZagStore.ipa (unsigned)
```

You need macOS with Xcode 26 or later and [Rust](https://rustup.rs). Beta 3 (Build 16) was built from the release source tag [`v1.1.0-beta.3`](https://github.com/zagstore/ZagStore/tree/v1.1.0-beta.3) with Xcode 27.2, the iOS 27.2 SDK and `CURRENT_PROJECT_VERSION=16`, which compiles in the native foldable implementation; see `docs/BUILDING-1.1.0-BETA3.md` in that tag for the four configurations. See **[Building Zag Store](docs/BUILDING.md)** for details, tests and the repository layout.

## Documentation

| | |
| --- | --- |
| [Installation guide](docs/INSTALL.md) | Requirements, Safari install, pairing, mobile data, troubleshooting |
| [Feature guide](docs/FEATURES.md) | Every feature, and whether it came from Feather, was redesigned or is new |
| [From Feather to Zag Store](docs/FROM-FEATHER.md) | The evolution, with methodology and sources |
| [How it works](HOW_IT_WORKS.md) | Signing, pairing and installation internals |
| [Ecosystem and privacy](docs/ECOSYSTEM.md) | Website, signing service, release channels and data handling |
| [Building](docs/BUILDING.md) | Build, test and repository layout |
| [Release channels](releases/README.md) | How self-update channels and manifests work |
| [Source provenance](docs/SOURCE-PROVENANCE.md) | The exact source each published build was made from |

## Acknowledgements and licence

Zag Store is a fork of **[Feather](https://github.com/claration/Feather)** and keeps Feather's GPL-3.0 licence and copyright notices. Zag Containers is based on **[LiveContainer](https://github.com/LiveContainer/LiveContainer)** and keeps its AGPL-3.0 licence and notices. It is independent, and isn't affiliated with Apple or the Feather project. The main open-source components:

| Project | Used for | Licence |
| --- | --- | --- |
| [Feather](https://github.com/claration/Feather) | The original app, signing and repository experience | GPL-3.0 |
| [AltSourceKit](AltSourceKit), [NimbleKit](NimbleKit) | Repository models and SwiftUI helpers, from Feather | MIT |
| [idevice](https://github.com/jkcoxson/idevice) | Device communication, via the [IDeviceKit-Zag](https://github.com/zagorskey/IDeviceKit-Zag) fork | MIT |
| [Zsign](https://github.com/zhlynn/zsign) | IPA signing, via the [Zsign-Zag](https://github.com/zagorskey/Zsign-Zag) fork | MIT, with LiveContainer code under Apache-2.0 |
| [LiveContainer](https://github.com/LiveContainer/LiveContainer) | The Zag Containers runtime, modified ([source](https://github.com/zagstore/ZagContainers-LiveContainer/tree/v1.1.0-beta.3)) | AGPL-3.0 |
| [litehook](https://github.com/LiveContainer/litehook) (Lars Fröder) | Symbol hooking in the runtime, modified ([source](https://github.com/zagstore/ZagContainers-litehook/tree/v1.1.0-beta.3)) | MIT |
| [ElleKit](https://github.com/evelyneee/ellekit) | Tweak injection support | [BSD-style](LICENSE_ELLEKIT) |
| [Nuke](https://github.com/kean/Nuke) | Image loading and caching | MIT |
| [OpenSSL](https://github.com/krzyzanowskim/OpenSSL) | Cryptography | Apache-2.0 |
| [Zip](https://github.com/marmelroy/Zip), [SWCompression](https://github.com/tsolomko/SWCompression) | Archives | MIT |

The complete list, including the Rust crates and Feather's own acknowledgements, is in **[ACKNOWLEDGEMENTS.md](ACKNOWLEDGEMENTS.md)**. Each component's own licence applies to that component.

Zag Store is licensed under the [GNU General Public License v3.0](LICENSE). The complete source of every published build, including all submodules, is public; [Source provenance](docs/SOURCE-PROVENANCE.md) maps each release to its exact commits.


## ❤️ Support Zag Store

Zag Store is free and open source. If you enjoy the project, you can help support its continued development, infrastructure and future improvements.

[![GitHub Sponsors](https://img.shields.io/badge/GitHub_Sponsors-EA4AAA?style=for-the-badge&logo=githubsponsors&logoColor=white)](https://github.com/sponsors/zagorskey)
[![Ko-fi](https://img.shields.io/badge/Ko--fi-FF5E5B?style=for-the-badge&logo=kofi&logoColor=white)](https://ko-fi.com/zagstore)
[![Buy Me a Coffee](https://img.shields.io/badge/Buy_Me_a_Coffee-FFDD00?style=for-the-badge&logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/zagstore)
[![PayPal](https://img.shields.io/badge/PayPal-003087?style=for-the-badge&logo=paypal&logoColor=white)](https://www.paypal.com/ncp/payment/QDG7HMX4ZDP46)
[![Stripe](https://img.shields.io/badge/Stripe-635BFF?style=for-the-badge&logo=stripe&logoColor=white)](https://buy.stripe.com/00wcN494EbB80hl4yYa3u00)

**Supporting Zag Store is entirely optional.** The project remains free and open source.

---

## Contributing

Bug reports, design feedback and pull requests are welcome. Join the [Zag Store Discord community](https://discord.zagstore.app) for discussion. Read [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md) first. Report security problems privately, as described in [SECURITY.md](SECURITY.md), never in a public issue.

<br>

<div align="center">
<sub><b>Zag Store</b> · Discover more. Make it yours. · <a href="https://zagstore.app">zagstore.app</a></sub>
</div>
