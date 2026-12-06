# Pairing cleanup evidence (`pairing-disposition-v1`) and retained outcome (`pairing-retained-v1`)

Status: **specification, receiver implemented, experimental.** The
architecture was approved with amendments (ChatGPT review of `25e6a23e`),
and those amendments are part of this specification.

Both extensions build on docs/PAIRING-HANDOFF-PROTOCOL.md (version 1) and
do not change any version 1 field.

The receiver is in:

- `Feather/Utilities/ZagPairingHandoff.swift`: `disposition(...)`,
  `cleanupPermitted(...)` and `setupOutcome(...)`;
- `ZagPairingHandoffReceiver.swift`.

`cleanupPermitted` and `setupOutcome` are reference implementations of the
desktop checks. The desktop (zLoader) implements its side separately.

## 1. Gating

- **Receiver:** cleanup evidence is compiled in only with
  `ZAG_PAIRING_CLEANUP_DEV`.
  - No committed build configuration sets it, and a source check enforces
    that.
  - Production and the internal Beta 6 candidate never advertise
    `pairing-disposition-v1`, so they never send evidence.
- **Desktop:** cleanup runs only with `ZAG_PAIRING_CLEANUP_DEV=1` and
  `native-install-dev`, as in docs/ZAG-PAIRING-FAILURE-NEGOTIATION.md.
- **Default:** both stay off until the physical acceptance in §7 passes on
  iOS 16 hardware.
- **Retained outcome:** this is not a cleanup feature and is not gated. It
  is negotiated by the desktop (§5).

## 2. Encoding rules (both extensions)

- JSON values must have the stated type:
  - **Booleans:** true or false. Not 0/1 and not strings.
  - **Integers:** no fraction.
  - **Strings:** JSON strings.
- **Digests:** exactly 64 lowercase hexadecimal characters, the SHA-256 of
  the stated bytes.
  - `hostIDDigest` is `sha256(UTF-8 HostID)`.
  - `requestSHA256` is `sha256(requestBytes)`, over the exact
    authenticated request payload bytes.
  - Uppercase digests are invalid; nothing is lower-cased before comparing.
- **Objects:** each must have exactly the listed keys.
  - A missing key, an extra key or a value of the wrong type makes the
    whole extension invalid.
  - `null` is written only where this document says so.
- **Authentication and freshness:** everything is inside an
  acknowledgement under the bootstrap HMAC with label `pairing-ack`.
  - The HMAC binds it to the bootstrap `id`.
  - The bootstrap `expires` limits it to one setup window.

## 3. Disposition evidence

### 3.1 Negotiation

The receiver appends `"pairing-disposition-v1"` to the request's `accepts`.
Then, and only then, it may add `disposition` to a `kept` or `rejected`
acknowledgement for that request. A desktop must ignore `disposition` if its
request did not advertise the capability. Older desktops ignore both the
token and the field (interop-tested against `a5566639`, `fffdd811` and
`d9b0fe8b`).

### 3.2 Format

```json
{"protocolVersion":1,"transaction":"<request transaction>","status":"kept",
 "installationVerified":false,
 "disposition":{"version":1,
   "requestSHA256":"<64 lowercase hex>",
   "candidate":{"hostIDDigest":"<64 lowercase hex>","state":"discarded"},
   "active":{"hostIDDigest":"<64 lowercase hex> | null","verifiedSession":true},
   "staged":false,"rollbackPending":false}}
```

Top-level keys are limited to the version 1 keys plus `disposition`.
`active.hostIDDigest` is always present, and is `null` when no pairing is
installed.

### 3.3 When the receiver writes it

The receiver writes evidence only if **every** condition below holds when
it writes the acknowledgement (`ZagPairingHandoff.disposition`). Otherwise it
omits `disposition`.

1. **Outcome.**
   - `status` is `kept`, or `rejected` with `reason` in `library-rejected`,
     `storage` or `busy`.
   - Never `device-rejected-pairing`, `device-mismatch`, `invalid-record`,
     `format` or `expired`.
   - Never `activated`, `staged`, `unchanged`, `declined` or `unsupported`.
2. **Candidate.**
   - The delivered record was opened and parsed for this request, so its
     digest is known.
   - The candidate is not the installed pairing.
   - No rollback copy exists (`pendingReplacement == false`), so a relaunch
     cannot bring it back.
3. **Store.**
   - Read directly from storage, not from a cache.
   - A pairing file exists exactly when a readable record exists. An
     unreadable file is not evidence of anything.
   - No transport operation is in progress (`transportBusy == false`).
4. **Previous pairing.** The rules depend on what the request reported in
   `current`:

   | Request `current` | Installed now (`active.hostIDDigest`) | `verifiedSession` |
   |---|---|---|
   | absent (no previous pairing) | must be `null` | must be `false` (nothing to verify) |
   | `verified: false` | must equal `current.hostIDDigest` | the result of a fresh session; either value is allowed |
   | `verified: true` | must equal `current.hostIDDigest` | must be `true`: a fresh lockdown session for the bootstrap UDID confirmed it after the outcome. If it cannot be confirmed now, **no evidence**. |

5. **Binding.**
   - `requestSHA256` is the digest of this request's exact bytes.
   - The acknowledgement carries this request's transaction.
   - The receiver keeps only the digest, the reported `current` and the
     candidate digest. None of these is secret.
   - The one-time key and the request bytes are still discarded as soon as
     the response is consumed.
6. **No concurrent pairing change.**
   - Every pairing change (install, replace, rollback, import, removal,
     identity binding) runs on the main actor.
   - The receiver makes the confirming session (its only suspension point).
     It then reads the store and writes the acknowledgement in one
     synchronous step, so nothing can change between the check and the
     evidence. A source check enforces this.
   - The session itself refuses (`busy`) if the installed record changed
     while it ran.

### 3.4 What the desktop must check before `Unpair`

All of these must hold (`ZagPairingHandoff.cleanupPermitted` is the
reference). Otherwise the desktop keeps the host and reports it.

- **HMAC and capability.**
  - The acknowledgement authenticates under `pairing-ack`.
  - Its request advertised `pairing-disposition-v1`.
  - Cleanup is enabled (§1).
- **Request binding.**
  - `transaction` is exactly the string from its request.
  - `requestSHA256` equals `sha256` of its own stored request bytes.
  - Evidence for any other request is a replay and is refused.
- **Outcome.**
  - `status`/`reason` are allowed by §3.3(1).
  - `kept` carries no reason.
  - `hostIDDigest` is absent, `null` or the candidate.
- **Candidate.**
  - `candidate.hostIDDigest` equals the digest of the record **it
    delivered** for this request.
  - `state == "discarded"`, `staged == false`, `rollbackPending == false`.
- **Active pairing.**
  - `active.hostIDDigest` is not the candidate.
  - It matches the table in §3.3(4) against **the desktop's own copy** of
    the request's `current`.
  - When `current.verified` was true, the desktop requires
    `verifiedSession == true`.
- **Format.** Exact keys and types, and `version == 1`.

Missing, malformed, contradictory or ambiguous evidence prevents cleanup.
Examples of contradictions:

- the candidate shown as active;
- `null` active although the request had a previous pairing;
- `verifiedSession` true with no pairing.

## 4. Desktop cleanup rules

These are binding on the desktop. The receiver cannot enforce them.

- **What may be unpaired.**
  - Only the dedicated host created inside `prepare_zag_pairing` for this
    request.
  - Only with the record still held in memory for this setup.
  - Never the macOS/usbmuxd system pairing, under any circumstances.
  - No generic Unpair command.
- **No stored keys.** Private pairing keys are never persisted for later
  cleanup. Once the setup ends, cleanup of that host is no longer possible
  from the desktop.
- **When cleanup never runs.**
  - Without valid evidence.
  - After a timeout, lost USB, cancellation, `unconfirmed`, `staged`,
    `activated` or `unchanged`.
  - After a failure notice (§5a of the protocol: no host was exported).
- **Attempts and reporting.**
  - One `Unpair` attempt.
  - Success is reported only on an explicit success reply.
  - A timeout, a lost reply or an error is reported as "cleanup outcome
    unknown, host may remain trusted", never as success, and is not retried
    with any other record.
- **Device check.** The connected device's UDID must still be the bootstrap
  UDID when `Unpair` is sent.

## 5. Retained outcome (`pairing-retained-v1`)

The goal is that a compatible desktop can tell apart:

- an existing pairing being retained;
- setup being declined;
- setup failing.

All three happen without a request, so the desktop creates no host.

**Negotiation.**

- The desktop adds `"pairingCapabilities": ["pairing-retained-v1"]` to the
  bootstrap.
- Without it, the receiver sends exactly the version 1 answer
  (`declined`, `transaction: null`).
- Older receivers ignore the bootstrap field.

**Format.** Request-less answers only:

```json
{"protocolVersion":1,"transaction":null,"status":"declined","installationVerified":false,
 "setupOutcome":"retained","retained":{"hostIDDigest":"<64 lowercase hex>","verified":true}}
```

`transaction` is `null` (or absent) and `status` is always `declined`, so
every desktop version accepts the answer.

| `setupOutcome` | Meaning | `retained` |
|---|---|---|
| `retained` | The user kept a working pairing. A session for the bootstrap UDID confirmed it immediately before the answer, and the digest is of that pairing. | required; `verified` must be `true` |
| `declined` | Not Now, or setup closed before a request. | absent |
| `failed` | Setup ended without a request reaching the desktop (the request could not be written). | absent |

**Rules.**

- **Desktop reading.** `ZagPairingHandoff.setupOutcome` is the reference.
  The outcome is read only on a request-less `declined` with exactly these
  keys. Anything else falls back to plain `declined`. The field is never
  combined with `disposition`.
- **No host.** A retained pairing creates no host, because no request is
  written.
- **Fresh confirmation.** Keeping a pairing re-confirms it with a session.
  If that session fails, the offer returns with the pairing shown as not
  confirmed, and nothing is sent.
- **Receiver-side failure without a request.** The receiver no longer writes
  a request-less `rejected`, which every desktop refused. With no request,
  the user can try again. Closing setup answers `failed` to a desktop that
  negotiated the extension, and sends nothing to older desktops (as before).

## 6. Tests

| Area | Coverage |
|---|---|
| **Receiver decision** (scripts/ZagPairingHandoffTests.swift) | Every condition in §3.3, including the three previous-pairing cases, the unreadable file, a pending rollback, a busy transport and every excluded status and reason. |
| **Desktop reference** | Accepts exact evidence. Refuses 31 single-field mutations (missing, wrong type, fraction, uppercase digest, wrong candidate, candidate active, wrong active pairing, `verifiedSession` false when required, staged, rollback pending, extra keys, other transaction, replayed digest, wrong status/reason, mixed extensions), a host it did not deliver, a request without the capability, and malformed JSON. |
| **Retained outcome** | Valid outcomes are read; invalid shapes fall back to `declined`. |
| **Interop** (`scripts/test-zag-pairing-zloader-interop.sh` against `a5566639`, `fffdd811`, `d9b0fe8b`) | The capability token, evidence and outcomes are accepted unchanged by desktops that predate them; request-less outcomes create no host. |
| **Source checks** | Gate unset in committed configuration, no suspension point before the evidence write, negotiation guards. |

## 7. Physical acceptance (required before enabling)

On an iOS 16 device with a verified previous pairing and a
`ZAG_PAIRING_CLEANUP_DEV` receiver build, paired with a desktop cleanup
build:

1. Request a new pairing, then answer Keep Current Pairing at the
   replacement question.
   - Evidence: `kept`, active = previous, `verifiedSession: true`.
   - The desktop unpairs the candidate.
   - The previous pairing and the Mac's own usbmuxd trust still work.
2. Force a replacement that cannot be confirmed (LocalDevVPN off during
   confirmation).
   - Result: `rejected/busy`, rollback, evidence.
   - Same checks as step 1.
3. Kill Zag Store between rollback and acknowledgement.
   - No acknowledgement and no unpair.
   - The previous pairing is restored at relaunch.
4. Disconnect USB before `Unpair`.
   - The desktop reports the outcome as unknown.
   - The host remains, and nothing else is touched.
5. A device with no previous pairing, `rejected/storage`.
   - Evidence with `null` active.
   - The desktop unpairs only the candidate.
