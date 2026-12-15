# Windows Zag Loader update signing

Windows updates use their own Ed25519 key and the signature domain `ZAG-LOADER-WINDOWS-UPDATE-V1`. This key is separate from:

- the macOS Sparkle keys;
- Zag Store's iOS release keys (`ZAG-STORE-UPDATE-V2`);
- the translation feed keys.

The production public key is pinned in `windows_update.py`. Keep the original signing key in the release Mac Keychain. Never regenerate or export it.

## Sign a release (prepares files only, uploads nothing)

```
python3 publish-windows-update.py --keychain zag-loader-windows-release-v1 \
  --installer ZagLoader-1.2.1-build.6-windows-x64-unsigned.exe \
  --portable  ZagLoader-1.2.1-build.6-windows-x64.zip \
  --version 1.2.1 --build 6 --sequence <previous + 1> --notes notes.txt --output <new folder>
```

- The feed is valid for at most 7 days. Re-sign it with a higher `--sequence` before it expires. Re-signing with the same sequence is refused by clients that already accepted it.
- Upload `release.json` and both packages to `https://zagloader.zagstore.app/updates/stable/windows-x64/`, unchanged, only after approval.

## Rehearsal keys

Rehearsal keys:

- exist only as files whose path contains `rehearsal`;
- are refused by the Keychain mode;
- sign only feeds whose channel is `rehearsal`, which production clients reject.

`build-update-rehearsal-kit.py` makes a new key for every run.
