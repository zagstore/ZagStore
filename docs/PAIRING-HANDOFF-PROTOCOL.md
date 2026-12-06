# Desktop pairing delivery: protocol v1

Status: implemented on both sides.

- **Zag Store:** branch `claude-ios16-legacy-restoration`. Its reference
  implementation of the Mac side is `seal` in
  `Feather/Utilities/ZagPairingHandoff.swift`, exercised by
  `scripts/ZagPairingHandoffTests.swift`.
- **Zag Loader** (formerly zLoader): branch `claude-apple-auth-phase-c`,
  reviewed at `a5566639` and `fffdd811` (sender unchanged between them), opt-in only
  (`ZAG_PAIRING_HANDOFF_DEV=1` and the `native-install-dev` helper). It
  pairs a dedicated host and never exports the Mac's own record.
- **Cross-check:** `scripts/test-zag-pairing-zloader-interop.sh [REVISION]`
  runs Zag Loader's real `pairing_exchange` and sealing helper against Zag
  Store's receiver code on a simulated device.

This document is the contract.

## Purpose and scope

During Signing Setup, the Mac that installed Zag Store can also deliver the
device's **lockdown pair record**. After that, Zag Store installs and renews
apps on its own, through LocalDevVPN.

- **Transport:** used only on iOS/iPadOS 16. Devices on iOS 17 and later pair
  on the device (RPPairing) and answer `unsupported`.
- **Channel:** extends the existing USB Signing Setup channel
  (`ZagSetupBootstrap.json`). It does not replace it.
- **Requirements:** none of SideStore, iLoader, AppTesters or a paid developer
  membership.

## 1. Capability

Add one optional field to the existing bootstrap JSON that the Mac writes to
`Library/Caches/ZagSetupBootstrap.json`:

```json
"pairingTransfer": 1
```

The value is the highest pairing protocol version the Mac supports. If it is
missing, or `0`, Zag Store never asks for a pairing. Older Zag Store builds
ignore the field.

Optionally, `"pairingCapabilities": ["pairing-retained-v1"]` tells Zag Store
the Mac reads the request-less outcome extension
(docs/PAIRING-CLEANUP-EVIDENCE.md §5). Unknown entries are ignored.

All existing bootstrap fields, checks and the 600-second lifetime are
unchanged. The Mac must also have read access to `ZagPairingRequest.json` and
`ZagPairingAcknowledgement.json`, and write access to `ZagPairingResponse.json`,
in the app container. In `native-usb/src/app_container.rs` the allow-list
currently permits only the four setup files, so it must be extended to these
three exact paths.

## 2. Files (app container, `Library/Caches/`)

| File | Writer | HMAC label | Contents |
|---|---|---|---|
| `ZagPairingRequest.json` | Zag Store | `pairing-request` | Request (§4) |
| `ZagPairingResponse.json` | Mac | `pairing-response` | Sealed response (§5) |
| `ZagPairingResponse.json` | Mac | `pairing-failure` | Failure notice (§5a), only if the request advertises `pairing-failure-v1` |
| `ZagPairingAcknowledgement.json` | Zag Store | `pairing-ack` | Acknowledgement (§6) |

Every file uses the existing wire wrapper with the bootstrap `secret` and
`id`:

```text
wire = JSON {"payload": base64(payload), "tag": base64(HMAC-SHA256(secret, input))}
input = "Zag Store USB setup v1\n" + id + "\n" + label + "\n" + payload
```

This is exactly `mac()` and `wrap()` in `handoff.py`, with the labels above.

**Size limits:**

| Item | Limit |
|---|---|
| `payload` | 65,536 bytes |
| whole wire file | 98,304 bytes |
| pair record (plist) | 32,768 bytes |

The identity labels keep their existing 16 KB / 24 KB limits.

**Partial writes:** Zag Store ignores a response that does not authenticate
yet, because it may still be arriving. It consumes (deletes) the file only
once its HMAC verifies. The current in-place AFC write and readback is
therefore acceptable.

## 3. Sequence

1. The Mac writes the bootstrap with `pairingTransfer: 1`. The Apple ID and
   identity steps run as today.
2. When Signing Setup opens:
   - On iOS 17 or later, Zag Store writes an acknowledgement `unsupported`
     with `transaction: null`.
   - Otherwise, after the identity step finishes (`imported`, `verified`,
     `existing`, or the identity step failed), Zag Store offers the pairing.
     If a pairing is already installed, it is first confirmed with one live
     lockdown session for the bootstrap UDID.
3. On iOS 16 the user chooses:
   - **No pairing installed:** "Use Pairing from This Mac" or "Not Now".
   - **A working (just confirmed) pairing is installed:** "Keep Current
     Pairing" is the default. It writes acknowledgement `declined` with
     `transaction: null` and no request, so the Mac creates no host. (Every
     Mac version accepts only `declined` and `unsupported` without a
     transaction, so `kept` cannot be used here.) "Request a New Pairing…"
     needs an explicit confirmation that the Mac will create a new trusted
     host, before the request is written.
   - **A pairing is installed but not confirmed now:** "Check Again",
     "Request a New Pairing…" (same confirmation) or "Not Now".
   - **Not Now**, or closing setup: acknowledgement `declined`, `transaction: null`.
   - Requesting writes a request and waits until
     `min(bootstrap.expires, now + 600)`.
4. The Mac reads and validates the request (§4), then writes the response
   (§5), or, if it could not prepare a pairing and the request advertises
   `pairing-failure-v1`, a failure notice (§5a).
5. Zag Store opens and validates the response.
   - **No pairing installed:** it installs the record, then confirms it with a
     live lockdown session.
   - **The same pairing (same HostID) is installed:** nothing is changed.
   - **A different pairing is installed** (for example from AppTesters or a
     manual import): the user already consented to the replacement before
     the request. A replacement is kept only if the device confirms it with
     a live session. Otherwise the previous record and its verified identity
     are restored. (If a pairing appeared after the request was written,
     Zag Store asks **Replace**, with a second confirmation, or **Keep
     Current Pairing**.)
6. Zag Store writes the acknowledgement (§6).
7. If the status is `staged`, the Mac keeps polling. Zag Store may replace the
   acknowledgement with `activated` once the device answers, for as long as
   the bootstrap is valid.

**Keep polling:** after the identity acknowledgement, the Mac must keep
polling for `ZagPairingRequest.json` (and for a `declined`/`unsupported`
acknowledgement) until the bootstrap expires. Signing Setup and pairing share
the one 10-minute bootstrap window, so a fresh bootstrap should be issued just
before starting setup.

## 4. Request (app → Mac)

The payload is UTF-8 JSON, encoded with sorted keys. Data values are standard
base64 with padding.

```json
{
  "accepts": ["lockdown-pair-record-v1", "pairing-failure-v1"],
  "bootstrap": "<bootstrap id>",
  "bundle": "app.zagstore.ios.<TEAM>",
  "current": {"hostIDDigest": "<hex sha256(HostID)>", "verified": true},
  "expires": 1764500000.25,
  "protocolVersion": 1,
  "recipient": "<base64, 32-byte X25519 public key>",
  "transaction": "<UUID>",
  "transport": "lockdown",
  "udid": "<device UDID>"
}
```

`current` is omitted when no pairing is installed. `verified` means a
lockdown session has already confirmed that pairing.

**The Mac must check all of these and refuse otherwise:**

1. The HMAC is valid under label `pairing-request`.
2. `protocolVersion == 1` and is ≤ the Mac's `pairingTransfer`.
3. `bootstrap ==` the bootstrap `id`.
4. `udid` matches the bootstrap `udid` (case-insensitive) **and** the UDID of
   the device connected over USB right now.
5. `bundle ==` the bootstrap `bundle`.
6. `transport == "lockdown"` and `accepts` contains
   `"lockdown-pair-record-v1"`. Other entries are capabilities; a Mac ignores
   those it does not know.
7. `0 < expires − now ≤ 600`.
8. `recipient` decodes to 32 bytes.

**Keep the bytes:** keep the exact payload bytes, called `requestBytes`
below. Never re-serialise them: they are the AAD and the salt.

**Already installed:** if `current.hostIDDigest` equals
`sha256(HostID)` of the record the Mac would send, the app already has it.
Sending it anyway is safe (the app answers `unchanged`). The Mac can use the
digest to tell the user in advance.

## 5. Response (Mac → app)

The clear payload, as JSON:

```json
{"protocolVersion": 1, "format": "lockdown-pair-record-v1",
 "udid": "<same UDID as the request>", "record": "<base64 of the pair record plist>"}
```

The record is the lockdown pair record for exactly this device. It must
contain these non-empty keys:

- `HostID`
- `SystemBUID`
- `HostCertificate`
- `HostPrivateKey`
- `RootCertificate`
- `DeviceCertificate`

It should also contain `UDID`; if present, it must match. `EscrowBag` is
optional. XML or binary plist is accepted.

The device library on the app (IDeviceKitten `PairingFile`) additionally
needs `RootPrivateKey` and `WiFiMACAddress`. Without them the app answers
`rejected` / `library-rejected`. A record from lockdown `Pair` contains
both.

**Recommendation:** pair a dedicated host for Zag Store instead of copying the
Mac's own usbmuxd record. Then the Mac's private key never leaves the Mac,
and removing the pairing in Zag Store doesn't affect the Mac. Either way, the
device must already trust the host: Zag Store confirms the record with a live
session.

**Sealing** (identical construction to the identity handoff, with a
different HKDF info string):

```text
eph        = new X25519 key pair (one per response)
shared     = X25519(eph.private, request.recipient)
key        = HKDF-SHA256(ikm: shared, salt: SHA256(requestBytes),
                         info: "Zag Store pairing handoff v1", length: 32)
box        = AES-256-GCM(key, nonce: 12 random bytes, plaintext: clearJSON, aad: requestBytes)
response   = JSON {"sender": base64(eph.public raw 32 bytes), "box": base64(nonce ‖ ciphertext ‖ tag)}
wire       = wrap(secret, id, "pairing-response", response)
```

Write `wire` to `Library/Caches/ZagPairingResponse.json`. Retrying delivery
of the **same** wire after a USB interruption is allowed. Never answer a
request more than once with different content.

## 5a. Failure notice (Mac → app, capability `pairing-failure-v1`)

Zag Store advertises `"pairing-failure-v1"` in `accepts` (since the receiver
in this branch; older builds do not). A Mac must never send a notice to a
request that does not advertise it. Contract: zLoader
docs/ZAG-PAIRING-FAILURE-NEGOTIATION.md (d9b0fe8b).

When the Mac could not prepare a pairing before any response was written, it
writes to `ZagPairingResponse.json`:

```text
payload = {"protocolVersion":1,"transaction":"<exact request transaction string>",
           "requestSHA256":"<lowercase hex SHA-256 of requestBytes>","reason":"preparation-failed"}
wire    = wrap(secret, id, "pairing-failure", payload)
```

Zag Store accepts it only if all of these hold, and otherwise deletes it and
keeps waiting:

1. The HMAC is valid under label `pairing-failure` (never `pairing-response`).
2. Exactly the four fields above; `protocolVersion` is the integer 1.
3. `reason` is in the allow-list (`preparation-failed`).
4. `transaction` is the exact string from `requestBytes` (no re-spelling).
5. `requestSHA256` is the lowercase SHA-256 of the exact `requestBytes`.
6. The request advertised the capability and has not expired.
7. A request is pending: the one-time key and `requestBytes` are still held.

An accepted notice is terminal for the setup. Zag Store discards the key and
`requestBytes` and deletes the request and response files. It shows "The Mac
could not set up a pairing for this device, so nothing was changed",
with the steps to retry from the Mac or import a pairing file manually. It
does not offer Try Again (the Mac creates no second host for this setup).
Nothing on the device changes, `installationVerified` stays false, and no
acknowledgement is written (version 1 has none). The Mac reports
`unconfirmed`. A replayed notice finds no pending request and is refused.

## 6. Acknowledgement (app → Mac)

```json
{"protocolVersion": 1, "transaction": "<UUID or null>", "status": "activated",
 "reason": null, "hostIDDigest": "<hex sha256(HostID) or null>", "installationVerified": true}
```

Verify the HMAC under label `pairing-ack`. Accept an acknowledgement only if
`transaction` equals the request the Mac answered. The `null` transaction is
valid only for `declined` and `unsupported`.

**Optional fields.** Each extension is only ever added, never replacing a
version 1 field, and a Mac that has not negotiated it ignores it:

- `disposition`: cleanup evidence, only on `kept`/`rejected` after a request
  that advertised `pairing-disposition-v1`.
- `setupOutcome` and `retained`: only on a request-less `declined` when the
  bootstrap lists `pairing-retained-v1`. They distinguish a retained
  working pairing from Not Now and from a setup that failed before any
  request.

Both are specified in docs/PAIRING-CLEANUP-EVIDENCE.md.

| status | Meaning | Final |
|---|---|---|
| `activated` | Record installed; a lockdown session confirmed this exact UDID. Installation is possible. | yes |
| `staged` | Record valid and installed (no pairing existed before), but the device could not be reached to confirm it (LocalDevVPN off). Installation is **not** possible yet. | **no**, may become `activated` |
| `unchanged` | The app already had this pairing; nothing changed. | yes |
| `kept` | The user kept a different existing pairing. | yes |
| `declined` | The user declined, or closed setup. | yes |
| `rejected` | Validation failed; any previous pairing is intact. See `reason`. | yes |
| `unsupported` | iOS 17 or later: pairs on the device. | yes |

**`reason` values** (only with `rejected`):

| reason | Meaning |
|---|---|
| `device-mismatch` | Wrong device. |
| `invalid-record` | Not a valid pair record. |
| `format` | Format not accepted. |
| `library-rejected` | The device library could not load the record. |
| `device-rejected-pairing` | The device does not trust this host; the user should re-trust it. |
| `storage` | The record could not be saved. |
| `busy` | A replacement could not be confirmed, so the old pairing was kept. |
| `expired` | Setup expired. |

`installationVerified` is separate from pairing. It is true only when this
copy's signing ownership was also verified on the device, which means
self-renewal can run without the Mac. A pairing can be `activated` while
`installationVerified` is false.

**Suggested Mac messages:**

| Outcome | Message |
|---|---|
| `activated` + verified | "Zag Store is ready to install and renew apps without this Mac." |
| `activated` only | "Pairing active; open Zag Store once to finish verifying this copy." |
| `staged` | "Turn on LocalDevVPN on the device to finish." |

## 7. Recovery

- **Interrupted before the request:** issue a new bootstrap. The app answers
  again.
- **Request written, no response delivered:** the request expires with the
  bootstrap. Zag Store asks for setup to be started again on the Mac.
- **The Mac could not prepare a pairing:** with `pairing-failure-v1` the app
  shows the failure at once (§5a). With an older Mac it waits for expiry, as
  before.
- **Request could not be written:** Zag Store shows "Try Again" while the
  bootstrap is valid.
- **Response delivered, app stopped before confirming:**
  - A replacement that was never confirmed is rolled back at the next launch.
  - A first pairing remains installed, unconfirmed.
  - A new bootstrap plus request then reports `current`, and delivering the
    same record yields `unchanged`.
- **Stale files:** Zag Store deletes earlier request, response and
  acknowledgement files when a new pairing step starts. The Mac must not
  reuse files from an earlier bootstrap.

**One request per setup.** The Mac answers the first authenticated request
of a bootstrap and stops after a final acknowledgement. Zag Store therefore
offers "Try Again" only when its request never reached the Mac (it could not
be written). After any answer, the user starts setup again on the Mac.

**Dedicated hosts.** Each request makes the Mac pair a new host, so the
device gains one trusted host per run, and `unchanged` cannot occur when a
Zag Loader pairing is already installed: the app asks the user to replace it.
A working pairing is therefore kept by default without a request (§3).

An acknowledgement alone is not proof that the new host is unused. Removing
it from the device needs the authenticated evidence specified in
docs/PAIRING-CLEANUP-EVIDENCE.md (`pairing-disposition-v1`). That is
experimental on both sides and off in every committed build. Without valid
evidence:

- Never remove a delivered host automatically, after any outcome.
- Do not remove it after `staged`, `activated` or an unconfirmed outcome:
  the app may be using it.
- Keep the SHA-256 digests (never the records) of hosts made for each UDID.
  When `current.hostIDDigest` matches one and `current.verified` is true,
  tell the user before pairing again.

## 8. Security properties

- **Authentication:** only a host that can write the bootstrap into the app
  container (a USB host the device trusts) knows the HMAC secret. Every file
  is bound to the bootstrap `id` and to its label, so files can't be
  swapped between steps.
- **Confidentiality:** the record is encrypted to a fresh X25519 key held
  only in Zag Store's memory for one request.
- **Binding and replay:** AES-GCM uses the exact request bytes as associated
  data and as the HKDF salt. A response can't be opened by another request,
  and responses can't be replayed. The transaction id and expiry limit
  validity to 10 minutes.
- **Device identity:** `udid` must equal the bootstrap device, and the
  record's `UDID` if present. A live lockdown session must then report the
  same UDID before anything is marked `activated`. The UDID in the file is a
  claim; the session is the proof.
- **No silent replacement:** an existing different pairing is replaced only
  after two explicit user confirmations and a successful live check.
  Otherwise it's restored.
- **Credential handling:**
  - The record is written with
    `completeFileProtectionUntilFirstUserAuthentication`, which the heartbeat
    needs.
  - Clear buffers are zeroed after use.
  - The HostID is only ever sent as a digest.
  - Records and HostIDs are never logged.
- **Manual import:** importing a pairing file in Settings › Installation is
  unchanged and always available.
