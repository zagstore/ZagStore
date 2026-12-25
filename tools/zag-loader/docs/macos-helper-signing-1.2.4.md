# macOS helper signing for 1.2.4: a stable Keychain identity

Status: **priority for 1.2.4**, not implemented in 1.2.3 (8). This records the requirement,
the proposed strategy, what has been measured, and what still has to be confirmed with the
real Developer ID certificate.

## 1. The problem (measured in 1.2.3 testing)

The macOS Keychain helper `zag-desktop-signer` saves Apple ID sessions, signing receipts and
signing keys in the user's login keychain. Up to 1.2.3 it is unsigned on Intel and only
linker-signed (ad hoc) on Apple Silicon. Its bytes change with every release, even when
`DesktopSigner.swift` does not:

| Release | Helper SHA-256 |
|---|---|
| 1.2.1 | `4bbdf01f…` |
| 1.2.2 Intel / arm64 | `c6f57078…` / `b76175be…` |
| 1.2.3 (8) e011269b | `46f168d4…` |
| 1.2.3 (8) rebuild | `0157903c…` |

A keychain item's ACL names the helper that created it, by path and by code identity. For an
unsigned or ad-hoc binary that identity is the exact build. Every later build is therefore a
stranger to the items an earlier build saved:

- a quiet read fails with `errSecInteractionNotAllowed` (-25293), and a quiet delete with -25244;
- if interaction is allowed, macOS asks for the login keychain password in a SecurityAgent dialog.
  In 1.2.3 (8) e011269b that dialog could sit unseen while the engine's 120 s timeout ran out
  (the reported `TimeoutExpired` on Sign Out);
- writes over the item succeed and keep the creator's access, so the problem persists.

1.2.3 contains this without weakening any protection: quiet access first, an explanation in
40 languages before macOS asks, precise denied/cancelled/locked outcomes, no timeout while a
person answers, and deletion verified without reading the secret. Each update still costs one
"Always Allow" per saved item. 1.2.4 should remove that cost.

## 2. Requirements

1. Sign `zag-desktop-signer` (and the other helpers) with the **Developer ID Application**
   certificate of the Zag team, with a fixed identifier, `app.zagstore.desktop-signer`, in every
   release. Use hardened runtime and notarize as part of the app.
2. The designated requirement must stay the same across releases and certificate renewals:
   `anchor apple generic and identifier "app.zagstore.desktop-signer" and certificate leaf[subject.OU] = "<TEAM ID>"`
   (plus the Developer ID marker OIDs, as `codesign` generates it). It must **not** pin a leaf
   certificate hash.
3. Keep the protections. Items stay readable only by the Zag helper: no `-A`/"allow all
   applications", no widening of the ACL, no access group shared with other apps, nothing moved
   out of the login keychain. Items the helper cannot open are never deleted or recreated
   automatically.
4. Keep the 1.2.3 quiet-first and explained-prompt flow for the migration and for any future
   identity change.
5. CI checks of the release DMG (`package-desktop-release.sh` already checks
   `Authority=Developer ID Application:` for the app):
   - every helper carries the same Team ID and identifier;
   - `codesign -d -r-` prints the expected requirement;
   - `codesign --verify --strict` passes.

## 3. What was measured (disposable keychains, real helper code, 25 Dec 2026)

The helpers were confined by `tests/keychain/isolate.c` to a throwaway keychain, with dialogs
disabled. Two signatures were tested:

- **A:** the new 1.2.3 helper signed with a throwaway self-signed code-signing certificate;
- **B:** the older 1.2.3c helper, a different program, signed with the same certificate.

| Case | Result |
|---|---|
| A saves; B reads (3 times) | silent, exit 0 |
| A saves; B writes, then A reads | silent, both 0 |
| Signed reads an item saved by unsigned 1.2.2 or unsigned 1.2.3 | refused quietly (4): **one migration prompt** |
| Unsigned reads an item saved by a signed build | refused (4) |
| Item granted to A ("Always Allow" state); B reads | silent, 0 |
| Same signed bytes at another path deletes | 0 |
| **Different signature of the same code (same CDHash and requirement) deletes** | **refused (4)** |

Conclusions:

- **Reads and writes:** a stable signing identity does what is needed. The ACL's decrypt entry
  stores the designated requirement, and any build that satisfies it reads silently. This held
  across different programs and paths.
- **Deletes:** keychain item deletion is not authorized by that decrypt entry. With a
  self-signed certificate (no Team ID) only the exact signature that created the item could
  delete it silently; others got the explained prompt. macOS authorizes this through the item's
  partition list. For Developer ID-signed code that list holds `teamid:<TEAM ID>`. **This must
  be re-measured with the real Developer ID certificate before 1.2.4 is approved** (section 5).
  If deletes still prompt, 1.2.4 keeps the 1.2.3 explained flow for Sign Out & Forget, which is
  safe but not silent.

## 4. Migration of existing items

- **Items saved by 1.2.1, 1.2.2 or 1.2.3** name an unsigned or ad-hoc build. The first 1.2.4
  access needs one "Always Allow" per item, with the 1.2.3 explanation first. After that the
  item lists the signed helper's requirement, and later Developer ID builds read it silently.
- **Items 1.2.4 saves itself** carry the stable requirement from the start.
- **Optional re-save step** after a successful read. Saving the same value again does not
  change the ACL: writes keep the existing access, as measured. An actual migration would mean
  deleting and re-adding the item. That needs delete permission and briefly removes the only
  copy, so it is **not** proposed. "Always Allow" is enough.
- Do not move to the data-protection keychain or keychain access groups in 1.2.4. They need a
  provisioning profile for the helper, and old items would still need a one-time read.

## 5. Verification still required (needs the real certificate; no real keychain items)

1. Build two 1.2.4 helper revisions that differ in code. Sign both with the Developer ID
   Application certificate, hardened runtime and the same identifier.
2. On a disposable macOS user account, with test keychains only:
   - (a) item saved by build 1 is read, written and **deleted** by build 2, silently;
   - (b) item saved by the shipped 1.2.3 (8) helper: one explained prompt, then silent for builds 1 and 2;
   - (c) the partition list of a build-1 item (`security dump-keychain -a` / item attributes)
     contains `teamid:<TEAM ID>`.
   The automated isolation library needs `DYLD_INSERT_LIBRARIES`, which hardened runtime
   blocks. Run 2(a)–(c) either with test builds signed without hardened runtime but with the
   real certificate, or on the disposable account without the library.
3. Gate the release on 2(a). If deletion still prompts, document it and keep the explained flow.

## 6. Out of scope

Windows (Credential Manager has no per-binary ACL), paid-team signing (separate 1.2.4 item),
certificate revocation, Anisette changes.
