# Zag Loader credential broker (macOS)

`zag-credential-broker` is the only Zag Loader process that uses the macOS
Keychain. It owns one item, a random 256-bit vault master key, and keeps every
credential (ADI profiles, signing keys, Apple developer sessions) in
`~/Library/Application Support/Zag Loader/Credentials/vault.v1`. Each record is
sealed with AES-256-GCM and bound to its kind and scope. HKDF derives the
encryption and integrity keys, and an HMAC covers the whole record set. Files
are `0600` in a `0700` directory. Writes are atomic (`fsync` and `rename`) and
serialised with `flock`.

Why there are no dialogs: macOS identifies ad-hoc code by its content (cdhash).
The broker is built once and shipped byte-for-byte unchanged, so the key item it
created stays readable by it alone across relaunches, moved bundles, app
re-signing, ZIP/DMG distribution and upgrades. Keychain UI is disabled in the
process, so any request macOS would answer with a dialog becomes a refusal.

## Callers

`serve` takes requests on a socket on fd 0. It serves the peer only when the
peer passes every check below. The peer is identified by kernel audit token,
which PID reuse and exec cannot fake.

* It is the `CFBundleExecutable` of the app bundle that contains the broker.
* It runs with the hardened runtime, so `DYLD_*` injection and debugger
  attachment are refused.
* Its running cdhash matches the bundle's on-disk signature, which is strictly
  valid. That signature includes every resource and nested framework.
* It carries `Contents/Resources/ZagRelease.lproj/locversion.plist`, an Ed25519
  release signature over its code hashes. codesign omits this path from the
  resource seal.

desktop.py reaches credentials only through the app's private pipe
(`DesktopCredentialRelay.swift`, `ZAG_CREDENTIAL_RELAY`). A bundled Python
started by anything else has no relay. A copied, modified or re-signed bundle,
or any other in-bundle executable, is refused (status 10).

## Earlier credentials

Items saved by earlier versions (services `app.zagstore.desktop-installer.v1`
and `.session.v1`) are only read. Each read is silent: when macOS allows it, the
item is copied into the vault and verified by reading it back. The earlier item
is never changed. Otherwise status 12 is returned and the item is left
untouched. macOS ties every item to the program that created it (its partition
list), so in practice items saved by another binary are not silently readable.
Zag Loader reports that and stops the operation. It never resets ADI, issues or
revokes certificates, or deletes anything to work around the refusal. An
explicit Sign Out removes an earlier saved session only when macOS allows that
silently.

## Upgrading the broker itself

Avoid rebuilding the broker. If a new broker is ever required, ship the previous
frozen binary next to it as `zag-credential-broker-previous`, and sign the new
binary's code hashes with the release key (`sign-successor`). On first use, the
new broker asks the previous one for the vault key over a socket pair. The
previous broker checks the new one's audit token, hardened runtime and release
signature. The new broker then stores the key as a new item that it creates, so
macOS asks nothing.

## Release key (Ed25519)

Experimental builds use a test key kept outside the repository. Production
provisioning is done once, on an offline machine:

```sh
xcrun swiftc -O tools/zag-loader/credential-broker/Tools/releasekey.swift -o releasekey
./releasekey new /Volumes/ZagReleaseKey/zag-release.key tools/zag-loader/credential-broker/release-public-key.txt
tools/zag-loader/credential-broker/build.sh tools/zag-loader/credential-broker/release-public-key.txt tools/zag-loader/credential-broker/build
shasum -a 256 tools/zag-loader/credential-broker/build/zag-credential-broker | cut -d' ' -f1 > tools/zag-loader/credential-broker/frozen-broker.sha256
```

Commit `release-public-key.txt` and `frozen-broker.sha256`, and archive the
broker binary. Every later release reuses that exact binary
(`ZAG_CREDENTIAL_BROKER=<archived broker>` for `package-engine.sh`) and is
signed with:

```sh
ZAG_RELEASE_KEY=/Volumes/ZagReleaseKey/zag-release.key bash tools/zag-loader/sign-desktop-app.sh "zLoader.app"
```

`run-gui.sh` and `assemble-universal-candidate.py` call `sign-desktop-app.sh`.
It verifies the frozen broker hash, signs the app ad-hoc with the hardened
runtime (`ZagLoader.entitlements`) and then writes the caller signature. Never
commit the private key. If it is lost, future builds cannot use saved
credentials, and a successor broker cannot inherit the vault.

## Tests

```sh
tools/zag-loader/credential-broker/tests/build-tests.sh /tmp/zag-broker-test-build
ZAG_BROKER_TEST_BUILD=/tmp/zag-broker-test-build python3 -B tools/zag-loader/credential-broker/tests/test_credential_broker.py
```

The tests use only throwaway keychains, created under a throwaway `HOME`
outside the user's keychain search list, and synthetic credentials. They check
that the user's search list and default keychain are unchanged.
