# Dedicated pairing release review — desktop follow-up

This is a proposal for coordination with the iOS receiver, not a new wire
protocol or authorization to remove trust records.

## Record validation

Require RootPrivateKey and WiFiMACAddress in addition to the existing
certificate, key and identity fields. The pinned native library serializes
these as plist data and string respectively. Validate the whole record shape
before sealing; the native live session and exact UDID remain mandatory.
No payload changes.

## Host lifecycle

A final authenticated `kept` or `rejected` acknowledgement alone is not proof
that a host is safe to unpair unless the receiver guarantees that rollback
completed and no staged/active record refers to it. Do not unpair on timeout,
lost USB, cancellation, staged status or ambiguous receipt. Do not delete or
replace system usbmuxd trust. Investigate a dedicated-host-only Unpair request
using the candidate identity and confirm the original host is still trusted.
Require actual-device tests before enabling cleanup. No persistent copy of
pairing private keys merely to enable reuse. A verified existing pairing
should be retained by default, with explicit replacement consent before
creating a new host; agree receiver UX and request semantics first.

## Failure delivery

Proposed backwards-compatible capability negotiation: add an optional
receiver-advertised failure format to the existing accepts array. Only when
both sides support it, send a transaction-bound authenticated terminal
failure with a small allowlisted reason (no native error, credential,
record or identifier disclosure). Bind it to the exact request and existing
bootstrap, validate the original USB target and deadline, and ensure the
receiver clears the ephemeral key and ends waiting. Older peers retain
current behavior. Agree exact format, HMAC label and acknowledgement
semantics with Claude before implementing either side.

## Acceptance

No production enablement until fresh pairing, refusal, keep, replacement,
staged activation, USB interruption and independent renewal are validated
on iOS 16 hardware. Preserve the original Mac trust and existing manual
pairing in every path.
