# Proposal: authenticated evidence for post-transfer host cleanup

Status: **proposal only, not implemented**. This is a protocol change, so it
must be agreed with the desktop (zLoader) before either side builds it. It
extends docs/PAIRING-HANDOFF-PROTOCOL.md, and follows zLoader
docs/ZAG-LOADER-PAIRING-RELEASE-REVIEW.md and
docs/ZAG-PAIRING-FAILURE-NEGOTIATION.md (d9b0fe8b), which say:

- an acknowledgement alone is not proof that a host is safe to unpair;
- reuse and post-delivery cleanup need separate authenticated receiver
  evidence.

## Problem

Each request makes the Mac pair a new dedicated host. If the app ends up not
using it (`kept`, `rejected` after a rolled-back replacement), the device
keeps trusting a host nobody uses. The Mac holds the only copy of that
host's record and could `Unpair` it. It must never unpair a host the app may
still use, or one that a pending rollback could bring back.

Version 1 acknowledgements cannot rule this out. `kept` does not say whether
the candidate was ever installed, and `rejected` does not say whether the
rollback completed.

## Proposed capability: `pairing-disposition-v1`

The app adds `"pairing-disposition-v1"` to `accepts`. Only then may the Mac
look for, and act on, a disposition. Old Macs ignore the token, and old apps
never send a disposition.

The evidence goes in the existing acknowledgement, under the same
`pairing-ack` label and transaction. One new optional field is added, so the
file and label set are unchanged. Every current Mac reads acknowledgement
fields by name, so an unknown field is ignored.

```json
"disposition": {
  "requestSHA256": "<lowercase hex SHA-256 of requestBytes>",
  "candidate": {"hostIDDigest": "<sha256(HostID) of the delivered record>", "state": "discarded"},
  "active": {"hostIDDigest": "<sha256(HostID) of the installed record, or null>", "verifiedSession": true},
  "staged": false,
  "rollbackPending": false
}
```

### What the app asserts, and when it may send it

The app writes `disposition` only with `status` `kept` or `rejected`, and only
after all of these hold at the moment it writes:

1. **Candidate gone.**
   - The installed pairing file's HostID is not the candidate.
   - No rollback copy exists (`hasPendingReplacement == false`).
   - No other stored record references the candidate.
   - The candidate's clear bytes have been zeroed.
2. **Previous pairing restored.**
   - `active.hostIDDigest` equals the request's `current.hostIDDigest`, or
     null when the request had no `current`.
   - When the request reported `verified: true`, a lockdown session after
     the rollback confirmed the restored pairing for the bootstrap UDID
     (`verifiedSession: true`).
   - If the restored pairing cannot be confirmed now, the app sends no
     disposition.
3. **Bound to the request.** The disposition carries the transaction (in the
   acknowledgement) and the SHA-256 of the exact `requestBytes`, as the
   failure notice does.
4. **Known candidate.** If the record could not be parsed, there is no
   candidate digest, so the app sends no disposition.

If any check fails or is unknown, the app omits `disposition`. Omission
always means "do not unpair".

### What the Mac checks before `Unpair`

All of the following must hold, or the Mac keeps the host and only reports
it:

- **Capability.** The capability was advertised, and the acknowledgement
  authenticates and matches the transaction and `requestSHA256`.
- **Status.**
  - `status` is `kept`, or `rejected` with a reason other than
    `device-rejected-pairing`.
  - The Mac never acts on `activated`, `unchanged`, `staged`, `declined`,
    `unsupported`, a timeout, a lost USB connection, a cancellation or
    `unconfirmed`.
- **Candidate.**
  - `candidate.hostIDDigest` equals the digest of the record the Mac
    delivered (`expected_digest`).
  - `candidate.state == "discarded"`, `staged == false` and
    `rollbackPending == false`.
- **Active pairing.**
  - `active.hostIDDigest` is not the candidate.
  - It equals the request's `current.hostIDDigest`, or both are null.
- **Device and timing.**
  - The connected device's UDID is still the bootstrap UDID.
  - The bootstrap is still valid.
- **Scope of the `Unpair`.**
  - It uses only the dedicated record created inside `prepare_zag_pairing`
    for this request.
  - It never touches the usbmuxd/system record.
  - It is never a generic Unpair command.
  - Nothing is cached after it; no persistent private-key cache.
- **Single attempt.**
  - One attempt only.
  - If its result is unknown, the host is left in place and reported. It is
    not retried with another record.

## Why this is safe

- **Authenticity.** Only the app can produce the disposition: it is under
  the bootstrap HMAC and bound to the exact request. A replayed
  acknowledgement from another request fails the digest check.
- **The candidate cannot come back.**
  - It is in neither the active file nor a rollback copy.
  - A relaunch rolls back only a pending replacement, and there is none.
  - The restored pairing was live-checked, so the device is not left
    without a working pairing because of the `Unpair`.
- **Fails closed.** Every unknown leaves the host in place, which is today's
  behaviour.

## Not covered

- **Hosts from earlier runs, or after `activated`.** These need the user to
  act on the device. A planned app control could remove "Zag Loader hosts no
  longer in use", but only for the installed record's own host and only on
  the device itself.
- **Request-less retention message.** A Mac could say "Existing pairing
  retained" instead of "Pairing transfer declined" for the request-less
  `declined` the app sends from Keep Current Pairing. That would take an
  optional `retained: {"hostIDDigest", "verified"}` field, under the same
  capability negotiation. The proposal leaves it optional because
  `declined` already prevents any host creation.

## Tests either side would need

- **Mutations.** Each field missing, mismatched or false, and any status
  outside the allowed set, means no unpair.
- **Replay.** A disposition from another request is rejected.
- **App interruption.** If the app stops between rollback and
  acknowledgement, there is no disposition and no unpair.
- **USB interruption.** A USB drop before the `Unpair` leaves the host in
  place, with no retry using another record.
- **Physical test.** On iOS 16 hardware, after cleanup the device still
  trusts the Mac's own usbmuxd host and the restored pairing.
