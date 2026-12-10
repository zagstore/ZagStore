# Mac trust changes (development)

Pair Device and Import Mac Trust File change the Mac's usbmuxd pair record for one USB device. `zag-usb` (native-install-dev) journals both in `native-usb/src/pairing_transaction.rs`, but they are different transactions because only one of them changes the device.

iOS keeps one trusted entry per computer, keyed by the Mac's SystemBUID. A new Pair from this Mac replaces that entry on the device, so the record the Mac had before stops working the moment the device accepts. Rolling the Mac record back after that would leave the Mac holding a record the device has already discarded.

## Common rules

- A complete record the device still accepts is never replaced (`already_trusted`). A working record that lacks the escrow bag, or uses the single-key layout of earlier zLoader pairings, is `incomplete`. Only that case, or a refused record, can offer Pair Device's "Replace Pairing?" confirmation. Only a definitive refusal (InvalidHostID, TLS refusal, record for another device, or no record) allows a change. A locked, disconnected, busy or timed-out device changes nothing (`unavailable`).
- One change per device at a time, across processes (`busy`). Journal files live in `~/Library/Application Support/Zag Loader/PairingTransactions` (0700 directory, 0600 files, keyed by a UDID digest). They hold the previous record and the candidate, which the same user can already read from usbmuxd.
- Success is reported only after a fresh lockdown session with the record the Mac now holds. Matching bytes or fingerprints are never treated as acceptance.
- An unresolved journal blocks trust export and dedicated Zag Store pairing. The next Pair/Import, opening Manage Pairing File, or the Zag Store signing handoff resolves it first. While the device cannot answer, the result is `recovery_pending` and the journal stays.
- Finder, Xcode and macOS write the same usbmuxd records and cannot be locked out. Every save first re-reads the live record and is skipped if it changed since the decision; the change is then decided again, up to three times, before the result becomes `recovery_pending`. A live record that is neither the previous record nor the candidate is never overwritten while it works, and Import never overwrites it at all. The result is `externally_replaced`. Pair Device may still save its candidate over a foreign record that the device refuses, because the candidate is then the device's actual trust. usbmuxd has no compare-and-swap, so a write in the milliseconds between that read and the save is only caught by the verification that follows.
- Unpair and DeletePairRecord are never sent. Apple ID sessions, certificates, provisioning profiles and other devices are not touched.

## Pair Device: forward recovery

1. `pairing-check` runs first. The app asks "Replace Pairing?" only when the current record is refused (`replacement_required`) or `incomplete`. It does not ask when a complete record works or the device cannot be checked.
2. The helper builds the complete candidate itself (`staged_pair.rs`, after idevice's own construction), including the private key, and writes it to the journal (`requested`) before the Pair request is sent.
3. Pair is sent. If the device refuses (`device-refused`, `device-locked`), nothing changed and the journal is removed. When the answer is lost (`device-unavailable`) or the Trust prompt is not answered in time (`trust-pending`), the candidate is examined:
   - if the device accepts it, it is kept;
   - if the device refuses it, the Mac record is returned to the previous bytes (`not_paired`);
   - if the device cannot answer, the outcome stays `recovery_pending`.
4. After acceptance, the candidate is rewritten with the device's escrow bag (`accepted`), saved to usbmuxd, and verified (`trusted`).
5. Recovery only ever moves forward. A journalled candidate that the device accepts is saved and kept:
   - `recovered_incomplete` when the accepted reply was never recorded, because the escrow bag is missing;
   - `committed` when it was recorded.

   If the device still accepts the previous record, the candidate was never taken (`not_paired`).
   
   The previous record is restored only when the device refuses the candidate, which means device trust did not change.

**Acceptance window.** The device can accept the Pair while the helper is stopped before writing the acceptance (step 3→4). The window cannot be closed: acceptance happens on the device and the reply can be lost in transit. Writing the full candidate before sending means the accepted record is never lost. The only data that can be missing is the escrow bag, which comes in the reply. A record recovered from state `requested` therefore has no escrow bag. Sessions, export and installation work without it, but some services need it while the device is locked. Pairing again from Zag Loader while the device is unlocked replaces it with a complete record. Host trust is recovered but the pairing is not complete, and it is never reported as complete. The user is told "Device trust was recovered, but the pairing is incomplete. Unlock the device and pair again. Existing pairing files may no longer work." `pairing-check` keeps reporting `incomplete` until it is repaired. Dedicated Zag Store pairing requires a fresh `already_trusted` check for the exact UDID, so it stays blocked until then.

## Import Mac Trust File: rollback

1. The candidate must start a session with this exact USB device first (`candidate_rejected` / `device-refused` otherwise). The live record is then re-read; a concurrent Finder trust that now works is kept.
2. The previous record and a journal (`saving`) are written, then the candidate is saved and verified (`trusted`).
3. If the saved candidate is refused, the previous record is written back and the device is asked again:
   - `rolled_back` only when the device accepts the restored record;
   - `previous_untrusted` when the device refuses it;
   - `recovery_pending` when the device cannot answer;
   - `not_confirmed` when there was no previous record.

   Import never changes device trust, so this rollback is always safe.

## Record layout and macOS compatibility

Pair Device writes records with the layout macOS itself creates (`staged_pair.rs`):
- **Root certificate:** self-signed, with its own RSA-2048 key; `CA:TRUE` (critical) and a subject key identifier.
- **Host and device certificates:** both issued by the root. The host certificate has its own key. Each has `CA:FALSE` (critical), a subject key identifier, and Digital Signature + Key Encipherment (critical).
- **All certificates:** SHA-1 with RSA, serial 0, empty names, ten-year UTCTime validity.
- **Keys:** PKCS#8 PEM.

The DER structure of all three certificates matches a macOS-created record element for element.

Earlier zLoader records used idevice's layout:
- one key for root and host;
- a device certificate named `CN=Device`, marked as a CA and claiming to be self-issued;
- a validity of about 3,346 years.

The device accepts that layout. macOS MobileDevice does not: on 2026-12-10, `AMPDevicesAgent` and `xcodebuild` each failed `StartSession` with `kAMDInvalidResponseError`, and Xcode then paired again, replacing the zLoader trust. An in-memory Security.framework evaluation shows the difference: the host and device certificates chain to the root (length 2) for macOS and new zLoader records, but not for the old layout (length 1).

The session result is the signal to check, not the trust log. `trustd` logs `RSA signature verification failed, no match` and `trustevaluationagent` logs `Trust evaluate failure` on every MobileDevice connection, also with records macOS created itself, whose sessions succeed. Only the reported failure set differs: the old layout produced `[leaf MissingIntermediate OtherTrustValidityPeriod ServerAuthEKU]`, while macOS records and the new zLoader records both produce `[leaf MissingIntermediate NonEmptySubject OtherTrustValidityPeriod ServerAuthEKU SignatureHashAlgorithms]`.

Native delegation was considered. MobileDevice ships with macOS and exports `AMDevicePair`, but it is private API, and it saves the record only after the device accepts. That would lose the ability to write the complete candidate before Pair is sent. Zag Loader therefore generates the records itself.

Dedicated Zag Store pairing (separate SystemBUID, delivered to the device, never read by macOS) is unchanged.

## Test-only fault injection

The `pairing-fault-injection` feature, built into `target/fault`, adds `ZAG_PAIRING_FAULT` and `pairing-identity`. Release helpers are built without it, and the candidate audit checks that no fault strings are present.

Validated by unit tests (`cargo test --features native-install-dev`, `test_pairing_extensions.py`). Import interruption, timeout, rollback, lock and recovery were also checked over USB on an iPhone 8 with the device's own working record, so device trust never changed.
