# Zag Loader 1.2.1 (6) for Windows: release packaging

These files record how the published Windows packages were made from the
payload compiled from this source tree.

| File | Purpose |
| --- | --- |
| `Build-Release.ps1` | Verifies the compiled payload against `ReleaseInputs.json`, writes the portable ZIP and compiles the installer with Inno Setup. |
| `ReleaseInputs.json` | SHA-256 of every payload file and the revision markers compiled into `ZagLoader.dll`. |
| `normalise-portable-zip.py` | Rewrites ZIP entry paths with `/` without changing any file. |
| `portable-files.sha256` | SHA-256 of all 570 files in the portable package. |
| `SHA256SUMS.txt` | The published installer and portable ZIP. |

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
