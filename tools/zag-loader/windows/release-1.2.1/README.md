# Zag Loader 1.2.1 (6) for Windows: release packaging

These files record how the published Windows packages were made from the
payload compiled from this source tree.

| File | Purpose |
| --- | --- |
| `Build-Release.ps1` | Verifies the compiled payload against `ReleaseInputs.json`, writes the portable ZIP and compiles the installer with Inno Setup. |
| `ReleaseInputs.json` | SHA-256 of every payload file and the revision markers compiled into `ZagLoader.dll`. |
| `normalise-portable-zip.py` | Rewrites ZIP entry paths with `/` without changing any file. |
| `rebuild-consent-correction.py` | Rebuilds both packages with the usage-statistics consent correction (below). |
| `portable-files.sha256` | SHA-256 of all 575 files in the portable package. |
| `portable-files-approved-570.sha256` | The 570 files of the first approved portable package, checked by the rebuild. |
| `SHA256SUMS.txt` | The published installer and portable ZIP. |
| `licenses/` | The licence index and libplist notice added to the package `licenses` folder. `Rust-crates-NOTICES.txt` is generated with `../../third-party/rust-notices.py` from the helpers' `Cargo.lock` files. |
| `libplist-lgpl/` | The README and build script of the LGPL relinking archive published with the release. |
| `validate-windows-feed.py` | Checks a signed update feed with the client code shipped in the package. |

## Installer

The installer was compiled with `../ZagLoader.iss`. `SetupIconFile` points to
`../app/ZagLoader.ico`, whose SHA-256 is
`45099b730ebe1124e126bbef2fc97a3268e215badd897879b41a24706c6b52f5`. All ten
images of that icon are embedded unchanged in the published installer. The
installer is not Authenticode-signed.

## Portable ZIP

The first 1.2.1 portable ZIP came from the earlier version of
`Build-Release.ps1`. On Windows PowerShell 5.1,
`ZipFile.CreateFromDirectory` writes `\` as the path separator, but the ZIP
specification (APPNOTE 4.4.17) requires `/`. That archive had SHA-256
`88c0d7109b3405cf53f2498b61e5dec6875e452445b43c477619b51ea05313b9`.

The published ZIP was made from it with `normalise-portable-zip.py`. The script
renames each entry with `/` and checks every file's SHA-256 before and after.
The contents are listed in `portable-files.sha256`.

`Build-Release.ps1` now creates each entry itself with `/` separators and
rejects any entry that contains `\`. Future releases need no normalisation
step.

## Usage-statistics consent correction

The first 1.2.1 build turned usage statistics on by default. The corrected build asks on first launch, as on macOS, and sends nothing until you choose **Share Statistics**. A client identifier from an older test build, without a recorded decision, is discarded together with any queued events.

Only the application layer changed. `rebuild-consent-correction.py` starts from the approved portable ZIP and checks all 570 of its files against the earlier `portable-files.sha256`. It then:

- replaces `ZagLoader.dll` (SHA-256 `2d4198dcd18d61d941b7736a81399c46d237639e8b0f21a812b15cbdcd8f72d4`, built from commit `a548768c`) and `ZagLoader.pdb`, built from this source with .NET SDK 10.0.405;
- keeps the approved `ZagLoader.exe` and every native helper, runtime file and asset byte for byte;
- adds five licence files to `licenses/`;
- writes the portable ZIP with `/` separators;
- compiles the installer with Inno Setup 7.1.1 from `../ZagLoader.iss`, the same installer version as the first build.

The compiled `ZagLoader.dll` carries the marker `ZAG_ANALYTICS_CONSENT_121_20261215`.

| Package | SHA-256 |
| --- | --- |
| `ZagLoader-1.2.1-build.6-windows-x64-unsigned.exe` | `aaca317ebb82ea90313bc4129ae9670b7384cf037929f06f06841c5763a043d1` |
| `ZagLoader-1.2.1-build.6-windows-x64.zip` | `7f2a8c8367cace948abcf6b1886d1d2790180e5c79b56e83b2494d1960bb0077` |

The ZIP is reproducible byte for byte from the same inputs. The installer embeds Inno Setup compile timestamps, so its checksum changes with each compile; its installed files equal the ZIP payload.
