# Zag Containers: security review (Phase 4 device checks)

Reviewed on 2026-12-17 against `feature/zag-containers`. The host is the LiveContainer-derived
app built from `LiveContainer/`, `patches/` and `Host/Zag`. Zag Store is the signer.

## Trust boundaries

| Holds | Zag Store | Zag Containers host | Guests |
| --- | --- | --- | --- |
| Store signing keys and certificate passwords | Store sandbox and Keychain | No transfer | No intended access |
| Store Apple ID sessions, pairing records | Yes | No transfer | No intended access |
| Public signer certificates | Yes | Embedded profile and code signatures | Readable |
| Guest code, data and guest login state | Temporary prepared packages | Yes | Shared host security context |

All guest code runs with the host's privileges. It can bypass in-process password
hooks, access other guests' files and inspect anything the host can access.
The boundary protecting Store secrets is the separate Store process, app data
container and Keychain access group. Never put a signing identity in the host.

## Credential checks on build 3.8.16

- The two signed test apps each had just their own Keychain group. The host bundle
  and host preferences showed no signing credential indicators. The host data
  inventory had no PKCS#12, PFX, P8, key or pairing file extensions.
- The installed iTorrent `cacert.pem` contained 148 X.509 certificates. All parsed
  with the CA flag set. Only comments, names and underlines were outside the
  certificate blocks. No private-key block was present.
- Probe 1.1 flagged any PEM filename and skipped its own bundle but scanned the
  second probe. Both executables contained the bare search string `PRIVATE KEY`
  and neither contained a PEM opening delimiter. These two warnings were false
  positives. No credential rotation or changes to the host were indicated.
- Probe 1.3 checked 524–528 files per profile and reported two unreadable entries
  each time. It found no private-key, identity, archive, signing password, pairing
  or recognized session indicator. Probe 1.4 separates coverage gaps from findings.
  Guest Probe 2 version 1.4 reported zero findings across 528 files, one
  enumeration error (257) and one metadata error (1) in the Other category.
  These permission errors leave coverage incomplete. Reports contain categories
  and counters without matched text, paths or user notes.
- Run `bash ZagContainers/Tools/test-credential-check.sh` for synthetic regression
  cases. The scanner checks PEM blocks, common DER structures, suspicious
  extensions, known fields in JSON and plists up to 8 MiB, defaults, and visible
  private-key and identity metadata. It skips symlinks. It cannot prove absence
  in opaque formats, encrypted archives, memory, unreadable files or arbitrary
  Keychain items. Guest password searches are scoped. A clean probe is evidence
  about the inspected state only.

## Findings and status

1. **Upstream credential import removed.**
   - LiveContainer's Settings had an "Import Certificate" button and an "Import from
     AltStore/SideStore" button. Both stored `LCCertificateData` and `LCCertificatePassword` in the
     host's defaults.
   - `livecontainer://certificate?cert=…&password=…` did the same from any app or web page.
   - **Fix (patch 0002):** both buttons and the link handler are removed, and
     `LCUtils.setCertificatePassword` is a no-op. On every launch the host also purges these keys
     from its own and app-group defaults (`ZagHostLibrary.purgeSigningMaterial`).
   - The dedicated interface omits upstream Settings, and the installed development
     host had no legacy certificate or password preference.
2. **Package import: hardened.**
   - **Signed packages.** The Store signs the exact v2 manifest bytes with a domain prefix
     using RSA PKCS#1 SHA-256 and the guest signing key. The host verifies against public keys
     in its own embedded profile before confirmation and again during installation. Any listed
     key can authorize a package. This authenticates the signer, not the original app publisher.
     Files and direct imports require the same signature. Prepare legacy v1 packages again.
   - **Package (`.zagguest`) checks:**
     - exact length and per-file SHA-256;
     - safe relative paths only: no `..`, absolute paths, control characters or case-insensitive
       duplicates;
     - files created with `O_EXCL|O_NOFOLLOW`;
     - `LCAppInfo.plist` cannot be supplied;
     - the bundle name must equal the bundle identifier;
     - the host identifier must match and, since Phase 3, so must the team;
     - size limits and staged Info.plist identity, executable, version and build;
     - the approved manifest digest and installed version/build must still match on acceptance.
   - **Atomic install:** everything is staged, then installed with one atomic `RENAME_SWAP`.
   - Build 3.8.16 refused the invalid-signature fixture before installation.
     The signed Apple ID replacement succeeded and the Store acknowledged it.
     All five guest paths and seven profile mappings remained intact.
   - **Mac tests** (`Tools/test-zag-containers-native.sh`) refuse truncated, altered, trailing-data,
     traversal, absolute, duplicate, other-guest, metadata-overwrite, other-host and other-team
     packages, with installed guests byte-identical afterwards.
3. **Backup restore (`.zagbackup`): hardened.**
   - It gets the same path, hash and length checks as packages, and is staged.
   - It always restores into a **new** profile folder, so it cannot overwrite host files or another
     profile.
   - It must belong to the same app, and symbolic links are never restored.
   - Mac tests cover truncated, altered, trailing-data, traversal and absolute-path backups, and
     restoring over an existing profile.
4. **Inter-app communication.**
   - Each hello and direct install carries a new UUID, a random 256-bit challenge and
     the Store reply scheme. HMAC-SHA256 covers the scheme, request ID, operation, all
     response fields and, for installs, the package digest. The Store accepts a response
     once in the requesting process, within 30 seconds for hello or 10 minutes for install.
     Only a live hello can satisfy signing preflight. Install results are informational.
   - Scheme collisions can still misroute requests or replies. The MAC proves possession
     of the request. An app intercepting the outgoing URL can answer it. This provides
     no OS attestation of the host. Never log or forward a request URL.
   - The package travels once over loopback using a separate random token. The host checks
     available space, size and SHA-256 before showing details from the signed manifest.
   - **The `livecontainer` scheme stays** because LiveContainer's runtime uses it. With
     certificate import removed, what remains is launching guests and opening URLs. A real
     LiveContainer installed alongside would claim the same scheme.
5. **Keychain.**
   - The dev host has one keychain access group (`TEAM.app.zagstore.containers.dev`).
     LiveContainer's per-container groups (`com.kdt.livecontainer.shared.N`) are not available
     with a free profile.
   - Upstream skips hooks when its group is unavailable. Patch 0003 instead prefixes
     generic password services and internet password servers with the active profile UUID
     for Zag guests. Add, lookup, update and delete use the same scope. Returned attributes
     hide the prefix. Account-only queries target the empty service. Class-wide password
     operations and persistent-reference searches are unsupported. No unscoped retry.
   - Untagged entries cannot be attributed safely. They remain untouched and guests may
     require sign-in again. Explicit profile erasure attempts cleanup by exact reference.
     Keychain items are outside file backups. Restores receive fresh profile UUIDs.
   - Keys, certificates, and direct calls outside these hooks remain shared. A guest can
     bypass the hooks. This reduces accidental collisions and provides no security boundary.
   - On device, Default, Work and Default (restored) each created generic and
     internet password markers under identical lookup keys. Returning to Default
     matched both original markers. Guest Probe 2 also matched its own two markers
     on relaunch. These synthetic items contain only profile UUIDs.
     Guest login data can be present within the shared host Keychain group.
6. **Guest-to-guest and file exposure.**
   - All guests share the host's sandbox. A guest can read and write every other guest's data
     folders, bundles and the host's Documents.
   - The host has `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`, so the Files app
     and Finder can also see all guest data.
   - Profiles are separate folders for organisation and multiple accounts. They are **not** iOS
     security sandboxes, and the UI says so on the main screen and in each app's profile list.
   - **Recommendation:** only install apps you would trust with each other's data.
7. **Shared storage.**
   - No App Group is used on the dev host, so the host and Zag Store share no container. The
     transfer uses loopback, or the share sheet as a fallback.
   - Temporary files are removed at every launch and by "Clean Up Temporary Files": staging,
     Inbox packages, transfers and exports.

## Residual risks (accepted for development)

- **Guests are mutually trusted:** findings 5 and 6.
- **Scheme interception** remains possible as described in finding 4.
- **Downgrades** remain possible with explicit confirmation. Numeric version and then
  build determine order. Unknown order also warns. Older code may corrupt newer data.
- **Free profile:** a free-team profile expires after 7 days. An expired host stops launching until
  it is re-signed; data is kept when it is re-signed with the same bundle identifier.
