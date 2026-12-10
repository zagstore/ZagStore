# Apple ID sign-in HTTP 503 at "srp-complete" (2026-12-08)

The first part of this document is the offline analysis, made with no Apple contact. The live result of build 90005, which tested it, follows in "Live result: build 90005" and changes its conclusion.

## Summary
- **Build 90006 signed in** (2026-12-08 10:43 UTC):
  - it reused the 90005 device identity;
  - the sign-in completed at request 3 without 2FA, then the developer token was issued and the Personal Team found.
  - Apple did not ask for 2FA, so the post-2FA path that failed in 90005 was not exercised. See "Live result: build 90006".
- Build 90005 sent every request on a new HTTP/1.1 connection and still got a 503, at request 7 (`reauth-srp-complete`, the SRP completion apple-auth repeats after 2FA). So connection reuse did not cause this failure.
- Everything up to request 7 succeeded at the application level, including Apple's acceptance of the 2FA code.
- Request 7 is built by the same code, with the same headers, as request 3, which Apple accepted. The difference between them is server-side state.
- No client defect in request 7 has been found. Its cause is not established. 90006 adds the diagnostics that can tell the known 503 classes apart, and changes no authentication behaviour.

## Builds examined
| Build | Authentication code |
|---|---|
| Installed on the iPhone 15 Pro Max: Zag Store 1.0.0 (8), re-signed as `com.cwd43.gu29` | Beta 8 build 8 |
| Beta 8 published, `35ad7701` | Identical to build 8 in `FreeAccount/` and `AppleAuthCore/apple-auth` |
| Beta 9, `9f08f30e` (90004) and `beta9/duo-native` | Same transport and stage logic. Adds the per-account `account-<uuid>` machine scope for desktop-transferred identities |
| apple-auth | `98c862f7` (v0.1.3) plus `0001-surface-grandslam-em.patch`. No upstream commits since |

Every Store build presents `.macLegacy` on all requests through apple-auth `headers_json`:
- `X-MMe-Client-Info: <MacBookPro13,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>`
- `User-Agent: akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0`

So the November `macOS;` edge rejection does not apply.

## Request sequence (apple-auth `grandslam_login`, authentication.cpp)
`aauth_client_provision` makes no requests when a profile is stored. The sign-in view provisions before the password is sent, so a sign-in issues these requests:

1. `GET gsa.apple.com/grandslam/GsService2/lookup`
2. `POST …/GsService2` with `o=init`
3. `POST …/GsService2` with `o=complete`. A 2FA account continues:
4. 2FA requests:
   - SMS: `GET secondaryAuth`, then `PUT …/verify/phone`, then `POST …/verify/phone/securitycode`. These send JSON with `Content-Type: application/json`, so AltSign#62's 415 does not apply.
   - Trusted device: `GET trustedDeviceSecondaryAuth`, then `GET validateCode`.
5. `init` and `complete` again
6. `apptokens`, when the developer session is exchanged

## Finding 1: one connection for the whole sign-in
`ZagAppleAuthTransport` held one lazy `URLSession` per sign-in, so every request above shared its connection pool.

AltStore#1782 (measured 2026-09-06) found that `gsa.apple.com` answers two requests per keep-alive connection. The third and later requests get `503 text/html`. The second response still advertises `Keep-Alive`, and retrying on the same connection fails again. `developerservices2.apple.com` has no such limit.

With the lookup counted, SRP complete is the third request. A 503 at "srp-complete" is exactly what this produces.

The other clients follow the same pattern:
- AltSign failed at `apptokens`, because its lookup is not on the connection.
- Zag Loader's Rust GrandSlam client sends `Connection: close` on every request (`zag-isideload/src/auth/grandslam.rs`), so it never reuses a connection.

Not explained: experiment E3 (2026-11-24) got three 200 responses through this same transport. Either the edge enforces the limit per node or by rollout, or that run's requests used separate connections. The fix holds in either case.

## Finding 2: the stage label could not tell request 3 from later requests
`signInStage(requestCount:)` mapped every count of 3 or more to `srp-complete`, and the displayed detail showed neither the request number nor the trace.

- A 503 from a 2FA request surfaces through apple-auth's `(HTTP 503)` text as `.httpError`, so it would also read "srp-complete".
- If the person saw a 2FA prompt before the error, the failure was after SRP complete.
- Under Finding 1, a shared connection fails at request 3, before any prompt.

## Finding 3: stale-profile recovery deleted the identity first
When a stored profile failed, `anisetteHeaders(allowProvisioning:)` deleted the `device` scope and then provisioned again. Provisioning is lookup, start and finish: three gsa requests, so on a shared connection it failed at finish. The device identity that direct sign-in tokens are bound to was then gone.

## Identity and state association
This was checked, and nothing implicates it:
- Direct sign-in uses scope `device` and a temporary credential scope.
- `completeAuthentication` moves the token to `native-account-<uuid>` and removes any transferred `account-<uuid>` identity, because the new token belongs to this device's identity.
- `nativeAccount(accountID:)` selects `account-<uuid>` only while that identity exists. A Keychain read failure keeps the transferred scope rather than silently using `device`.

A desktop transfer cannot change what direct sign-in sends: it uses `device`. Neither path changes any header beyond `.macLegacy`.

## Classification (before the live test)
The offline evidence pointed to a connection-reuse incompatibility with Apple's current edge behaviour. The live test below shows that this does not explain the 90005 failure. It may still explain Beta 8's: Beta 8 labelled every request from the third on as "srp-complete", so its failing request is unknown.

## Changes (Zag Store branch `beta9/auth-503-transport` on `9f08f30e`)
1. A fresh ephemeral `URLSession` per request, released with `finishTasksAndInvalidate`.
   - It covers sign-in, 2FA, developer-session exchange and ADI provisioning.
   - No retry was added. Retry-After is still only recorded.
2. Each request is labelled from its path and its allowlisted GrandSlam `o`:
   - `lookup`, `srp-init`, `srp-complete`, `sms-delivery`, `code-submission`, `verification-request`, `reauth-srp-*`, `apptokens`, `start-provisioning`, `finish-provisioning`.
   - The failure detail reads, for example: `request 3 srp-complete · HTTP 503 · trace lookup 200 > srp-init 200 > srp-complete 503 (text/html, retry-after 60)`.
   - `content-type` joins `retry-after` on the response-header allowlist. No body or other header is kept.
3. Stale-profile recovery keeps the stored profile until a replacement saves.
   - The rule is `provisioningWithRecovery`, which host tests cover.
4. Each request's session has its own delegate. From the task metrics it records whether the connection was `new` or `reused` and its protocol (`h2`, `http/1.1`).
   - After every native sign-in, the Zag Store log records the sanitized trace, the developer-session outcome and the team count.
5. The Rust GrandSlam client (zag-isideload) is HTTP/1.1 only, with no idle pool. The iOS app links it, but with network access compiled out (see the audit below).

Offline tests:
- `scripts/test-zag-on-device-anisette.sh`: a `URLProtocol` stub serves 200, 200, then 503 text/html per connection.
  - Control: a shared connection fails at request 3.
  - Fixed transport: all 8 requests of a 2FA and developer-session sign-in succeed on 8 connections.
  - Labels are correct and carry no request content.
- `scripts/test-zag-native-signin.sh`: the diagnostic format.
- Failed identity replacement:
  - one fresh attempt, nothing deleted, the stored identity kept;
  - a successful replacement is saved;
  - no re-provisioning without permission;
  - `anisetteHeaders` contains no `store.delete`.

## Not changed
- Header identity and apple-auth.
- Rate-limit handling, with no automatic retries.
- Keychain scopes, sessions, certificates, pairing.
- The developer portal transport (no limit there).

## Ecosystem audit: every Apple transport (2026-12-08)
| Component | Apple hosts | Before | Now |
|---|---|---|---|
| Zag Store `ZagAppleAuthTransport`: ADI provisioning, sign-in, 2FA, apptokens | gsa | One `URLSession` (pool) per operation; HTTP/2 possible | One session, so one connection, per request; metrics record `new`/`reused` |
| Zag Store `ZagURLSessionTransport` via `ZagNativeDeveloperPortal`: teams, certificates, profiles | developerservices2 | One session per portal | Unchanged: this host serves 4 or more requests per connection (AltStore#1782), so the limit does not apply |
| Zag Store `zag-apple-bridge` with zag-isideload | gsa, developerservices2 | Linked into the iOS app, but built without `live`: network access compiled out | The client fix is ported for consistency |
| Zag Loader `DesktopAnisette.swift` `ProvisioningTransport`: lookup, start, finish | gsa | One lazy session for all three, so finish met the limit. A 503 was retried on the same connection | One session per attempt; a 503 is not retried |
| Zag Loader zag-isideload `GrandSlam` (reqwest): sign-in, 2FA, apptokens, developer services | gsa, developerservices2 | Pooled client with `http2` enabled. `Connection: close` alone does not ensure a new connection: HTTP/2 forbids the header and multiplexes every request onto one connection | `http1_only()` and `pool_max_idle_per_host(0)`: every request opens its own connection |
| Zag Loader remote anisette (`RemoteV3AnisetteProvider`) | the configured host | Opt-in only, behind an explicit confirmation; native is the default | Unchanged; not Apple |

Native anisette is unchanged on both sides:
- No external anisette server was added.
- No identity rotation or extra provisioning was added.
- No retry was added. The Loader now retries less, since a 503 is no longer retried.

Regression tests for the limit:
- iOS: `scripts/test-zag-on-device-anisette.sh`.
- Loader desktop provisioning: `tools/zag-loader/test-desktop-anisette-transport.sh`. A `URLProtocol` edge stub covers lookup, start and finish, with a control that fails at finish on a reused connection.
- Rust: `every_request_gets_its_own_connection`. A local TCP server answers 503 from the third request on a connection and counts real TCP connections:
  - a pooled client gives 200, 200, 503, 503 on 1 connection;
  - the fixed client gives four 200s on 4 connections.

### State preserved when a stage fails
- **Zag Store direct sign-in:**
  - Credentials go to a temporary scope and move to the account only after Apple authenticates and the developer session succeeds.
  - Any failure leaves the existing sessions, tokens, certificates, profiles and pairing records untouched.
- **Zag Store ADI re-provisioning:** the stored identity is replaced only by a successful save (commit "Keep the stored ADI profile…").
- **Zag Store desktop transfer:** `replacingTransferredIdentity` writes the identity before the token and restores the previous identity if the import fails (existing behaviour, covered by `ZagNativeAppIDIntegrationTests`).
- **Zag Loader:**
  - `NativeAnisette.headers` writes ADI state only after a successful provision, and never deletes it.
  - A saved developer session is deleted only when it has expired or Apple explicitly rejects it. A transient network failure keeps it.

## Live result: build 90005 (2026-12-08)
One approved sign-in by the account holder on the iPhone 15 Pro Max (iOS 27.2.1), as "Zag Auth Check" `app.zagstore.ios.authcheck` 1.0.0 (90005), installed beside the untouched Beta 8 app. The account holder entered the credentials and approved 2FA on a trusted device. There was no retry.

Zag Store log, retrieved over USB, verbatim:
```
2026-12-08T10:00:38.096Z [WARN] [Apple Sign-In] Sign-in failed. requests 7: lookup 200 (text/x-xml-plist, new, http/1.1) > srp-init 200 (text/x-xml-plist, new, http/1.1) > srp-complete 200 (text/x-xml-plist, new, http/1.1) > verification-request 200 (text/html, new, http/1.1) > code-submission 200 (text/x-xml-plist, new, http/1.1) > reauth-srp-init 200 (text/x-xml-plist, new, http/1.1) > reauth-srp-complete 503 (text/html, new, http/1.1) · developer session none
```

### Confirmed
| # | Request | HTTP | What else is established |
|---|---|---|---|
| 1 | lookup | 200 plist | apple-auth requires a `urls` dictionary, or it stops |
| 2 | srp-init | 200 plist | `Status.ec` 0, else apple-auth stops (`status()`); SRP salt, B and iterations present |
| 3 | srp-complete | 200 plist | `ec` 0; Apple's M2 proof verified, so the password was correct; the session decrypted; the state was 2FA required |
| 4 | verification-request (`trustedDeviceSecondaryAuth`) | 200 HTML | the push to trusted devices; HTML is its normal response |
| 5 | code-submission (`validateCode`) | 200 plist | `ec` 0 (`verify_grandslam_two_factor`): Apple accepted the code |
| 6 | reauth-srp-init | 200 plist | `ec` 0, with new SRP parameters |
| 7 | reauth-srp-complete | 503 HTML | — |

- **Fresh connections:** the per-request task metrics report every request on a `new` HTTP/1.1 connection. This comes from `URLSessionTaskMetrics.isReusedConnection`, not from the session design.
- **No redirect:** a 3xx would have been the recorded status, since redirects are refused.
- **No Retry-After:** the header is on the allowlist and would be in the trace.
- **Not recorded by 90005:** durations, transaction counts and body sizes; the device-identity provisioning trace (a separate transport, not logged); the response `Date`.
- **Nothing was retried** and nothing was deleted. The Beta 8 installation (`com.cwd43.gu29`, build 8) was not touched.
- **Separate identity:** the side-by-side app has its own Keychain group (`V54K5JYGS4.*`) and was newly installed, so it cannot read Beta 8's stored identity. Request 1 therefore ran on a device identity provisioned moments before. This follows from the setup; the log does not record it (90006 does).

### What differs between request 3 (200) and request 7 (503)
Source audit, apple-auth 0.1.3 `grandslam_login` (authentication.cpp):
- Both are built by the same `post` closure: fresh anisette (`authentication_headers(fresh_headers, clock())`), a new `cpd` from those headers (`client_data`), and the same operation fields (`M1`, `c`, `o: complete`, `u`).
- Attempt 1 constructs a new `SrpHandshake`. Its `c` and SRP parameters come from request 6's response, so no SRP state carries over from attempt 0, and none should.
- Headers: `.macLegacy` goes in as apple-auth's global `headers_json` override, merged into every request. Client-Info and User-Agent are therefore identical on all seven requests. The 2FA requests also add the `X-Apple-Identity-Token` and Xcode app-info headers; neither reaches the SRP requests (`trusted_device_headers` copies them).
- Cookies: none are sent. `httpShouldSetCookies = false` was already set in Beta 8's single session. Rust (reqwest without the `cookies` feature) sends none either. The per-request change dropped no cookie state.
- Transport settings: apart from connection lifetime, every per-request session has the same settings as Beta 8's single session. A test checks this.

So request 7 differs from request 3 only in its fresh ephemeral values (time, OTP, SRP keys) and in Apple's state: by then a 2FA code had been accepted for a newly provisioned identity.

### Zag Loader comparison
Loader's Rust client (`zag-isideload/src/auth/apple_account.rs`) follows the same order:
- `login_inner`, then `NeedsDevice2FA` → GET `trustedDeviceSecondaryAuth`;
- then GET `validateCode` with `security-code`, checking `ec` (a -21669 wrong code lets the person try again);
- then `NeedsLogin` → `login_inner` again: fresh anisette, new `cpd`, new SRP client.

It also sends `X-Xcode-Version` and `X-Apple-App-Info: com.apple.gs.xcode.auth` on every GrandSlam request, and `Connection: close` on complete. Those are its only differences from apple-auth's SRP requests. SideStore#1745 reports that neither header affects the edge's 503. The Loader uses the same `.macLegacy` identity values. Its README records an operator-reported desktop sign-in and installation with native anisette (late November). That report has no request trace and does not say whether a 2FA re-authentication took place, so it does not show whether a post-2FA completion succeeds.

### Earlier live 2FA runs on this configuration
`APPLE-AUTH-2FA-PLAN.md`, 2026-11-24, the same `.macLegacy` headers:
- Attempt 1: six 200s, with the code accepted and `reauth-srp-init` returning 200. Our own request ceiling then refused `reauth-srp-complete`, so it was never sent.
- Attempt 2 authenticated at request 3 without 2FA, because the identity was then trusted.

The post-2FA `reauth-srp-complete` has therefore never been observed succeeding in this project; 90005 is the first time it was sent.

### Upstream reports, checked against this trace
| Report | Finding | Applies here? |
|---|---|---|
| AltStore#1782 | Two requests per keep-alive connection, then 503 (body 477 bytes) | Not to 90005: every request had a new connection |
| AltStore#1880 | `macOS;` client-info dropped at the edge with a 503 and a 190-byte body, before credentials | No: we send `Mac OS X;`, and requests 2, 3 and 6 to the same endpoint passed |
| SideStore#1745 | The same `macOS;` rejection. Its working pair is exactly our `.macLegacy` pair. One comment reports that an ADP account needs a current OS version with a matching User-Agent at 2FA | The edge filter, no. The ADP comment concerns a 2FA error message, not a 503 |
| AltStore#1842 ("503 after 2FA") | Mixed causes: (a) a User-Agent of a 10.12-era CFNetwork with a current client-info gave "mostly" 503 in a credential-free test. A User-Agent fix was proposed (AltStore PR #1851), and several reporters found AltServer 1.8.3 resolved it; the 1.8.3 changes themselves were not checked; (b) Mac clock resync; (c) waiting or a VPN; (d) ADP suppressing codes | (a) is the same kind of inconsistency we present (see below). (b) we cannot tell yet: 90005 did not record the clock offset. (d) no: the code arrived and was accepted |
| SideStore#1793 | Community configuration guide: remote anisette, auto-rotation off, reset adi.pb | No. It depends on a third-party anisette server and identity resets; not adopted |
| SideStore#1446 | init and complete 200, then `apptokens` 503 HTML; anisette changes made no difference | A different stage (request 8 for us). It shows a 503 HTML after a successful SRP complete happens elsewhere too |

**User-Agent vs Client-Info.** We present `<Mac OS X;26.6;25F84>` with `akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0`. Darwin 16.7 is macOS 10.12.6, so the two disagree. A Mac on 26.x sends Darwin 25 (this Mac, on 26.7.3: CFNetwork 3860.700.1, Darwin 25.6.0). AltStore#1842 found a 503 for this kind of disagreement. Against it: the same pair passed on requests 1–6 today and on every request on 2026-11-24, so the edge does not reject it outright. Whether Apple weighs it at the post-2FA step cannot be decided from source.

### Causes for request 7, ranked by evidence
Confirmed not the cause:
- Connection reuse.
- Request construction: request 7 has the same code, headers and settings as request 3, which got 200.
- Cookies or other transport state.
- The `macOS;` edge filter.
- A wrong password or rejected 2FA code: M2 verified and `ec` was 0.

Unverified hypotheses (none tested):
1. An Apple-side decision at the post-2FA completion for a device identity provisioned moments earlier. It fits the trace: the identity was new, and the step that grants a trusted session was the one refused. Nothing local can confirm it.
2. The User-Agent / Client-Info inconsistency as a factor at that step (AltStore#1842). It is plausible but conflicts with the consistent 200s on the same headers.
3. Throttling of an account that had several recent failed attempts (Beta 8's earlier 503s on the same day). There was no Retry-After and no 429.
4. Clock offset (AltStore#1842 (b)). It would more likely have affected every request; 90006 records the offset.
5. A transient Apple service problem.

### 90006: diagnostic build, no authentication change
No justified authentication correction exists yet, and none is made. 90006 records what 90005 could not:
- Per request:
  - **body size** in bytes, without the content: AltStore#1880 and #1782 show the edge-filter 503 (190 bytes) and the connection-limit 503 (477 bytes) differ;
  - **duration**;
  - **transaction count**;
  - **redirect count**, when nonzero;
  - **clock offset** from Apple's `Date` header, in whole seconds (only the difference is kept, never the date);
- **Device identity:** whether this sign-in provisioned a new identity or used a stored one, with the provisioning trace.

On-screen detail stays short. The log line becomes, for example: `reauth-srp-complete 503 (text/html, 190 B, new, http/1.1, tx 1, 55 ms, skew +0s)`.

A User-Agent change matching the presented OS (hypothesis 2) is a deliberate identity change, so it is left to a separate decision. Making it in the same build as other changes would leave its effect unmeasurable.

### Offline coverage added
`scripts/test-zag-on-device-anisette.sh` 7l replays the exact 90005 trusted-device sequence, plus `apptokens`, through the real transport against a scripted gsa stub:
- 8 requests on 8 connections, labelled as observed;
- Client-Info and User-Agent unchanged on every request;
- re-authentication with the same header set as the first exchange;
- 2FA headers only on their own requests;
- no cookies, and the transport settings of Beta 8;
- a 503 injected at each of the 8 stages, which stops the flow with nothing sent after it;
- the new body-size, timing and clock facts.

The SRP and 2FA cryptography inside apple-auth cannot run offline: every request needs anisette from a provisioned ADI state, and provisioning needs Apple's signed responses. It was audited from source above instead.

## Live result: build 90006 (2026-12-08)
One approved sign-in by the account holder. 90006 was installed over 90005 as an update with the same bundle identifier, signing identity, entitlements and profile, all compared byte for byte. The app's data container survived, and Zag Store build 8 was not touched.

Zag Store log, retrieved over USB, verbatim:
```
2026-12-08T10:43:36.247Z [WARN] [Apple Sign-In] Device identity existing. requests 0
2026-12-08T10:43:39.202Z [WARN] [Apple Sign-In] Sign-in succeeded. requests 4: lookup 200 (text/x-xml-plist, 30482 B, new, http/1.1, tx 1, 858 ms, skew -1s) > srp-init 200 (text/x-xml-plist, 1452 B, new, http/1.1, tx 1, 514 ms, skew -1s) > srp-complete 200 (text/x-xml-plist, 23509 B, new, http/1.1, tx 1, 956 ms, skew -1s) > apptokens 200 (text/x-xml-plist, 1409 B, new, http/1.1, tx 1, 508 ms, skew +0s) · developer session ok
2026-12-08T10:43:39.902Z [WARN] [Apple Sign-In] Teams 1, Personal Team present
```

### Confirmed
- **Identity reused:** the identity provisioned during 90005 was used, with no provisioning requests (`existing. requests 0`).
- **Authentication:** `srp-complete` returned 200 with an authenticated state. apple-auth returns at request 3 only when the session is authenticated, with M2 verified and no 2FA requested.
- **App token:** `apptokens` 200; the developer session is `ok`, meaning an unexpired token was obtained.
- **Personal Team:** one team, the Personal Team, was retrieved.
- **Session persisted:** the log line "Sign-in succeeded" is written only after `completeAuthentication` stores the session and token in the account's Keychain scope.
- **Connections:** every request was on a new HTTP/1.1 connection with one transaction. No Retry-After was sent; the clock offset was -1 to 0 seconds.
- **Not exercised:** Apple requested no 2FA, so there was no verification, code submission or post-2FA SRP. **The post-2FA SRP completion that failed in 90005 has still never been observed succeeding.**

### 90005 and 90006 compared
| | 90005 | 90006 |
|---|---|---|
| Device identity | provisioned for this app moments before | the same identity, reused |
| Apple's state after `srp-complete` | 2FA required | authenticated |
| Requests | 7, ending `reauth-srp-complete 503` | 4, all 200 |
| Client-Info / User-Agent | `.macLegacy` (26.6 / 10.12 pair) | the same |
| Transport | one new HTTP/1.1 connection per request | the same |

The only difference in what the client sent is the trust state Apple held for the identity. The code accepted in 90005 made the identity trusted, so 90006 needed no 2FA. The same thing happened on 2026-11-24: attempt 1's accepted code let attempt 2 sign in at request 3.

### What this establishes
- **Confirmed:** the native, connection-per-request sign-in works end to end for an identity Apple already trusts, including token, team and storage.
- **Confirmed twice:** after Apple accepts a 2FA code, the next sign-in on the same identity needs no code. This holds even when the post-2FA completion failed (90005) or was never sent (2026-11-24).
- **Not established:** why the post-2FA SRP completion got 503 in 90005. A first sign-in on a new identity takes that path. The 90007 User-Agent change stays untested, on branch `beta9/auth-503-ua`.
- **Not established:** whether connection-per-request was needed for 90006's success. Every request used a fresh connection, so this run cannot show whether a shared one would have failed. It is kept because desktop ADI provisioning demonstrably failed on a reused connection (Zag Loader `7427033c`), and it costs one TLS handshake per request.

### Consequence for the release
- The release keeps the 90006 behaviour unchanged.
- A first sign-in that fails after an accepted code now explains that the code was accepted, nothing changed, and a later sign-in may need no new code. This is based on the two observations above.
- It states Apple's Retry-After when given.
- It does not retry, wait, rotate or re-provision on its own.
- A stored device identity is replaced only when apple-auth cannot load it: `aauth_client_create` refuses it before any request (status 2 or 6; `scripts/test-zag-apple-auth-corrupt-state.sh`). apple-auth reports a provisioning failure only as a coarse status, which cannot separate an identity rejection from a 503, a 429, a lost connection or an unexpected 200. So none of these triggers a replacement.

## Recovery for affected people
Nothing needs resetting. A failed sign-in stores nothing outside its temporary scope:
- Existing Apple ID sessions, developer tokens, signing certificates, installed apps and pairing records are untouched.
- The device ADI identity is untouched; it is not re-provisioned on a 503.

The cause of the post-2FA 503 is not established, so no update is yet known to fix it. Repeated attempts add to Apple's rate-limit count and send more 2FA prompts, so they should be spaced out rather than repeated.
