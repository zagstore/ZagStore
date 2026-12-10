# Zag Store Unified Release Workflow

## Requirements

- Authenticated GitHub CLI
- SSH access through the zagstore alias
- Server sudo access
- Python environment at ~/.venvs/zagstore-release
- Installed server staging and activation utilities
- Trusted Ed25519 release public key

## Releases and channels

A release's classification (Stable or Beta) is separate from the channel that
delivers it. `ops/releases/zag_release_identity.py` defines the names:

| | Stable 1.0.1 (10) | Beta 9, 1.0.0 (90010) |
|---|---|---|
| Tag | `v1.0.1` | `v1.0.0-beta.9` |
| Asset | `ZagStore-1.0.1.ipa` | `ZagStore-1.0.0-beta.9.ipa` |
| GitHub prerelease | no | yes |
| Signed manifests | `v2/stable.json` and `v2/beta.json` | `v2/beta.json` only |
| Registry entries | `channels.stable` and `channels.beta` | `channels.beta` |

Stable subscribers only ever receive stable releases. Beta subscribers
receive betas and stable releases. Each channel keeps its own sequence floor
in installed apps; a sequence never goes down.

## Publish a release

All steps verify before acting and need typed confirmation for changes.

    P=~/.venvs/zagstore-release/bin/python; T=ops/releases/zag-release-unified.py
    $P $T create-release --ipa ZagStore-1.0.1.ipa --notes release-notes-github.md
    $P $T prepare --stage STAGE --ipa ZagStore-1.0.1.ipa --notes release-notes-in-app.md
    $P $T sign --stage STAGE               # at deployment time; rechecks the live floors
    $P $T activate --stage STAGE           # website, BYOC and approval registry
    $P $T publish-manifest --stage STAGE stable
    $P $T publish-manifest --stage STAGE beta
    $P $T post-check --stage STAGE

Betas add `--beta N`. Server tools: `zag-production-activate.py` (run by
`activate`), `zag-production-reconcile.py` (legacy current.json),
`zag-plugin-release-classification.py` (installer label) and
`zag-official-source-sync.py`; all use `/usr/local/lib/zag-release/zag_release_identity.py`.

## Validate a published release

    bash ops/releases/zag-release-unified.sh beta --dry-run
    bash ops/releases/zag-release-unified.sh stable --dry-run

Tests: `test-public-release-policy.py`, `test-release-activation.py` and
`test-stable-release-infrastructure.py FIXTURES FINAL_IPA BETA9_IPA`.

## Public release numbering gate (mandatory)

Before anything is published, and again before deployment:

python3 ops/releases/zag-public-release-policy.py --beta N \
    --ipa ZagStore-<version>-beta.N.ipa --payload <signed envelope or payload> \
    --previous-payload <currently published envelope> \
    [--website current.json] [--source source.json] [--github-release release.json]

- Beta N is CFBundleVersion N. Internal candidate numbers (such as 900xx)
  are never public: candidates are identified by file name, Git revision
  and provenance, and are rebuilt with the public number before release.
- The release must be newer than the published one under the rule installed
  apps use (marketing version, then build), or they will not offer it.
- Signed sequences strictly increase; a renewal keeps version, build and
  SHA-256. Anything else needs an owner-approved entry in
  zag-release-exceptions.json.
- The NOTE lines list which published Betas will be offered the release in
  the app. zag-release-unified.py runs the same gate.

Tests: python3 ops/releases/test-public-release-policy.py

Beta 9 (1.0.0 build 90010) was published by one-off scripts that pinned the
expected build to 90010 instead of using this workflow, so no numbering rule
applied. See docs/BETA10-RELEASE-NUMBERING-RECOVERY.md.

## Deployment protections

- Pinned Ed25519 signature verification.
- Manifest expiry and channel validation.
- GitHub release and asset digest verification.
- IPA checksum and application identity validation.
- Version-aware downgrade rejection.
- Immutable checksum-addressed IPA staging.
- Concurrent deployment protection.
- Signing activity checks.
- Deployment backups and rollback on caught failures.
- Dynamic website release number and publication date.
- Idempotent handling of an already deployed release.

## Server utilities

/usr/local/sbin/zag-stage-release
/usr/local/sbin/zag-activate-release

## Validation baseline

Beta 5 - 27 November 2026

Verified:
- Cryptographic smoke tests.
- Published manifest verification.
- GitHub asset verification.
- IPA validation.
- Dry run.
- Live preview and production page verification.
- Already-deployed release handling.
- Server utility installation and syntax validation.

Isolated regression tests passed:
- Successful synthetic Beta 6 activation.
- Preview failure rollback.
- Production failure rollback.
- Signing worker restart failure rollback.
- Busy signing worker rejection.
- Downgrade rejection.
- New version with reset build number.
- Remote staging path validation.

Run regression tests:
python3 ops/releases/test-release-activation.py

Outstanding:
- End-to-end activation of a newer release.
- Exclusive coordination with incoming signing jobs.
- Independent server-side manifest signature verification.
- Verification of all approved records during idempotency checks.
- Recovery from abrupt process termination or power loss.

Do not treat these outstanding items as tested.

## Design policy

Release deployment must not change website layout,
typography, colours, animations or unrelated components.

Private signing keys must never be committed or uploaded.
