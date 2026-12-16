# Zag Containers: security review (Phase 3)

Reviewed on 2026-12-16 against `feature/zag-containers`. The host is the LiveContainer-derived
app built from `LiveContainer/`, `patches/` and `Host/Zag`. Zag Store is the signer.

## Trust boundaries

| Holds | Zag Store | Zag Containers host | Guests |
| --- | --- | --- | --- |
| Certificates, private keys, passwords | Yes (own sandbox and keychain) | **No** | No |
| Apple ID sessions, pairing records | Yes | **No** | No |
| Provisioning profile | Yes | Its own embedded profile only (public) | Can read the host's |
| Guest code and data | Prepared packages (temporary) | Yes | Shared host sandbox |

Guests run inside the host process. They can therefore do anything the host can. This is why the
host must hold no signing material.

## Findings and status

1. **Signing material in the host: closed.**
   - LiveContainer's Settings had an "Import Certificate" button and an "Import from
     AltStore/SideStore" button. Both stored `LCCertificateData` and `LCCertificatePassword` in the
     host's defaults.
   - `livecontainer://certificate?cert=…&password=…` did the same from any app or web page.
   - **Fix (patch 0002):** both buttons and the link handler are removed, and
     `LCUtils.setCertificatePassword` is a no-op. On every launch the host also purges these keys
     from its own and app-group defaults (`ZagHostLibrary.purgeSigningMaterial`).
   - **Verified:** on the device the Settings tab shows no import, and a full scan of the host's
     files and defaults found only the team ID.
2. **Package import: hardened.**
   - **Package (`.zagguest`) checks:**
     - exact length and per-file SHA-256;
     - safe relative paths only: no `..`, absolute paths, control characters or case-insensitive
       duplicates;
     - files created with `O_EXCL|O_NOFOLLOW`;
     - `LCAppInfo.plist` cannot be supplied;
     - the bundle name must equal the bundle identifier;
     - the host identifier must match and, since Phase 3, so must the team;
     - size limits.
   - **Atomic install:** everything is staged, then installed with one atomic `RENAME_SWAP`.
   - **On-device result:** a failed install left the installed guest intact (Phase 2).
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
   - **`zagcontainers://install`:** the link carries only a port, a one-time 256-bit token, a size
     and a SHA-256.
     - Zag Store listens on 127.0.0.1 only (`acceptLocalOnly`). It serves the file once, accepts at
       most 5 attempts, compares the token in constant time, and closes after 10 minutes.
     - The host checks free space, the size and the digest. It then shows the name, bundle ID and
       version **read from the package** (not from the link) and installs only after the user
       confirms.
     - A forged link from another app can at most offer its own package. The user sees what it is,
       and its code cannot run unless it was signed by the host's team.
   - **`zagcontainers://hello`:** the host answers only on a `zagstore-<bundle id>` scheme, never
     an arbitrary one, so it cannot be used to open other apps. It answers only with public data:
     bundle ID, team, certificate SHA-1s and profile expiry.
     - Another app that registers such a scheme can learn the same public data.
     - When two Zag Store builds with the same built bundle identifier are installed, the answer may
       reach either. Their reply schemes are identical.
   - **The `livecontainer` scheme stays** because LiveContainer's runtime uses it. With
     certificate import removed, what remains is launching guests and opening URLs. A real
     LiveContainer installed alongside would claim the same scheme.
5. **Keychain.**
   - The dev host has one keychain access group (`TEAM.app.zagstore.containers.dev`).
     LiveContainer's per-container groups (`com.kdt.livecontainer.shared.N`) are not available
     with a free profile.
   - Guests therefore share one keychain group. LiveContainer's in-process hook tags each item with
     its container (`alis`) and filters queries. That is cooperative, not enforced: a guest that
     calls the keychain directly can read other guests' items.
   - The host itself stores no secrets in the keychain.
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
- **Shared reply scheme:** two installs of the same Zag Store build share one reply scheme
  (finding 4).
- **Downgrades:** the host does not enforce a minimum guest version. A user can confirm installing
  an older version over a newer one, and its data is kept.
- **Free profile:** a free-team profile expires after 7 days. An expired host stops launching until
  it is re-signed; data is kept when it is re-signed with the same bundle identifier.
