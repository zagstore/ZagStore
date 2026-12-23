# Controlled physical validation: -29004 authentication device recovery (Windows)

Status (23 Dec 2026): **pending, not executed.** Automated regression coverage
was accepted: engine tests (success, failed or unverifiable backup,
interruption at both points, repeated attempts, account isolation, real DPAPI
store), Windows logic tests (offered once, only after the engine's signal),
and the installed smoke test of the packaged `adi-recover` mode.

Use this procedure only for troubleshooting a real -29004 report, or to finish
the pending validation. Run each script with Zag Loader closed. Every script is
one self-contained block that stops at the first failed check and prints
`STOPPED:`. None of them touches certificates, other Apple IDs, backups or
macOS. Everything replaced is moved aside, never deleted.

| Step | Action | Script (this folder) | Expected |
|---|---|---|---|
| 1a | Snapshot every encrypted record (hashes only) | Snapshot-Credentials.ps1 | `SNAPSHOT: …` (note the folder) |
| 1b | Copy the working ADI profile and session | Preserve-AccountState.ps1 | `PRESERVED … Preserved-<time>` |
| 2 | Verify both copies against their manifest and the active records | Inspect-AccountPersistence.ps1 | both `True/True` for the new folder |
| 3a | In Zag Loader: ⋯ → **Sign Out** (not Forget), then quit | — | account stays listed, signed out |
| 3b | Make the original profile active (explicit folder, `RESTORE`) | Restore-AdiProfile.ps1 | `RESTORED …`; session unchanged |
| 4 | Sign in **once** | — | -29004 → step 5. Success → record "did not reproduce". Other error → stop, Copy Diagnostics, return |
| 5 | Confirm **Set Up New Authentication Device**, accept the ADI dialog, password, 2FA, Copy Diagnostics | — | `New authentication device ready…`, then signed in |
| 6a | Signed in; Check App IDs without a password; still signed in after a restart; other Apple IDs unchanged | — | as stated |
| 6b | Compare with the snapshot | Verify-AdiRecovery.ps1 | see below |
| Return | Optional: back to the validated state | Restore-PreservedState.ps1 | `RESTORED …` |

Step 5 note: the offer opens over the window, and starting recovery replaces
the failed attempt's diagnostics. Confirm directly to keep to one attempt with
the original profile. Alternatively, cancel, Copy Diagnostics, restart and sign
in once more; that costs a second attempt.

Verify-AdiRecovery after recovery: 0 other records changed; exactly 1 new
other record (the encrypted archive); archive index present and new; ADI
profile and session changed; the active profile is neither the original nor
a preserved one; the original is still in its ADI-backup folder. If -29004 did
not reproduce: 0 new records, no index, and the active profile is the original.

Limits: one recovery per Apple ID per 24 h, at most 5 archives. At the limit
recovery is refused and nothing is deleted.
