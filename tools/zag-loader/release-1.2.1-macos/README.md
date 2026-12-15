# Zag Loader 1.2.1 (6) for macOS: notices correction

The first 1.2.1 packages carried a draft notices file (`Review-Draft.md`) instead of the complete notices. `repack-macos-notices.sh` replaces only `Contents/Resources/ThirdPartyNotices` in each approved DMG and Sparkle archive. It:

- checks that the DMG app equals the Sparkle archive app;
- re-seals the ad-hoc signature, keeping the identifier, entitlements, requirements and flags;
- confirms that only the notices, `CodeResources` and the main executable's signature changed, and that the executable's code is identical;
- rebuilds the DMG (UDZO) and Sparkle archive;
- signs the archive and appcast with the 1.2.1 Sparkle key.

The application code is the build from f620ec3d; `SourceRevision.txt` in the packages names that revision. `run-gui.sh` now writes the same notices in future builds.

| Package | SHA-256 |
| --- | --- |
| `Zag-Loader-1.2.1.dmg` | `815a1fe2f1d041e4ae8090fa8b25668c24b3196390cf076ab81708643c1bbfeb` |
| `updates/x86_64/Zag-Loader-1.2.1-build.6-x86_64.zip` | `d9654fab6f8f3791d9295018ce3db29ae33b534b9affbda2203ccc93caaec72b` |
| `updates/x86_64/appcast.xml` | `152aad256626f948d056670804c199689de8cf9bfeede3f0bb3992d81e2ce04e` |
| `Zag-Loader-1.2.1-arm64.dmg` | `3d4b05094e9c9e7fd42a9a4900fe4a4277f854d00d4c890d44f2f9ce29d175c1` |
| `updates/arm64/Zag-Loader-1.2.1-build.6-arm64.zip` | `7841e21caad63e1dd29b687dae2316a7388bee3076ffd28bdaee7966e557617d` |
| `updates/arm64/appcast.xml` | `994ed226435fbfde1cb3e992f1281beb528941667e540ed3462fb6d2a2772efe` |
