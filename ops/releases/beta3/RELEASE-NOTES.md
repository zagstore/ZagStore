# Zag Store 1.1.0 Beta 3 (Build 16): draft release notes

> Draft. Checksums and dates come from the final Build 16 compile and are filled in at publication. Requires iOS/iPadOS 16.4 or later.

## Highlights

- **Zag Containers.** Run apps signed for Zag Store in Zag Store's Containers runtime. The runtime is a separate process; apps never run inside Zag Store itself, and Zag Store remains a single installed app. It includes Your Workspace, profiles per app, windows with layouts and content scale, the dock, and a memory overview. Profiles share runtime storage: they keep app data apart for convenience, but they aren't separate iOS security sandboxes.
- **Picture in Picture for Containers windows.** Choose Picture in Picture in a window's options, or turn on Picture in Picture When Leaving in Containers settings. The window stays visible over other apps and returns when you come back to Zag Store. In Picture in Picture the app is shown, not usable: iOS doesn't pass touches to it.
- **Four configurations, one build.** Standard, Zag VPN, Containers, and Containers + Zag VPN. Updates keep your configuration: a Zag VPN or Containers installation is never silently replaced by one without it.
- **Native foldable display support (Duo)**, compiled with the iOS 27.2 SDK (Xcode 27.2), as in Beta 2.

## Which file do I need?

Use the selector on zagstore.app/install. In short:

- **Apple ID (free):** Zag Loader 1.2.2. To get Containers, select Include Zag Containers. Developer Mode must be on. Zag VPN isn't possible with an Apple ID, because Apple grants Packet Tunnel only to paid developer profiles.
- **Your own certificate:** the Safari installer, or the unsigned IPA (`…-beta.3.ipa`, or `…-beta.3-vpn.ipa` if your profile grants Packet Tunnel). Containers needs development signing, which Zag Loader sets up.

## Notes and limitations

- Containers needs a development-signed installation (`get-task-allow`) and an App Group granted to Zag Store and its LiveProcess extension. Without them, ordinary app signing works as before.
- Picture in Picture shows one window at a time, system-wide.
- The Containers wording is in English in languages other than English, until translations are delivered through the signed translation updates.
- Memory: Containers can request Apple's increased-memory entitlements when your profile allows it. Zag Store doesn't promise extra memory or background execution.

## Source

Zag Store is GPL-3.0. Zag Containers is based on LiveContainer, modified, and licensed under AGPL-3.0, with no warranty. Source: <public Zag Store tag>, <public LiveContainer fork>, <public litehook fork>.

## Files

| File | SHA-256 |
| --- | --- |
| ZagStore-1.1.0-beta.3.ipa | _(final build)_ |
| ZagStore-1.1.0-beta.3-vpn.ipa | _(final build)_ |
| ZagStore-1.1.0-beta.3-containers.ipa | _(final build)_ |
| ZagStore-1.1.0-beta.3-containers-vpn.ipa | _(final build)_ |
