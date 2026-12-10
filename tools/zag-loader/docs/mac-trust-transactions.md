# Mac trust changes (development)

Pair Device and Import Mac Trust File change the Mac's usbmuxd pair record for one USB device. `zag-usb` (native-install-dev) journals both in `native-usb/src/pairing_transaction.rs`, but they are different transactions because only one of them changes the device.

iOS keeps one trusted entry per computer, keyed by the Mac's SystemBUID. A new Pair from this Mac replaces that entry on the device, so the record the Mac had before stops working the moment the device accepts. Rolling the Mac record back after that would leave the Mac holding a record the device has already discarded.

## Common rules

- A record the device still accepts is never replaced (`already_trusted`). Only a definitive refusal (InvalidHostID, TLS refusal, record for another device, or no record) allows a change. A locked, disconnected, busy or timed-out device changes nothing (`unavailable`).
- One change per device at a time, across processes (`busy`). Journal files live in `~/Library/Application Support/Zag Loader/PairingTransactions` (0700 directory, 0600 files, keyed by a UDID digest). They hold the previous record and the candidate, which the same user can already read from usbmuxd.
- Success is reported only after a fresh lockdown session with the record the Mac now holds. Matching bytes or fingerprints are never treated as acceptance.
- An unresolved journal blocks trust export and dedicated Zag Store pairing. The next Pair/Import, opening Manage Pairing File, or the Zag Store signing handoff resolves it first. While the device cannot answer, the result is `recovery_pending` and the journal stays.
- Unpair and DeletePairRecord are never sent. Apple ID sessions, certificates, provisioning profiles and other devices are not touched.

## Pair Device: forward recovery

1. `pairing-check` runs first. The app asks "Replace Pairing?" only when the current record is refused (`replacement_required`). It does not ask when the record still works or the device cannot be checked.
2. The helper builds the complete candidate itself (`staged_pair.rs`, after idevice's own construction), including the private key, and writes it to the journal (`requested`) before the Pair request is sent.
3. Pair is sent. If the device refuses (`device-refused`, `device-locked`), nothing changed and the journal is removed. When the answer is lost (`device-unavailable`) or the Trust prompt is not answered in time (`trust-pending`), the candidate is examined:
   - if the device accepts it, it is kept;
   - if the device refuses it, the Mac record is returned to the previous bytes (`not_paired`);
   - if the device cannot answer, the outcome stays `recovery_pending`.
4. After acceptance, the candidate is rewritten with the device's escrow bag (`accepted`), saved to usbmuxd, and verified (`trusted`).
5. Recovery only ever moves forward. A journalled candidate that the device accepts is saved and kept:
   - `completed` when the accepted reply was never recorded;
   - `committed` when it was recorded.
   
   The previous record is restored only when the device refuses the candidate, which means device trust did not change.

**Acceptance window.** The device can accept the Pair while the helper is stopped before writing the acceptance (step 3→4). The window cannot be closed: acceptance happens on the device and the reply can be lost in transit. Writing the full candidate before sending means the accepted record is never lost. The only data that can be missing is the escrow bag, which comes in the reply. A record recovered from state `requested` therefore has no escrow bag. Sessions, export and installation work without it, but some services need it while the device is locked. Pairing again from Zag Loader while the device is unlocked replaces it with a complete record. The user is told "An interrupted pairing was completed. Existing pairing files for this device may no longer work."

## Import Mac Trust File: rollback

1. The candidate must start a session with this exact USB device first (`candidate_rejected` / `device-refused` otherwise). The live record is then re-read; a concurrent Finder trust that now works is kept.
2. The previous record and a journal (`saving`) are written, then the candidate is saved and verified (`trusted`).
3. If the saved candidate is refused, the previous record is written back and the device is asked again:
   - `rolled_back` only when the device accepts the restored record;
   - `previous_untrusted` when the device refuses it;
   - `recovery_pending` when the device cannot answer;
   - `not_confirmed` when there was no previous record.

   Import never changes device trust, so this rollback is always safe.

## Records created by Pair Device and Apple tools

Records created by Pair Device use one RSA key as both root and host key, as idevice does. Records created by macOS use a separate root CA key and host key. On 2026-12-10 an iPhone 8 on iOS 16.7 accepted a Zag-created record over a lockdown session. A later `xcodebuild` on the same Mac failed to start a session with it (`kAMDInvalidResponseError`) and re-paired the device, replacing the Zag-created trust. The cause is not proven. Until Pair Device writes Apple-layout records, Xcode or Finder may silently replace trust created by Pair Device. That also invalidates pairing files exported from it. Import Mac Trust File and dedicated Zag Store pairing (a separate SystemBUID) are not affected.

## Test-only fault injection

The `pairing-fault-injection` feature, built into `target/fault`, adds `ZAG_PAIRING_FAULT` and `pairing-identity`. Release helpers are built without it, and the candidate audit checks that no fault strings are present.

Validated by unit tests (`cargo test --features native-install-dev`, `test_pairing_extensions.py`). Import interruption, timeout, rollback, lock and recovery were also checked over USB on an iPhone 8 with the device's own working record, so device trust never changed.
