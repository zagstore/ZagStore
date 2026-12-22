# Store shell suites failing before the recovery

These 57 `scripts/test-zag-*.sh` scripts fail both on the reconstructed Build 83 tree and on a pristine `59df8637` worktree (17 Dec, with the 17 Dec LiveContainer). They predate Builds 65–83 and the recovery, so they are tracked here and kept apart from Build 84 regressions.

Logs: `~/Documents/ZagRecovery/test-logs-build83/` (Build 83) and `~/Documents/ZagRecovery/test-logs-baseline-59df8637/` (baseline). The cause column shows the first error class in the Build 83 log.

A Build 84 change must not add a script to this list. Any script that starts passing should be removed from it.

| Script | First failure |
|---|---|
| `test-zag-account-activity` | ASSERT:AssertionError |
| `test-zag-account-transfer-diagnosis` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-activity-report` | ASSERT:AssertionError |
| `test-zag-app-language` | COMPILE: has no member 'resourceIdentifiers'; |
| `test-zag-apple-accounts-ui` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-apple-accounts` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-apple-bridge` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-byoc-handoff-lanes` | OTHER:SKIP: the Build 70801 source is not at /private/tmp/zag-store-test-70801.qxme4Vun/source (set ZAG_70 |
| `test-zag-byoc-handoff` | OTHER:scripts/test-zag-byoc-handoff.sh: line 10: A: unbound variable |
| `test-zag-certificate-entitlement-policy` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-compiled-localisation` | OTHER:scripts/test-zag-compiled-localisation.sh: line 102: 18401 Illegal instruction: 4  "$WORK/tests" "$B |
| `test-zag-deep-links` | ASSERT:AssertionError |
| `test-zag-developer-account` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-developer-services` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-device-link` | ASSERT:FAIL  no production call site uses the loopback address |
| `test-zag-devices-activity` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-existing-account` | OTHER:fatal: not a valid object name: zag-free-account-signing |
| `test-zag-first-launch-report` | SIM:PASS  no device identifiers or location |
| `test-zag-free-account-authentication` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-free-account-e2e` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-free-account-keychain` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-free-account-release-binary` | OTHER:Print: Entry, ":CFBundleExecutable", Does Not Exist |
| `test-zag-free-account-sign-in-ui` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-free-account-sign-in` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-free-account-signing` | ASSERT:FAIL: Signing handlers differ from Beta 1 checkpoint |
| `test-zag-g5-experiment-binary` | OTHER:scripts/test-zag-g5-experiment-binary.sh: line 13: 1: Feather.app |
| `test-zag-g5-experiment` | OTHER:fatal: not a valid object name: zag-free-account-signing |
| `test-zag-import-integrity` | COMPILE: has no member 'historicalSelection'; cannot find 'ZagHistoricalDownloadReceipt'; |
| `test-zag-install-control-taps` | SIM:No booted iPhone simulator; set SIMULATOR_ID |
| `test-zag-launch-resilience` | ASSERT:FAIL  iPhone stays portrait-only |
| `test-zag-onboarding` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-package-guard` | OTHER:scripts/test-zag-package-guard.sh: line 20: 1: normal Release Feather.app |
| `test-zag-pairing-handoff` | ASSERT:FAIL  nothing is requested before the user agrees |
| `test-zag-pairing-interface` | ASSERT:AssertionError |
| `test-zag-pairing-notification` | OTHER:IndexError: list index out of range |
| `test-zag-personal-translations` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-post-update-ab` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-self-update-integrity` | SIM:No booted iPhone simulator; set SIMULATOR_ID |
| `test-zag-self-update-profile-continuity` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-source-recognition` | OTHER: |
| `test-zag-sources-menu` | OTHER:ValueError: substring not found |
| `test-zag-stable-channel-migration` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-translation-manifest` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-trollstore-handoff` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-trollstore-local-archive` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-trollstore` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-up-to-date-presentation` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-update-card-status` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-update-card-taps` | SIM:No booted iPhone simulator; set SIMULATOR_ID |
| `test-zag-update-choreography` | SIM:No booted iPhone simulator; set SIMULATOR_ID |
| `test-zag-update-morph` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-update-presentation` | OTHER:IndexError: list index out of range |
| `test-zag-update-progress-and-message` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-update-transfer-presentation` | COMPILE: cannot find 'ZagAppLanguage'; |
| `test-zag-v2-vector-conformance` | ASSERT:FAIL  python3 lacks the cryptography package; install it or set PYTHON |
| `test-zag-zsign-branch` | OTHER:fatal: not a valid object name: zag-free-account-signing |
| `test-zag-zsign-real-certificate` | OTHER:SKIP: ZAG_REAL_APP is not set |
