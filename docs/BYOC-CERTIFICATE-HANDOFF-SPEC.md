# BYOC automatic signing configuration: certificate handoff (proposal)

Status: **specification for review. Nothing is implemented.** Neither the BYOC
workflow, the website, the gateway nor the app changes until this document is
reviewed. All website and gateway work then goes to the preview/staging lane
only, until it is explicitly approved for production.

Protocol name: `zag-byoc-cert-handoff-v1`.

## 1. Goal

Today a BYOC user uploads a certificate (.p12), its password and a provisioning
profile in Safari. The website signs Zag Store with them and offers a private
install link. Once Zag Store is installed, the user must import the same three
items again before Zag Store can sign anything.

With **Automatically configure signing** (a checkbox, on by default), the
installed Zag Store receives the certificate, private key, password and profile
directly from the Safari page that uploaded them. This only happens after the
user confirms in that page that the recipient is their own newly installed Zag
Store. Nothing secret is ever placed in the IPA or in a link.

## 2. Requirements and where they are met

| Requirement | Where |
|---|---|
| Checkbox "Automatically configure signing", on by default | §5.1 |
| Short-lived, single-use handoff transaction created when installation is requested | §5.1, §6 |
| Recipient's ephemeral key generated on the iPhone | §5.3 (Secure Enclave P-256) |
| Bound to the original authenticated Safari transaction; explicit browser confirmation of the recipient | §5.1 (browser secret), §5.4 (typed code) |
| Certificate, key, password and profile encrypted for the authenticated recipient | §5.5, §7 |
| A deep-link code alone never authorises retrieval | §5.3, §8 (T1, T2) |
| No credentials or reusable bearer secrets in the IPA | §4, §8 (T6) |
| Replay, concurrent redemption, recipient substitution and unauthorised retrieval prevented | §6, §8 |
| Recipient authentication independent of anything retrievable from the signed IPA | §4, §8 (T6) |
| Reuse existing certificate validation, storage and selection | §9.2 |
| Fresh installation: import, activate, select Certificate as signing method | §9.3 |
| Existing installation: accounts, certificates, pairing records and preferences preserved | §9.3 |
| Safe expiration, retry, cancellation, manual import fallback | §10 |
| Website changes on preview/staging only until approved | §12 |
| Synthetic identities in automated tests; AppTesters certificate untouched | §11 |

## 3. Parties

- **Page**: the BYOC installer page in Safari on the user's iPhone (WordPress
  plugin `zagstore-byoc-installer`), in the tab where the user chose the files.
- **Gateway**: the BYOC service that signs, publishes the private install link
  (`byoc_private_byoc_delivery.py`, HMAC OTA tokens, 600 s) and, under this
  proposal, holds handoff transaction state (`byoc_cert_handoff.py`, new).
- **App**: the Zag Store just installed from that link, signed with the user's
  certificate.

## 4. Design principles

1. **The browser seals; the gateway relays.** The page already holds the three
   items in memory, because the user just chose them. It encrypts them itself
   (WebCrypto) for the App's key. The gateway only stores ciphertext and
   deletes the plaintext after signing, exactly as it does today. Sealing on
   the gateway was rejected because it would mean keeping the plaintext key and
   password for up to ten minutes after signing.
2. **The recipient is authenticated by the person, in the page that owns the
   transaction.** The App shows a six-digit code computed from the whole
   transcript. The user types it into the original Safari tab. Only that tab
   holds the browser secret `B`, which was returned once in the HTTPS response
   to the upload. Nothing the App proves comes from its bundle, so nothing in
   the IPA (which anyone with the install link could download) helps an
   attacker.
3. **One recipient per transaction, ever.** A second registration does not
   replace the first. It ends the transaction (state `conflict`).
4. **Bearer secrets live only in memory and headers.** There are two: `B` for
   the page and `R` for the App. Both are random 256-bit values, valid only
   for the transaction's ten minutes, sent only in `Authorization` headers, and
   stored by the gateway as SHA-256 digests. Neither ever appears in a URL, the
   IPA, a log or persistent storage.
5. **Unknown means stop.** Any validation failure ends the handoff with nothing
   imported, and manual import stays available.

## 5. Protocol

### 5.1 Upload: creating the transaction

The page adds one flag to the existing upload frame. `ZBC2` stays valid
(handoff off). `ZBC3` = `ZBC2` plus one byte `0x01`, meaning
automatic configuration was requested. When the flag is set and signing
succeeds, the gateway's response adds:

```json
"handoff": {
  "id": "<32 hex: H, random 128 bits>",
  "browser_secret": "<base64url 32 bytes: B>",
  "expires_at": <unix seconds, same as the install link, at most now + 600>,
  "certificate_sha256": "<64 hex: SHA-256 of the leaf certificate DER that signed the IPA>",
  "team": "<10-character team ID from the profile>",
  "ipa_sha256": "<64 hex of the delivered IPA>"
}
```

The gateway stores `{H, SHA-256(B), expires_at, certificate_sha256, team,
ipa_sha256, origin, state: "created"}` and nothing else. In particular it does
**not** keep the uploaded files, which it already deletes after signing. The
page keeps the three items, `B` and the metadata in JavaScript memory only.
It never uses `localStorage`, `sessionStorage` or IndexedDB for them, and
zeroes them on success, cancellation or expiry, or if the tab is closed.

### 5.2 Install and open

The page shows the install button (unchanged), then **Open Zag Store to finish
setup**, which links to:

```
zagstore://byoc-handoff?v=1&h=<H>&o=<origin host>
```

`H` is an identifier, not a credential: on its own it lets a party register
as the recipient. One registration is allowed per transaction, and it only
completes after the user types the code (§5.4). The App accepts the link only
if `o` is one of its compiled-in BYOC origins: the production and preview
hosts from `byoc_lane.py`, or the preview host alone in preview builds.

### 5.3 Recipient registration (App)

1. The App generates a P-256 key-agreement key in the Secure Enclave
   (`SecureEnclave.P256.KeyAgreement.PrivateKey`), non-exportable and tied to
   this launch. Devices without a Secure Enclave fall back to a software
   CryptoKit P-256 key held in memory. Either way the key is never persisted
   and is deleted when the handoff ends. It also creates a 32-byte random
   `app_nonce`.
2. `POST /wp-json/zag-byoc/v1/handoff/H/recipient` with body
   `{recipient_key: <base64url 65-byte uncompressed point>, app_nonce, app: {version, build}}`.
3. The gateway, under an exclusive lock on the record:
   - `created` and not expired: stores the key and nonce, generates
     `R` (32 random bytes) and stores `SHA-256(R)`, moves to
     `recipient_proposed`, and returns
     `{redeem_secret: R, expires_at, certificate_sha256, team, ipa_sha256}`.
   - any other state: moves the transaction to `conflict` if it was
     `recipient_proposed` or `confirmed`, and answers 409. Both the page and
     the original App then see `conflict` and stop.
4. The App checks that `certificate_sha256` matches one of the
   `DeveloperCertificates` in its own `embedded.mobileprovision` and that
   `team` matches its profile's team. This confirms the transaction is the
   one that signed this installation. On a mismatch it cancels (with `R`) and
   stops.
5. The App computes the transcript `T` (§7.1) and displays
   `SAS = HKDF(T, "sas") → 6 decimal digits`, formatted as `482 913`, with
   **Return to Safari and enter this code**.

### 5.4 Confirmation (page)

The page polls `GET …/handoff/H/state` with `Authorization: Bearer B` every
2 s, for at most the transaction lifetime. Once the state is
`recipient_proposed`:

1. It receives `recipient_key` and `app_nonce`, computes `T` and the SAS
   itself, and asks: **Enter the code shown in Zag Store**. It never displays
   the code itself.
2. On a match it sends `POST …/handoff/H/confirm` `{sas}` with `B`. The
   gateway recomputes the SAS, requires a match and moves the record to
   `confirmed`. Three wrong entries move it to `cancelled`. The check runs on
   both sides, so neither a modified page nor a modified gateway can skip it
   alone.
3. On no match it offers **This is not my device** (cancel).

### 5.5 Sealing (page) and redemption (App)

1. After `confirmed`, the page builds the plaintext (§7.2) and seals it
   (§7.3) for `recipient_key`. It uploads the ciphertext with
   `PUT …/handoff/H/payload` and `B`, then zeroes the plaintext, its copies of
   the files and the password. The gateway stores the ciphertext (at most
   2.25 MiB) and moves to `sealed`.
2. The App polls `…/state` with `Authorization: Bearer R`. At `sealed` it
   calls `POST …/handoff/H/redeem` with `R`. Under the record lock, the
   gateway moves `sealed` to `redeemed`, returns the ciphertext once and
   deletes it in the same critical section. Any later redeem answers 410.
3. The App opens the ciphertext with its Secure Enclave key, validates the
   contents (§9.1), imports (§9.2–9.3), deletes its key, and reports
   `POST …/handoff/H/result` `{outcome: imported | duplicate | invalid}` with
   `R`. The page shows the outcome. The record is then reduced to a tombstone
   (`H`, final state, times) for the cleanup engine.

### 5.6 Sequence

```mermaid
sequenceDiagram
    autonumber
    participant P as Page (Safari tab)
    participant G as Gateway
    participant A as Zag Store (App)
    P->>G: ZBC3 upload (p12, profile, password, auto=1) over HTTPS
    G->>G: sign IPA; delete uploaded files; create H (created)
    G-->>P: install_url + handoff {H, B, expires, certificate_sha256, team, ipa_sha256}
    Note over P: keeps files, password, B in memory only
    P->>A: user installs (itms-services), then opens zagstore://byoc-handoff?h=H
    A->>A: Secure Enclave P-256 key K; app_nonce
    A->>G: POST recipient {K.pub, app_nonce}
    G-->>A: R, metadata (state recipient_proposed)
    A->>A: check certificate_sha256 and team against own embedded profile
    A->>A: show SAS = HKDF(T) (6 digits)
    P->>G: GET state (Bearer B)
    G-->>P: recipient_proposed {K.pub, app_nonce}
    P->>P: compute T and SAS; user types code from Zag Store
    P->>G: POST confirm {sas} (Bearer B)
    G-->>P: confirmed
    P->>P: seal(p12, profile, password) for K.pub, AAD = T
    P->>G: PUT payload (Bearer B) → sealed
    P->>P: zero files, password, keys
    A->>G: POST redeem (Bearer R)
    G-->>A: ciphertext (state redeemed, ciphertext deleted)
    A->>A: open with K; validate; import; delete K
    A->>G: POST result {imported}
    G-->>P: state redeemed + outcome (page shows "Signing configured")
```

## 6. Transaction state machine

```
created ──recipient──▶ recipient_proposed ──confirm──▶ confirmed ──payload──▶ sealed ──redeem──▶ redeemed
                            │                            │
                            └── 2nd recipient ─▶ conflict ◀── 2nd recipient
   any non-terminal state ── expiry / cancel (B or R) / 3 wrong codes ──▶ expired | cancelled
```

A second registration once the state is `sealed` answers 409 and changes
nothing: the user has already confirmed the real App, and ending the
transaction then would only let whoever holds `H` disrupt it.

- Each transition is a compare-and-set under an exclusive `fcntl` lock on the
  record file. This is the same pattern the delivery publisher already uses
  (`delivery_lock`). Records are written with `O_CREAT|O_EXCL|O_NOFOLLOW` and
  mode 0600, and replaced by atomic rename.
- Expiry is absolute: `expires_at` from §5.1, at most 600 s after signing.
  Every endpoint first checks `now < expires_at`. An expired record answers
  410, and the cleanup engine deletes it and its ciphertext within one sweep.
- `redeemed`, `cancelled`, `conflict` and `expired` are terminal. Nothing
  leaves a terminal state, and there is no reset or reopen.
- Rate limits: at most 10 requests per second per `H`, and creation is
  limited by the existing upload limits. Bodies are limited per endpoint
  (registration 512 B, confirm 64 B, payload 2.25 MiB).
- Responses never distinguish "unknown `H`" from "wrong secret" (both 404),
  so `H` cannot be probed with guessed secrets.

## 7. Cryptography

All algorithms are available in Safari's WebCrypto on iOS 16 (ECDH P-256,
HKDF-SHA-256, AES-GCM) and in CryptoKit on iOS 16 (P256, Secure Enclave P256
key agreement, HKDF, AES.GCM). X25519 is not used, because Safari before 17
lacks it.

### 7.1 Transcript

`T = SHA-256(` the canonical JSON (RFC 8785, as already used for update
metadata v2) of:

```json
{"protocol":"zag-byoc-cert-handoff-v1","id":H,"origin":o,"expires_at":…,
 "certificate_sha256":…,"team":…,"ipa_sha256":…,
 "recipient_key":<base64url>,"app_nonce":<base64url>}
```

`)`. `SAS = (uint32 big-endian of HKDF-SHA-256(ikm=T, salt="", info="zag-byoc-sas", 4 bytes)) mod 10^6`.

A six-digit code gives a 10⁻⁶ chance that a different recipient key produces
the same code. An attacker gets one registration per transaction (§6), and the
user types the code rather than approving it, so this is one guess in a
million against the user's own typing.

### 7.2 Plaintext

Canonical JSON:

```json
{"protocol":"zag-byoc-cert-handoff-v1","id":H,
 "p12":<base64>,"password":<string>,"profile":<base64>,
 "nickname":<optional, ≤ 64 chars>}
```

Limits: p12 and profile at most 1 MiB each (as today), password 1–4096
bytes (as today).

### 7.3 Sealing

- The page generates an ephemeral P-256 key pair `E` (WebCrypto, non-extractable).
- `Z = ECDH(E.priv, recipient_key)`.
- `key = HKDF-SHA-256(ikm=Z, salt=T, info="zag-byoc-cert-handoff-v1 key", 32 bytes)`.
- `ciphertext = AES-256-GCM(key, iv=12 random bytes, aad=T, plaintext)`.
- Wire: `{"v":1,"epk":<base64url 65-byte E.pub>,"iv":…,"ct":…}`.

The App recomputes `T` from its own copy of every field. It never uses a
transcript sent alongside the ciphertext. A substituted key, nonce, team,
certificate, origin or expiry therefore fails authentication.

## 8. Threat model

Assets: the private key, its password and the profile (together, the ability
to sign as the user), and the integrity of the App's signing configuration.

| # | Threat | Mitigation | Residual |
|---|---|---|---|
| T1 | Someone obtains the deep link or `H` (a shared screenshot, history, another app registered for `zagstore://`) and registers first | One registration per transaction. The user must type the code the real App shows, and an attacker's code is never displayed to the user. The real App's own registration then turns the transaction into `conflict`. | A user typing a code an attacker reads to them (social engineering). The page says the code only ever comes from Zag Store on this iPhone. |
| T2 | Deep-link code used to fetch credentials | Retrieval needs `R`, which is returned only to the registered App, and the ciphertext opens only with the App's Secure Enclave key | None found |
| T3 | Recipient substitution (gateway or network replaces `recipient_key` after registration) | Key and nonce are in `T`. The SAS the user compares is computed by each side independently. A second registration ends the transaction. | None found |
| T4 | Replay of the payload or a redeem request | Single redemption by compare-and-set. Ciphertext deleted on redemption. `B` and `R` die with the transaction. AES-GCM bound to `T` (which includes `H` and expiry). | None found |
| T5 | Concurrent redemption (two requests with `R`) | Exclusive lock. Exactly one gets 200, the other 410 (tested with parallel clients, §11). | None found |
| T6 | Material extracted from the IPA (anyone with the install link can fetch it) | The IPA contains no credential, secret, `H`, `B` or `R`. The recipient key is generated after installation. The certificate and team in the IPA are public and only used to bind (§5.3 step 4), never to authenticate. | None found |
| T7 | Gateway compromise or retention | After signing, the gateway holds only ciphertext for a key it does not have, plus digests of `B` and `R`. | A compromised gateway can already read uploads at signing time (inherent to BYOC). It could also serve a modified page. That is the inherent web-delivery limit, unchanged by this proposal. |
| T8 | Network attacker | HTTPS for every call, `redirect: "error"`, and the origin pinned in the App to the BYOC hosts. | Same as today's upload. |
| T9 | Stale or abandoned transaction | Absolute 600 s expiry, terminal states, a cleanup sweep, and page and App zeroing secrets on every exit. | Plaintext in a Safari tab that iOS has frozen until it is discarded. That plaintext was already there today, during upload. |
| T10 | Downgrade (page or App without the feature) | `ZBC2` continues to mean "no handoff". The App refuses `v != 1`. An old App ignores the link, and the page then offers manual import. | None found |
| T11 | Malicious certificate pushed to an existing installation | Explicit user code entry. The certificate must match the App's own signing certificate. Existing selection and preferences are never changed silently (§9.3). | None found |
| T12 | Logs and analytics | `H` is logged truncated to 8 characters. Bodies, `B`, `R`, codes and keys are never logged. Analytics events are limited to outcome enums. | None found |

## 9. App behaviour

### 9.1 Validation (before anything is stored)

- Protocol version 1, `id == H`, sizes within the limits in §7.2.
- The p12 opens with the password (existing `FR.checkPasswordForCertificate`).
- The p12 leaf certificate's SHA-256 equals `certificate_sha256`, and the
  profile's `DeveloperCertificates` contains it.
- The profile's team equals `team`. The profile is not expired, and the
  certificate is within its validity.
- The certificate status (Zsign `checkCert`, now verified, Zsign 2174a55) is
  not `revoked`. `unknown` does not block the import, matching existing
  behaviour.

### 9.2 Reuse

The three items are written to a fresh per-handoff directory under the App's
temporary directory, with `NSFileProtectionComplete`. They are passed to the
existing `FR.handleCertificateFiles(p12URL:provisionURL:p12Password:certificateName:isDefault:)`
→ `CertificateFileHandler.copy()` / `addToDatabase()` →
`Storage.addCertificate`, which also runs the existing revocation check. The
directory is deleted on every exit path. Selection uses the existing
`feather.selectedCert` index, and the method uses `ZagSigningPreference`
(`ZagStore.defaultSigningMethod`). No new certificate store or validator is
introduced.

### 9.3 Fresh and existing installations

- **Fresh installation**: there are no certificates, no Apple ID accounts and
  no pairing record, and onboarding has not completed. The App imports the
  certificate, selects it (`feather.selectedCert`), and sets
  `ZagSigningPreference.importedCertificate` (shown as "Certificate").
- **Existing installation**: the App imports the certificate unless one with
  the same leaf SHA-256 is already stored (outcome `duplicate`). It does not
  change the selected certificate, the signing method, Apple ID accounts,
  pairing records or any other preference. It then offers **Use this
  certificate**, which applies the same two settings only when tapped.

## 10. Failure, retry, cancellation, fallback

- **Expiry**: both sides show "Setup link expired" with **Import manually**.
  The page can start a new transaction with **Try again** while it still
  holds the files. If iOS has discarded the tab, the user chooses the files
  again.
- **Cancel**: either side (page with `B`, App with `R`) moves to `cancelled`.
  The ciphertext is deleted.
- **Conflict**: both sides show "Setup was stopped because another device
  answered", with **Import manually** and, in the page, **Try again** (a new
  `H`).
- **Network failure** during redeem: `R` stays valid until expiry. A redeem
  that the gateway completed but whose response was lost cannot be repeated.
  The App reports it as "Setup did not finish" and offers manual import, and
  the page offers **Try again**. A retry never resends the same ciphertext.
- **Manual import** is the existing Certificates → Import flow, always
  available and unchanged.

## 11. Testing (proposed, all synthetic)

- Synthetic identities only: a throwaway CA, synthetic p12 files and profiles,
  generated per run, as in the Zsign OCSP tests. The AppTesters certificate is
  never read, revoked, replaced or altered.
- Gateway state machine (Python, offline): every transition and illegal
  transition; expiry at the boundary; replay; 64 parallel redeems (exactly
  one 200); 64 parallel registrations (exactly one success, then `conflict`);
  wrong-secret 404 indistinguishable from unknown `H`; size limits; a cleanup
  sweep.
- Cryptography: shared test vectors for `T`, the SAS and sealing, produced by
  the WebCrypto implementation (run under Node's WebCrypto) and opened by the
  Swift implementation, and the reverse. Tampering with any transcript field,
  the IV, the tag or the ephemeral key fails.
- App: the import and selection rules of §9.3 on fresh and on populated
  stores (with existing accounts, certificates, a pairing record and
  preferences, all byte-identical afterwards); duplicate detection; every
  validation failure in §9.1 leaving the store unchanged; temporary files
  removed.
- Page: Safari automation on the preview lane only, covering the checkbox
  default, wrong-code lockout, cancel, expiry and the tab reloaded (falling
  back to re-choosing files).

## 12. Proposed implementation and rollout

Everything is behind a compile flag (`ZAG_BYOC_HANDOFF`) in the App and a
lane flag in the gateway, both off by default.

1. **Gateway (preview lane only)**: `byoc_cert_handoff.py` (records, state
   machine, locks, limits), endpoints under `/wp-json/zag-byoc/v1/handoff/`,
   a cleanup-engine rule, and the `ZBC3` flag in the signing gateway. No
   production unit or production plugin file changes.
2. **Page (preview plugin only)**: the checkbox, memory-only retention, the
   WebCrypto module, polling, code entry, cancel and retry.
3. **App**: `ZagCertificateHandoff.swift` (link parsing, Secure Enclave key,
   registration, transcript and SAS, polling, redemption, opening), an import
   adapter over §9.2, a sheet for the code and progress, and routing through
   the existing launch URL queue (`launch.enqueue`).
4. **Tests** as in §11, added to the regression scripts.
5. **Review gates**: this document, then the gateway and page on preview, then
   the App behind the flag, then one physical end-to-end run on preview with
   a synthetic identity. Production only on explicit approval.

## 13. Open questions for review

1. Is six-digit typed confirmation acceptable, or should the code be longer
   (for example eight digits or three words)?
2. Should a confirmed transaction be allowed to start a fresh `H`
   automatically after a lost redeem response, or always need **Try again**
   from the page (proposed: always the page)?
3. Fresh-installation test (§9.3): is "no certificates, no Apple ID, no
   pairing record, onboarding incomplete" the right definition?
4. Should **Automatically configure signing** be remembered per browser, or
   always default to on (proposed: always on, no storage)?
