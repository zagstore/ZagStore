# Mac trust replacement (development)

Pair Device and Import Mac Trust File change the Mac's usbmuxd pair record for one USB device. `zag-usb` (native-install-dev) makes that change a recoverable transaction in `native-usb/src/pairing_transaction.rs`:

- A record the device still accepts is never replaced. Only a definitive answer (InvalidHostID, TLS refusal, record for another device, or no readable record) allows replacement; locked, disconnected, timed-out or unknown answers change nothing (`unavailable`).
- The candidate must start a session with the exact USB device first (`candidate_rejected` otherwise). The live record is re-read immediately before the save; a concurrent Finder trust that now works is kept.
- Before the save, the previous record and a journal are written to `~/Library/Application Support/Zag Loader/PairingTransactions` (0700 directory, 0600 files, keyed by a UDID digest; the journal holds only identity digests). The same user can already read the record from usbmuxd, so this adds no exposure. One operation per device at a time (`busy`).
- After the save the live record is verified: the verified candidate commits (`trusted`); otherwise the previous record is restored and re-read (`rolled_back`). With no previous record nothing is deleted (`not_confirmed`). Unpair and DeletePairRecord are never sent.
- If the helper is interrupted, the next Pair/Import, opening Manage Pairing File (`recover-pairing`), or the Zag Store signing handoff (modern and iOS 16 dedicated pairing) resolves the journal first. While the device cannot answer, the journal stays (`recovery_pending`) and dedicated pairing and trust export are refused.
- An existing record that does not parse is unusable and cannot be backed up; replacing it cannot be rolled back.

Apple ID sessions, signing certificates, provisioning profiles, the on-device Zag Store pairing and the Zag Store handoff protocol are not touched. Validated by unit tests (`cargo test --features native-install-dev`, `test_pairing_extensions.py`); on-device replacement, rollback and interruption checks over USB are still required.
