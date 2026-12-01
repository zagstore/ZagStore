# BYOC automatic signing configuration: certificate handoff

Status: **architecture approved in principle (2026-12-01); revision 2
corrects the specification. The preview implementation follows it.**

Production is untouched. Website and gateway work lives in the preview
lane only. The App code is compiled only with `ZAG_BYOC_HANDOFF`. Automated
tests use synthetic identities, and the real AppTesters certificate is
never used.

Protocol name: `zag-byoc-cert-handoff-v1`.

## 1. Goal

A BYOC user uploads a certificate (.p12), its password and a provisioning
profile in Safari. The website signs Zag Store with them and offers a
private install link.

With **Automatically configure signing** (a checkbox, on by default, and
never remembered), the installed Zag Store then receives the certificate,
key, password and profile directly from that Safari page. This happens only
after the user types a code that Zag Store shows into the page. Nothing
secret is placed in the IPA. Nothing that authorises retrieval is placed in
a link.

## 2. Revision 2 corrections

| Correction | Section |
|---|---|
| Checkbox on by default, no stored browser preference | §5.1 |
| Six-digit code justified against a malicious relay, including offline grinding; probability stated with its conditions | §7.2, §8 (T3) |
| The App checks the certificate that actually signed its running executable, not membership in the profile's `DeveloperCertificates` | §9.1 |
| Exact size limits, without Base64 or JSON expansion (binary frames) | §7.3, §7.4 |
| A stable per-transaction lock that stays valid across atomic record replacement | §6.2 |
| Authenticated result reporting after redemption; authentication state kept until then | §5.6, §6.1 |
| Safari and Zag Store moving between foreground and background on one iPhone; neither polling loop assumed to keep running | §5.7 |
| JavaScript erasure stated as best effort | §4, §8 (T9) |
| Explicit **Try Again**, conservative fresh-install detection, manual import fallback | §9.3, §10 |
| Transaction created by a header on the existing signing request, so the `ZBC2` frame and the signing worker are unchanged | §5.1 |

## 3. Parties

- **Page**: the BYOC installer page (`zagstore-byoc-installer`) in Safari,
  in the tab where the user chose the files.
- **Gateway**: the private BYOC HTTP gateway (`byoc_http_gateway.py`)
  behind nginx. It signs, publishes the install link and, here, holds
  handoff state (`byoc_cert_handoff.py`). It is a **relay**: it never needs
  to read the handoff payload. A malicious relay is in scope (§8).
- **App**: the Zag Store installed from that link, signed with the user's
  certificate.

## 4. Principles

1. **The browser seals; the gateway relays.** The page encrypts what it
   already holds for the App's key. After signing, the gateway keeps only
   ciphertext. (During signing it necessarily sees the plaintext, as BYOC
   does today.)
2. **The recipient is authenticated by the person, using a secret the relay
   never sees.** The page creates a 256-bit nonce `n_B` and gives it to the
   App inside the deep link only. The code the user types is an HMAC keyed
   by `n_B` (§7.2).
3. **One recipient per transaction.** A second registration ends an
   unconfirmed transaction (`conflict`) and never replaces the first.
4. **Bearer secrets stay out of the IPA, links, logs and persistent web
   storage.** `B` (the page's) and `R` (the App's) are random 256-bit values
   valid only for their transaction. They are sent only in the
   `X-Zag-Handoff-Secret` header, and the gateway stores only their SHA-256.
   The App keeps `R` in its Keychain (this device only) so that it survives
   being suspended (§5.7).
5. **Erasure in JavaScript is best effort.** The page overwrites its typed
   arrays and drops its references when the transaction ends. JavaScript
   offers no guaranteed memory wiping: engine copies, string interning and
   garbage-collector timing are outside the page's control. The protocol's
   security never depends on erasure.
6. **Unknown means stop.** Any failure ends the handoff with nothing
   imported, and manual import stays available.

## 5. Protocol

### 5.1 Upload: creating the transaction

The page shows **Automatically configure signing**, checked on every load.
Its state is never stored. When checked, the page sends the unchanged
`ZBC2` signing request with the extra header `X-Zag-Handoff: 1`. If signing
succeeds and handoff is enabled for the lane (preview only), the gateway
creates a transaction and adds to its response:

```json
"handoff": {"id": "<32 hex: H>", "secret": "<base64url, 32 bytes: B>", "expires_at": <the install link's expiry>}
```

The gateway stores `{H, SHA-256(B), job_id, expires_at, state: "created"}`.
The page keeps the three items and `B` in memory only. It never uses
`localStorage`, `sessionStorage`, IndexedDB or cookies for them. It then
creates `n_B` (32 random bytes), which never leaves the device except
inside the deep link.

### 5.2 Install and open

After the install button (unchanged), the page offers **Open Zag Store to
finish setup**:

```
zagstore://byoc-handoff?v=1&h=<H>&n=<base64url n_B>&o=<origin host>
```

`H` names the transaction, and `n_B` keys the code. Neither authorises
retrieval (§8, T1/T2). The App accepts the link only if `o` is a
compiled-in BYOC host (preview builds: `preview.zagstore.app`).

### 5.3 Recipient registration (App)

1. The App creates a P-256 key-agreement key in the Secure Enclave, or a
   software CryptoKit key where none is available (tests, simulator), and a
   16-byte `app_nonce`.
2. `POST /byoc-private/v1/handoff/H/recipient` with JSON
   `{"recipient_key": <base64url 65-byte uncompressed point>, "app_nonce": <base64url>}`.
3. The gateway, under the transaction lock:
   - `created`: stores the key and nonce, creates `R`, stores
     `SHA-256(R)`, moves to `recipient_proposed`, and returns
     `{"secret": R, "job_id", "expires_at"}`.
   - `recipient_proposed`: moves to `conflict` and answers 409.
   - Any other state: answers 409 and changes nothing.
4. The App computes `T` (§7.1) and the code (§7.2), and shows **Return to
   Safari and enter 482 913**. It keeps the key's Secure Enclave handle,
   `R` and the link values in its Keychain until the transaction ends.

### 5.4 Confirmation and sealing (page)

The page reads `GET …/H/state` with `B`. At `recipient_proposed` it
receives `recipient_key`, `app_nonce` and `job_id`, computes `T` and the
code, and asks **Enter the code shown in Zag Store**. It never displays the
code.

On a match it seals (§7.3) and sends `PUT …/H/payload` with `B`, which
moves the state to `sealed`. It then drops its copies of the items and the
password (best effort, §4).

Three wrong entries make the page cancel (`POST …/H/cancel`). The gateway
cannot check the code, because it never has `n_B`. A modified page is the
inherent web-delivery limit (§8, T7).

### 5.5 Redemption (App)

At `sealed`, the App calls `POST …/H/redeem` with `R`. Under the lock, the
gateway moves the state to `redeemed`, returns the ciphertext exactly once,
and deletes it before releasing the lock. A later redeem answers 410.

The App then:

1. opens the ciphertext
2. validates it (§9.1)
3. imports it (§9.2–9.3)
4. deletes its key

### 5.6 Result (App → page)

After import the App sends `POST …/H/result`
`{"outcome": "imported" | "duplicate" | "invalid"}` with `R`. The gateway
keeps `SHA-256(R)` and the `redeemed` state until this one report arrives
or the transaction expires, and accepts exactly one report. The state then
becomes `reported` with that outcome, which the page shows. Authentication
state is deleted only at `reported` or at expiry (§6.1), never at
redemption.

### 5.7 Foreground and background on one iPhone

Safari and Zag Store take turns in the foreground, and iOS suspends the
other one. Neither side assumes its loop keeps running:

- **Page**: it reads the state once immediately, then every 2 s only while
  `document.visibilityState === "visible"`. It reads again on
  `visibilitychange` and `pageshow`. Each read is idempotent. If iOS
  discarded the tab, the page reloads without its memory, and the user
  starts again with **Try Again** (choosing the files again).
- **App**: the transaction is saved in the Keychain on registration. On
  every `scenePhase == .active`, and when the link is opened again, the App
  reads the state once, then polls every 2 s while active. It never polls
  in the background. If it was terminated while suspended, the saved
  transaction is resumed on the next launch. It is deleted at any terminal
  state or at expiry.
- The gateway's state is the only shared truth. Every transition is
  idempotent for its own actor and rejected for anyone else.

### 5.8 Sequence

```mermaid
sequenceDiagram
    autonumber
    participant P as Page (Safari)
    participant G as Gateway (relay)
    participant A as Zag Store
    P->>G: ZBC2 sign request + X-Zag-Handoff: 1
    G-->>P: install_url + handoff {H, B, expires_at}
    P->>P: n_B = random(32); keep files, password, B in memory
    P->>A: install, then open zagstore://byoc-handoff?h=H&n=n_B&o=host (local, never to G)
    A->>A: key K (Secure Enclave), app_nonce
    A->>G: POST recipient {K.pub, app_nonce}
    G-->>A: R, job_id (recipient_proposed)
    A->>A: show code = HMAC(n_B, T) (6 digits)
    Note over P,A: user switches to Safari (Zag Store suspended)
    P->>G: GET state (B) on visibilitychange
    G-->>P: recipient_proposed {K.pub, app_nonce, job_id}
    P->>P: user types code; page verifies HMAC(n_B, T)
    P->>P: seal frame for K.pub (ECDH, HKDF salt from T and n_B, AES-GCM, AAD = T)
    P->>G: PUT payload (B) → sealed
    Note over P,A: user switches to Zag Store
    A->>G: GET state (R) on scenePhase active → sealed
    A->>G: POST redeem (R)
    G-->>A: ciphertext once (redeemed; ciphertext deleted)
    A->>A: open; validate against running executable's signer; import
    A->>G: POST result {imported} (R) → reported
    P->>G: GET state (B) → reported: "Signing configured"
```

## 6. Gateway state

### 6.1 States

```
created ─recipient─▶ recipient_proposed ─payload─▶ sealed ─redeem─▶ redeemed ─result─▶ reported
                          │
                          └─ 2nd recipient ─▶ conflict
non-terminal (created, recipient_proposed, sealed) ─ cancel (B or R) ─▶ cancelled
any state ─ now ≥ expires_at ─▶ expired (answers 410; swept)
```

- Terminal: `reported`, `conflict`, `cancelled`, `expired`. `redeemed`
  accepts only its one result.
- Expiry is absolute: the install link's `expires_at`, at most 600 s after
  signing. Every request checks it first.
- An unknown `H` and a wrong secret both answer 404.
- A second registration at `sealed` or later answers 409 and changes
  nothing.

### 6.2 Storage and the lock

Each transaction is stored in one directory (mode 0700, owned by the
gateway user) as three files:

- `H.lock`: the lock file. It is created once with
  `O_CREAT|O_NOFOLLOW`, mode 0600, **and is never replaced**. Every
  transition holds `flock(LOCK_EX)` on it.
- `H.json`: the record. It is replaced atomically by writing `H.json.tmp`
  (`O_EXCL|O_NOFOLLOW`, 0600), `fsync`, then `rename`. Because the lock is
  a separate, never-renamed inode, replacing the record does not move the
  lock.
- `H.bin`: the ciphertext. It is created at `sealed` and removed at
  redemption, cancellation or sweep.

Removal (sweep or terminal clean-up) also happens under the lock, and the
lock file is unlinked last. After acquiring the lock, a request checks that
the path still names the inode it locked (`fstat` against `stat`). If it
does not, the transaction is gone (404), so a request that opened a lock
file just before its removal can never act on a recreated transaction.

## 7. Cryptography

Algorithms: P-256 ECDH, HKDF-SHA-256, HMAC-SHA-256 and AES-256-GCM. All are
in Safari's WebCrypto on iOS 16 and in CryptoKit. X25519 is not used,
because Safari before 17 lacks it.

### 7.1 Transcript

`T = SHA-256(JSON)` of exactly:

```json
{"app_nonce":…,"expires_at":…,"id":…,"job_id":…,"origin":…,"protocol":"zag-byoc-cert-handoff-v1","recipient_key":…}
```

- Keys are in this order, with no whitespace.
- Values are restricted to characters that JSON never escapes: lowercase
  hex, base64url, a host name, and an integer. Both sides therefore produce
  the same bytes without a general canonicaliser.
- Both sides reject any value outside these alphabets.

### 7.2 Code and its strength

`code = (first 4 bytes of HMAC-SHA-256(key = n_B, "zag-byoc-sas" ‖ T), big-endian) mod 10⁶`, shown as `482 913`.

The App computes it with its own `K.pub` and `app_nonce`. The page computes
it with whatever the gateway relayed.

**Malicious relay.** To make the page seal for its own key `K_M`, the relay
must choose `K_M` so that HMAC(`n_B`, `T_M`) gives the same six digits as
HMAC(`n_B`, `T_A`). Without `n_B` it cannot evaluate the HMAC at all, so it
cannot search offline for a matching key. This is the grinding attack a
code over public values alone would allow: about 10⁶ tries, seconds of
work. All it can do is submit one key per transaction and hope.

Its chance is then 10⁻⁶ per transaction, **under these conditions**:

1. `n_B` reaches only the genuine Zag Store. The deep link stays on the
   device and is never sent to the gateway. If another app intercepts the
   `zagstore://` link (T1), it learns `n_B`, and the code protects nothing
   against it.
2. The page's JavaScript is the genuine one. A gateway that serves modified
   JavaScript can read everything (T7).
3. Each attempt costs the attacker a transaction the user starts. The page
   locks out after three wrong entries, and the gateway allows one
   recipient per transaction.
4. The user types the digits shown by Zag Store and nothing else.

These are not unconditional guarantees. The code authenticates the
recipient relative to the deep-link channel and the page's integrity.

### 7.3 Payload frame (binary, before sealing)

```
"ZHP1" | u32 BE p12_len | u32 BE profile_len | u32 BE password_len | p12 | profile | password (UTF-8)
```

The limits are the same as the upload's:

- p12: 1–1,048,576 bytes
- profile: 1–1,048,576 bytes
- password: 1–4,096 bytes

The maximum frame is 16 + 2,097,152 + 4,096 = **2,101,264 bytes**. There is
no Base64 and no JSON, so there is no expansion.

### 7.4 Sealed envelope (binary)

- `E` = ephemeral P-256 key pair (the page, not extractable)
- `Z = ECDH(E, K)` (32-byte x-coordinate)
- `key = HKDF-SHA-256(ikm = Z, salt = SHA-256(T ‖ n_B), info = "zag-byoc-cert-handoff-v1 key", 32 bytes)`
- `ct = AES-256-GCM(key, iv = 12 random bytes, aad = T, frame)`, with a
  16-byte tag

The wire format is `"ZHC1" | E.pub (65) | iv (12) | ct+tag`. The maximum is
4 + 65 + 12 + 2,101,264 + 16 = **2,101,361 bytes**. It travels as
`application/octet-stream` in both directions. The gateway refuses a
payload larger than this, or smaller than 4 + 65 + 12 + 16 + 17. nginx's
body limit for the path is 3 MiB.

The App recomputes `T` from its own values. A substituted key, nonce, job,
origin or expiry fails the tag. `n_B` in the salt also means a copy of the
ciphertext without the link cannot be opened.

## 8. Threat model

| # | Threat | Mitigation | Residual |
|---|---|---|---|
| T1 | Another app claims `zagstore://` and receives the link | The user must be in the app that shows the code. The page says the code comes from Zag Store. One recipient per transaction. | A hijacking app that imitates Zag Store can obtain the credentials if the user types its code. iOS gives custom schemes no exclusivity, and universal links need entitlements BYOC profiles may lack. **Accepted and stated in the UI.** |
| T2 | `H` (link, history, logs) used to retrieve credentials | Retrieval needs `R`, which goes only to the registered App. The ciphertext needs `K` and `n_B`. | None found |
| T3 | Relay substitutes the recipient key, including offline grinding | The code is keyed by `n_B`, which the relay never sees (§7.2). `T` binds the key, nonce, job, origin and expiry. | 10⁻⁶ per transaction under §7.2's conditions |
| T4 | Replay of the payload, redeem or result | Single redemption and single result, by compare-and-set under the lock. The ciphertext is deleted at redemption. Secrets die with the transaction. | None found |
| T5 | Concurrent redemption or registration | `flock` on the stable `H.lock`; tests use parallel clients. | None found |
| T6 | Material extracted from the IPA | The IPA contains no credential, secret, `H`, `B`, `R` or `n_B`. The key is created after installation. The executable's certificate is public and used only for binding (§9.1). | None found |
| T7 | Gateway compromise | After signing it holds only ciphertext and secret digests. | It sees uploads while signing, and it can serve modified JavaScript. Both are inherent to web BYOC and unchanged. |
| T8 | Network attacker | HTTPS. The App accepts only compiled-in hosts. | As today |
| T9 | Secrets left in memory | Absolute expiry. Best-effort erasure in the page (§4). The App's key and Keychain items are deleted at every terminal state. | JavaScript cannot guarantee wiping. A frozen or discarded Safari tab may keep copies until iOS frees them, as already happens for the upload itself. |
| T10 | Downgrade | No header means no handoff. The App refuses `v != 1`. An old App ignores the link, and manual import remains. | None found |
| T11 | A certificate pushed into an existing installation | Typed code. The certificate must be the one that signed the running executable. Selection and preferences are never changed silently (§9.3). | None found |
| T12 | Logs | `H` is logged truncated to 8 characters. Bodies, secrets, codes, `n_B` and keys are never logged. | None found |

## 9. App

### 9.1 Validation before anything is stored

- The frame is well formed and within the limits in §7.3.
- The p12 opens with the password (`FR.checkPasswordForCertificate`).
- **The p12's leaf certificate is byte-for-byte the certificate that signed
  the running executable.** The App reads `Bundle.main.executableURL`, finds
  `LC_CODE_SIGNATURE`, and takes the CMS blob from the signature slot. It
  identifies the signer through the first `SignerInfo` (issuer and serial
  number) and compares that certificate's DER. A certificate that is merely
  listed in the profile is not enough.
- The profile's `DeveloperCertificates` contains the same certificate, its
  team equals the certificate's organisational unit, and the profile has not
  expired.
- The status check (Zsign `checkCert`, verified since `2174a55`) runs during
  import as it does today. Only `revoked` marks the certificate.

### 9.2 Reuse

The files are written to a per-transaction temporary directory
(`NSFileProtectionComplete`). They go through the existing
`FR.handleCertificateFiles` → `CertificateFileHandler.copy()` /
`addToDatabase()` → `Storage.addCertificate`. The directory is removed on
every path. Selection is `feather.selectedCert`; the method is
`ZagSigningPreference` (`ZagStore.defaultSigningMethod`).

### 9.3 Fresh and existing installations

**Fresh** is decided conservatively. Every one of these must hold, and if
any is unknown the installation is treated as existing:

- no stored certificates
- no Apple ID accounts
- no lockdown or RemotePairing pairing record
- no stored signing-method preference
- onboarding never completed

On a fresh installation the App imports, selects the new certificate and
sets `ZagSigningPreference.importedCertificate` ("Certificate").

On an existing installation the App imports, unless a certificate with the
same leaf is already stored (outcome `duplicate`), and changes nothing
else. It then offers **Use this certificate**, which applies the same two
settings only when tapped.

## 10. Failure, Try Again, cancellation, fallback

- **Try Again** (page): available while the page still holds the files.
  It cancels the old transaction with `B`, then calls
  `POST …/handoff/retry` with the old `H` and `B`. That creates a new
  `H′` and `B′` for the same signed job, with the same `expires_at`. The
  page creates a new `n_B` and shows a new link. If the tab was discarded,
  **Try Again** asks for the files again and signs again.
- **Expiry**: both sides show "Setup link expired", with **Import
  manually** in the App and **Try Again** in the page.
- **Cancel**: either side, at any non-terminal state.
- **Conflict**: "Setup stopped because another app answered". The App
  offers **Import manually**; the page offers **Try Again**.
- **Lost redeem response**: the transaction is `redeemed` and cannot be
  redeemed again. The App shows "Setup did not finish" with **Import
  manually**; the page offers **Try Again**.
- **Manual import**: the existing Certificates → Import flow, always
  available and unchanged.

## 11. Testing

Targeted tests, all with synthetic identities:

- **Gateway** (Python, offline):
  - every transition and every illegal transition, plus expiry
  - 404 for an unknown `H` or a wrong secret
  - single redeem and single result under parallel clients
  - a second registration
  - the lock surviving record replacement and removal races
  - size limits
  - retry
- **Cryptography**:
  - the page's module (Node WebCrypto) and the App's (CryptoKit) agree on
    `T`, the code and the envelope, in both directions
  - tampering with any transcript field, `n_B`, `iv`, tag or ephemeral key
    fails
- **End to end**: the gateway on loopback, the page module in Node and the
  App's protocol code in a Swift harness: register, code, seal, redeem,
  open, validate and result.
- **App**: the executable-signer check against a binary signed with a
  throwaway identity, and a wrong certificate refused; the fresh and
  existing decision rules.

The full project regression is deferred to the release gate.

## 12. Implementation and rollout

1. **Gateway, preview lane only**: `byoc_cert_handoff.py`, routes in
   `byoc_http_gateway.py` (enabled by a lane setting that is off by
   default), and an nginx `location` for the preview vhost only.
2. **Page, preview plugin only**: the checkbox, the WebCrypto module, code
   entry, visibility-driven polling, Try Again and cancel.
3. **App, compiled only with `ZAG_BYOC_HANDOFF`**: link handling,
   protocol, the executable-signer check, import over §9.2, and a sheet.
4. **Next gates**: deployment to the preview server (separate approval),
   then one physical run with a synthetic identity. Production only on
   explicit approval.
