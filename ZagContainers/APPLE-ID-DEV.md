# Apple ID host setup and renewal

This path is limited to the isolated Store build `app.zagstore.containers.storedev`,
host `app.zagstore.containers.dev` and test Personal Team `FTB8PRW638`.
Host adoption was verified on the test iPhone on 2026-12-16. Keep the original signed Phase 3 host IPA and the installed host.

1. In the dev Store, connect the test Apple ID and complete device pairing.
   Do not revoke or replace the development certificate used by Phase 3.
2. Import the trusted Phase 3 host IPA built for the same identity as the dev Store.
   Long-press the import and choose **Set Up Containers with Apple ID**.
   Use this action for adoption. It preserves the existing bundle ID, omits
   extensions and requests only the host's own keychain group.
   If Apple has already issued the Phase 3 development certificate, select its
   original import with the host profile. **Reuse Identity** links its key to the
   signed-in test account after checking the exact certificate against Apple's
   inventory. The import remains in the Store. A different native account key
   is never replaced by this action. Subsequent guest signing uses the account
   Keychain reference and requires no PKCS#12 file.
3. After installation and profile verification, look for the host in Signed Apps.
   Verify all five guests and their existing profiles before installing another guest.
4. Long-press an imported guest and choose **Install in Container with Apple ID**.
   The Store checks the host response, installation receipt, paired device, installed
   Apple-signed profile and local Keychain key. Signing reuses the host identity.
   Guests request no App IDs or separate installation slots.
5. Renew the host from Signed Apps or through the existing automatic refresh.
   Automatic refresh updates the profile only. Manual refresh can fall back to
   signing the archived host. The Store checks the installed profile because
   profile-only refresh leaves the original embedded expiration unchanged.

Apple error 7460 means there is an existing certificate or pending request.
When Apple explicitly refuses issuance, the native journal records that refusal.
Keep the certificate, select the existing test import, and use host setup again.
An unresolved request must first be checked in Apple ID signing settings.

If the profile expires, refresh from the Store before opening the host.
If a new profile excludes a previous guest signer, setup or renewal stops before
installing it. Keep the host installed. Recover the original identity or a profile
that includes the required signers. Migrating guests off a revoked signer is
outside this workflow. Never uninstall the host to resolve a mismatch.

The host and all guests share one iOS security context. Only the Store uses the
Apple ID session, device pairing and Keychain signing key.

## Automatic host renewal

Enable **Settings → Signing Options → Apple ID → Automatic Refresh** in the
dev Store. The switch applies to managed Apple ID apps. The host uses the same
background task, 48-hour window, cooldown and retry policy as other native apps.
The dev copy needs the owning account connected, a saved pairing and a usable
external tunnel when iOS grants background time.

Only the verified host row is eligible. Its team, original bundle ID, single
profile and saved guest signer list must agree with the receipt. Scheduled runs
use profile-only renewal. They cannot fall back to reinstalling the host,
issuing a certificate or provisioning individual guests. An incompatible
profile leaves the host in place for manual recovery.

The device receipt passed the offline scheduler check at 48 hours remaining
and was skipped one second earlier. The combined build receipt supersedes the earlier
manual renewal below. See [the current checkpoint](HANDOVER.md) for timing.
Actual execution depends on iOS.

## Device checks

The initial setup received Apple code 7460. Reuse Identity succeeded with the
original test signer. The verified receipt contained one component, the existing
host ID and an initial profile expiry of 2026-12-23 21:11:07 UTC. The Store saved
its renewal archive and icon. The white grid inside blue squares is the original
LiveContainer primary icon. The cached PNG matches the original artwork.

Manual Refresh on the installed host updated the profile UUID and advanced the
verified expiry to 2026-12-23 21:15:22 UTC. The signing timestamp, account scope
and executable identity stayed the same. All five guest bundle directories and
seven data profile directories retained their names and metadata. This validates
the profile-only path. Scheduled background execution was not observed.

After renewal, the tester confirmed **Install in Container with Apple ID** for
Guest Probe 1.1. The existing Guest Probe bundle was replaced at 21:16:33 UTC.
Its executable carried the host code identifier and the same signing certificate
as the renewed host. All three Guest Probe profile links and the default data
directory pointed to folders present before adoption. All five guest bundles and
seven profile directories remained present. The tester launched Guest Probe and confirmed
its existing data was preserved after replacement.

## Focused Mac checks

Run `bash ZagContainers/Tools/test-host-refresh.sh` for offline receipt and
scheduler checks. An optional path to the dev host's `installation.json` tests
the real receipt against a simulated clock. Keep device receipts outside git.
`bash scripts/test-zag-batch-policy.sh` and `bash scripts/test-zag-background-refresh.sh`
cover the shared scheduling and task lifecycle.

Run `ZAG_ZSIGN_BRANCH=HEAD ZAG_REAL_CERT_IPA=/dev/null bash scripts/test-zag-zsign-branch.sh`
on this worktree with the Containers Zsign commit checked out. Set
`ZAG_TEST_CONTAINER_HOST` to the signed Phase 3 test app directory to include the
original public profile acceptance and signer-loss checks. The simulated signing
tests use a throwaway authority. They cannot establish live Apple ID or refresh success.
