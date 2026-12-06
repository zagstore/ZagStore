# Beta 6: iOS/iPadOS 16 lockdown transport (2026-11-30)

Branch `claude-ios16-legacy-restoration`. Physical validation is still
required; nothing below has been run on a device yet.

## Diagnosis (Phase A)

Source evidence, without device logs (no iOS 16 simulator runtime is
installed and the iPad6,4 was not connected):

| Finding | Evidence | Effect | Fix |
| --- | --- | --- | --- |
| `.sheet` and `.onAppear` attached to a `Group` of three sections in `TunnelView` | SwiftUI applies a modifier on a `Group` to each child inside a `List`; the same Boolean drove three sheet presenters | Import Pairing File could start competing presentations | One presenter, attached to the list (`ZagLegacyInstallationView`) |
| `TimelineView(.animation)` in the Status row | Redraws the row every display frame while visible | Continuous main-thread work on A9X hardware | Removed; status is event-driven |
| Heartbeat `_startHeartbeat(provider: &provider)` | An `inout` access to `HeartbeatManager.provider` lasted for the whole heartbeat loop; installs and inventory read the same pointer from other threads and a restart overwrote it without freeing | Data race on a native handle; leaked providers | Providers are owned per session/operation (`makeProvider`) and freed |
| Heartbeat loop exit test compared a captured value with itself | `sessionId != currentSession` on two copies of the same parameter | Every Restart Heartbeat left the old loop running forever | Loop checks the shared session id |
| `HeartbeatManager.start` took `restartLock` on the caller's thread | Called from SwiftUI buttons and `FR.movePairing` on the main thread | The main thread could wait for a lock shared with device threads | `start` only enqueues on a serial control queue; the lock is never held across I/O |
| Unreachable device was never retried | `_establishHeartbeat` returned without scheduling a restart | Heartbeat stayed dead after LocalDevVPN connected | Backoff retry while enabled |
| iOS 16 had no installation backend beyond `InstallationProxy` | RPPairing workers, inventory, profiles, renewal and handoff all called the RPPairing core | Signing, renewal and Signing Setup could not finish | Gateway routing (below) |
| Mobile Data Fix and the VPN indicator probed port 49152 | No RemotePairing service on iOS 16 | Indicator always failed; a cellular install could be offered the Mobile Data shortcut wrongly | Probe the selected transport's port (62078) |
| Apps tab icon redrawn at 10 fps whenever a Zag Store update is available | Native tab bar re-snapshots the bitmap each frame | Constant main-thread work on Beta 5 devices that see Beta 6 | Spectrum is static on iOS 16 |

Not proven: which of these produced the reported freezes. Beta 6 therefore
logs every main-thread stall of 200 ms or more on iOS 16 (Settings → View Logs,
category Performance) so the physical test can confirm.

## Architecture (Phases B–D)

- `ZagDeviceTransport.current` is the only transport decision: lockdown on
  iOS/iPadOS 16, RPPairing on 17 and later (RemotePairing first shipped in
  iOS 17; this matches the boundary already used by the install dispatchers).
- `ZagRPPairingCore` is the device gateway for both. Each native worker entry
  point (install, uninstall, inventory, icons, profiles, health check) runs
  either the Rust RPPairing worker or `ZagLegacyLockdownWorker`. Both report
  the same callback codes, so job ownership, retries, self-update rules,
  installed-app identity checks, Refresh All and profile-only renewal are
  shared rather than duplicated.
- Lockdown identity: the UDID comes only from a lockdown session the device
  accepted with the pairing's host certificate. It is bound to the pairing's
  HostID; a different pairing never inherits it. A pairing file that names a
  different UDID is an identity mismatch.
- Signing Setup: the bootstrap path (no pairing) is transport-free; the
  paired path uses the lockdown inventory. Envelope, certificate, bundle,
  account, expiry and replay checks are unchanged. The desktop protocol is
  unchanged.
- Unsupported on iOS 16, with an explanation: on-device pairing creation,
  House Arrest diagnostics, SideStore pairing transfer.

## Compatibility and performance audit (second pass)

| Area | Finding | Change |
| --- | --- | --- |
| Settings, Certificates | `ZagNativeAppleIDs.catalog()` (1 + 2 × accounts keychain reads, possibly a write) ran during rendering, twice per certificate card | Account state is read once with the certificate list (`ZagCertificateAccountSnapshot`) |
| Library update decorations | Four `TimelineView`s at 30 fps run whenever updates exist; the update progress surface ran at full display rate | `ZagUpdateDecorationPolicy`: 12 fps ambient and 30 fps progress on iOS 16; iOS 17+ unchanged |
| Mobile Data Fix readiness | Probed RemotePairing (49152), so on iOS 16 it always reported "RemotePairing did not become reachable" | Probes the selected transport's port and names it |
| Diagnostics entry points | Settings (three links and a route) and Library opened RemotePairing diagnostics on iOS 16 | `ZagDeviceDiagnosticsView` selects lockdown diagnostics on iOS 16 |
| Navigation | One sheet-root `NavigationView`, one value `navigationDestination` at a stack root, no destinations inside lazy containers | No change needed |
| iOS 17+ APIs | Availability is compiler-checked against the 16.4 minimum; the build has no availability errors | No change needed |
| Polling and animations | Remaining loops are bounded or user-initiated; `repeatForever` animations run in the render server | No change needed |
| Transport | No feature calls the Rust RPPairing core outside the gateway; every native worker branches by `ZagDeviceTransport.current` | — |

Not measured on hardware: frame times and CPU. The stall log (Settings ›
View Logs, Performance) is the evidence to collect.

## Desktop pairing delivery and Signing Setup (Phases 2–3)

- Protocol and contract: docs/PAIRING-HANDOFF-PROTOCOL.md.
- After the identity step, Signing Setup offers "Use Pairing from This Mac"
  when the bootstrap advertises `pairingTransfer`. Nothing is requested before
  the user agrees. A different existing pairing is replaced only after a
  second confirmation and a successful live check. Otherwise it is restored,
  including after an interrupted run at the next launch.
- Pairing and installation are reported separately:
  - Pairing is `staged` (record valid, not yet confirmed) or `activated`
    (confirmed by a session with the exact UDID).
  - Installation ownership is verified separately. On the Installation
    screen this is the new **Self-Renewal** row: Ready, or Not Verified when
    only pairing exists.
- Desktop Apple ID transfer now works when Apple IDs are already signed in:
  - A different Apple ID is added without changing the others or the active
    selection.
  - An expired session of the same Apple ID is renewed in place, keeping its
    saved session.
  - Usable sessions are never overwritten, and signed-out Apple IDs are never
    resurrected.
- Unchanged:
  - Signing method selection: a completed desktop identity transfer selects
    Apple ID signing, as before.
  - Original signing ownership and certificate binding.
  - Refresh All concurrency.
  - Certificate-signed copies (`app.zagstore.ios`): they never receive a
    bootstrap.

## Integration review: Zag Loader `a5566639` / `fffdd811`

Zag Loader's sender (formerly zLoader; branch `claude-apple-auth-phase-c`,
`a5566639`) was
reviewed against the contract and run against Zag Store's receiver code by
`scripts/test-zag-pairing-zloader-interop.sh` (simulated device).

The later head `fffdd811` adds ARM64 CI, pinned native-usb dependencies,
the "Zag Loader" display name and the contribution URL
`https://zagstore.app/contribute`. It does not touch `handoff.py`,
`DesktopHandoff.swift`, `zag_installer.py` or `native-usb/src`, so the
results below apply to it. Zag Store never names the desktop app in its
interface (it says "the Mac"), so the rename needs no app change. The
bundle is still `zLoader.app` while its display name is "Zag Loader". That is
harmless, but keep it in mind for install paths and support instructions.

**Matches the contract:**

- Wire wrapper, labels, size limits (32 KB record, 64 KB payload, 96 KB wire).
- Request checks: HMAC, version, bootstrap, device (bootstrap and USB
  target), bundle, transport, accepted format, expiry window, recipient,
  transaction.
- Sealing: X25519, HKDF salt SHA-256(exact request bytes), info string,
  AES-GCM with the request bytes as AAD, sorted-key response.
- Acknowledgements: transaction binding, the null transaction only for
  `declined`/`unsupported`, Swift's omitted nil keys, the HostID digest
  checked for `activated`/`staged`/`unchanged`, and `staged` kept distinct
  from `activated`.
- Interrupted delivery resends the identical wire. The app ignores the
  partial file until it authenticates.
- A dedicated host is paired (new HostID and BUID, Trust prompt on the
  device). The Mac's own usbmuxd record is never exported, and the Mac's
  trust is checked again afterwards.
- Opt-in only: `ZAG_PAIRING_HANDOFF_DEV=1` with the `native-install-dev`
  helper, iPhone/iPad on 16.4–16.x over USB. With the 1.0.0 default (`0`)
  there is no `pairingTransfer` and Zag Store shows no pairing step; manual
  import is the path.

**Discrepancies and how they were resolved:**

| Finding | Resolution |
|---|---|
| The Mac answers one request per setup; the app offered Try Again after the Mac had answered, which could only time out | App: Try Again only when the request never reached the Mac |
| Each run pairs a new host, so a rerun always asks to replace and `unchanged` cannot occur | App copy explains it; contract recommends the Mac keep host digests and warn first (Zag Loader, not required for 1.0.0) |
| After `kept`/`rejected` the new host stays trusted on the device, unused | Contract recommends the Mac unpair it (Zag Loader, not required) |
| The dedicated host raises a Trust prompt that the app did not mention | App: hint under "Waiting for the Mac…" |
| The app's library also needs `RootPrivateKey` and `WiFiMACAddress` | Documented; lockdown `Pair` records include both |
| The Mac gives the app no failure signal if dedicated pairing fails (for example Trust denied); the app waits until setup expires | Left as is for v1: no protocol change without agreement. The app then says to start setup again |

Zag Loader's own `test_handoff.py` (16 tests) passes, and its
`DesktopPairingInteropTests` passes with the helper built from this branch's
envelope file.

## Regression failure classification (candidate `83a0b8fc`)

43 of 63 suites passed at `83a0b8fc` (46 with the corrections below). Every failure below also fails on the untouched
baseline `bad80a72` or comes from the environment, and none involves the
iOS 16 work. Logs are kept with the candidate IPA in
`~/Documents/ZagStore-Experimental-Builds/Beta6-1.0.0-build6-83a0b8fc/`.

**Obsolete tests.** The product changed and the check did not. Each needs
its pin or file list updated, not an app change.

| Suite | Why it fails |
|---|---|
| `update-morph` | Pins an older `RPPairingCore/build-rust.sh`. All 61 rendering checks pass |
| `pairing-interface` | Compares Installation view sections with commit `4d1b426a` |
| `self-update-recovery` | Counts `throw`s against completion clears: 2 guards before the completion is stored now (4 throws, 2 clears, all correct). The Rust check expects a bare `run_gate4_install(...).await`, which is now wrapped in a 30-minute `timeout` |
| `import-integrity`, `on-device-anisette` | Their compile lists lack newer files (`ZagIPAArchiveSafety`, `ZagSigningScope`) |
| `imported-identity` | Script defect: copies from `/scripts/...` (empty root variable) |
| `apple-bridge`, `free-account-release-binary` | Assume native free-account signing (`ZAG_ZSIGN_STRICT`, `ZagIsideloadAuthenticationService`) is not in production builds. It now ships. **Owner to confirm** that this is the intended product state |
| `free-account-signing` | Requires the signing handlers to equal the base branch |
| `g5-experiment-link` | G5 experiment configuration, outside the product build |

**Environment.**

| Suite | Missing |
|---|---|
| `existing-account`, `g5-experiment`, `zsign-branch` | The `zag-free-account-signing` ref |
| `g5-experiment-binary`, `package-guard`, `native-signing-readiness` | Required arguments (a built app or mode) |
| `zsign-real-certificate` | `ZAG_REAL_APP` (skipped) |
| `v2-vector-conformance` | Python `cryptography` package |
| `free-account-e2e` | Aggregate: its failing stages are the suites above |

**Resolved after classification (`apple-accounts-ui`, `apple-bridge`,
`free-account-release-binary`):**

- **`apple-accounts-ui`: not a defect.** Since `abe851c6` (25 Nov) the
  provisioner reports a lost certificate response as
  `certificateRequestUnresolved` immediately, never as a retryable network
  error. The request is journalled as unconfirmed before it is sent, and the
  next attempt only reads the team's certificate listing. The unit test
  (`ZagAppleAccountsTests`) was updated then, but the in-app simulator
  self-check still expected `.network` first. Its expectation now matches,
  and it still asserts exactly one submission across both attempts. The
  suite passes. A lost response cannot cause repeat issuance.
- **`apple-bridge` and `free-account-release-binary`: updated to the
  intended architecture.** Free Apple ID signing ships in production. The
  tests now require:
  - `ZAG_ZSIGN_STRICT`/`ZAG_APPLE_BRIDGE`/`ZAG_APPLE_AUTH_ADI` only in
    device (`[sdk=iphoneos*]`) conditions;
  - `ZAG_LIVE_EXPERIMENT` never committed;
  - the three live gates opening only under it;
  - the signing gate bound to strict signing and the native engine.

  They still reject simulation, test credentials, the debug lab and the G5
  experiment in the binary. Both pass, and both fail as expected on mutated
  copies.

### Reconciliation completed (2026-12-01)

**58 of 63 suites pass**: 57 in the full run, plus
`free-account-release-binary` on a fresh unsigned Release device build
(24.9 MB executable; free Apple ID signing present, no simulation UI,
test credentials or G5 experiment). The full set was run with
`ZAG_ZSIGN_BRANCH=origin/zag-free-account-signing`, which is exactly the
reviewed Zsign pin `f34e51a`. The remaining five need inputs, not code
changes (see the last table).

Each obsolete check was narrowed to what it protects. None of these
changes weakens a security check.

| Suite | Change |
|---|---|
| `update-morph` | Scope checks compare `ea191fff` with `d10a2164`, the last state the guard was reviewed against, instead of the moving tree. Behaviour checks still run on current source. |
| `pairing-interface` | Cleanup logic is still pinned to `4d1b426a`, unchanged. Diagnostics are pinned to `07b29e1c` (the reviewed port override). The LibraryView pin now covers only the removal sheet, whose site and content still equal `fe05fb61`. |
| `self-update-recovery` | The check now requires every `throw` after `gate4Completion` is stored to clear it (the guards before it throw nothing stored). The Rust check accepts the 30-minute `timeout` wrapper. |
| `import-integrity` | Adds a stand-in for the Minizip-based `ZagIPAArchiveSafety`, plus a source check that it runs before extraction. Archive safety itself is tested by `ipa-archive-safety` (below). |
| `on-device-anisette` | Compiles the real `ZagSigningScope` definition. |
| `imported-identity` | Root path no longer depends on zsh. |
| `free-account-signing` | The only accepted handler change is the one added archive-check line (`cc68e598`). |
| `g5-experiment-link` | Since `64ecab90` the product links the bridge library, so the "unlinked" build removes it from the project's own linker flags. It still fails to link on `zag_bridge_*` only. |
| `zsign-branch` (cancel) | Cancelling while a request is out now reports `certificateRequestUnresolved` (`abe851c6`). It is still journalled as unconfirmed. |
| `g5-experiment` (T6) | Check Again leaves a lost request unresolved and sends nothing. A listing without the certificate does not prove nothing was issued (`abe851c6`). |
| `existing-account`, `g5-experiment` | The host build downgrades only `DeprecatedDeclaration`. The app keeps the iOS 16 `onChange` API. `-warnings-as-errors` stays on for everything else. |

**Lost certificate response:** confirmed with exactly one submission.

- Unit suite: `apple-accounts`, 96/96, passes.
- In-app simulator self-check: `apple-accounts-ui` on an iPhone 17
  simulator passes. Both attempts stop as `certificateRequestUnresolved`,
  with one certificate submission in total.

The five suites that still needed inputs are resolved below.

## Blocked suites resolved (2026-12-01)

All five now run on legitimate inputs; none was skipped or weakened.

| Suite | Input used | Result |
|---|---|---|
| `v2-vector-conformance` | Isolated venv with `scripts/requirements-release-signing.txt` (`cryptography` 46.0.7, `jcs` 0.3.0) | 31 mandatory checks, 0 failures (11 known gaps, as the suite lists them) |
| `package-guard` | Release `Feather.app` and a test-only first-launch build (`build-zag-first-launch-test.sh`, never packaged) | 16 checks; keychain search list restored |
| `native-signing-readiness` | None: the root path depended on zsh (it was misclassified as needing inputs) | Passes |
| `g5-experiment-binary` | Run by `g5-experiment-link` on its own placeholder experiment build (G5-C0), empty-account and existing-account | Both pass |
| `zsign-real-certificate` | Release `Feather.app`, the AppTesters profile and p12 (password read from file, never printed) | Signing and verification pass; the import check crashed intermittently (below) |

## Zsign certificate status fix (`f34e51a` → `3872344`)

`zsign-real-certificate` exposed an intermittent crash (SIGSEGV in
`ossl_c2i_ASN1_INTEGER` on the NSURLSession delegate queue) in Zsign's
`checkCert`, inherited from upstream Feather (`976eebf feat: add revoke
check`). The app runs it when a certificate is imported
(`Storage+Certificate.swift:33`) and from the Certificates list
(`CertificatesView.swift:665`). Live, 5 of 40 checks crashed, pinned and
branch alike.

**Root cause.**

```objc
OCSP_RESPONSE *resp;                                                   // uninitialised
d2i_OCSP_RESPONSE(&resp, (const unsigned char**)&respBytes, data.length);
OCSP_BASICRESP *basic = OCSP_response_get1_basic(resp);               // unchecked
```

`d2i_X(&p, …)` decodes *into* `*p` when it is not NULL. `resp` held
whatever was on the stack, so OpenSSL wrote through a garbage pointer:
harmless when the stack slot happened to be NULL, a crash otherwise. A
response that failed to decode was also passed on unchecked.

**Fix** (Zsign-Zag `zag-ocsp-status-fix`, one commit on `f34e51a`). The
essential change is the two decode lines; the rest frees the certificate
ID on every path:

```diff
 		if (error) {
+			OCSP_CERTID_free(cert_id);
 			completionHandler(2, nil, error.localizedDescription);
@@
-			const void *respBytes = [data bytes];
-			OCSP_RESPONSE *resp;
-			d2i_OCSP_RESPONSE(&resp, (const unsigned char**)&respBytes, data.length);
-			OCSP_BASICRESP *basic = OCSP_response_get1_basic(resp);
+			// d2i reuses a non-NULL *out, so the response must start as NULL.
+			const unsigned char *respBytes = (const unsigned char *)[data bytes];
+			OCSP_RESPONSE *resp = d2i_OCSP_RESPONSE(NULL, &respBytes, (long)data.length);
+			OCSP_BASICRESP *basic = resp ? OCSP_response_get1_basic(resp) : NULL;
+			if (!basic) {
+				OCSP_RESPONSE_free(resp);
+				OCSP_CERTID_free(cert_id);
+				completionHandler(2, nil, @"Invalid OCSP response");
+				return;
+			}
@@
 		} else {
+			OCSP_CERTID_free(cert_id);
 			completionHandler(2, nil, @"Invalid response or no data");
```

**Ownership and lifetime.** `d2i_OCSP_RESPONSE(NULL, …)` allocates a new
response owned by the block, freed on both exits. `OCSP_response_get1_basic`
returns a new reference (`get1`), freed after use. `cert_id` is created
once per call, captured by the block, which runs exactly once, and is now
freed on every exit (previously leaked on error paths). The certificate
(`zsa.m_x509Cert`) lives in a `__block` asset copied with the block and
never freed by it, so the block never reads freed memory.

**Semantics.** Unchanged: the same OCSP request, the same
`OCSP_resp_find_status` answer (0 good, 1 revoked, 2 unknown), and the app
still marks a certificate revoked only on 1. A response that cannot be
decoded, or has no basic response (OCSP error statuses), now answers 2
(unknown) instead of crashing; it is never reported as good. Trust is
unchanged: as before, the responder's signature is not verified (follow-up
below).

**Validation** (commit `3872344`; tests in `test/zag/ocsp-status-tests.sh`,
run on the pin by `scripts/test-zag-zsign-ocsp-status.sh`):

| Check | Result |
|---|---|
| Synthetic, offline: valid, expired (good with past expiry), revoked, unknown certificates | Pass (0 / 0 with past expiry / 1 / 2) |
| Foreign answer, empty, non-DER, random, empty SEQUENCE, OCSP error statuses 1/2/3/5/6, success without bytes, HTTP 500/404 | All status 2, never 0 |
| Unavailable responder (4 error codes), connection lost mid-answer | Status 2 with the error |
| All 1,329 truncations of a good answer | All status 2 |
| 2,000 randomly corrupted answers | All complete with a defined status |
| 500 repeated and 400 concurrent checks (four certificates) | All correct |
| AddressSanitizer + UndefinedBehaviorSanitizer (alignment excluded, see below) | 27/27, no findings |
| Same tests on unpatched `f34e51a` | SIGSEGV; ASan: SEGV at `zsign.mm:875` (the decode) |
| Live, real AppTesters certificate against Apple's responder | 100/100 good (plain), 20/20 under ASan; unpatched crashed 5 of 40 |
| Zsign's signing suite (`test/zag/run-tests.sh`) | 86 strict signing checks and 3 DER comparisons pass |

**Pre-existing findings, not changed here** (both resolved since; see
[Zsign hardening](#zsign-hardening-3872344--2174a55)):

1. `common/base64.cpp` (lines 121 and 125) reads and writes `unsigned long`
   through unaligned pointers, and its last 8-byte read can extend up to three
   bytes past the input (ASan did not flag it: the input buffer has slack). UBSan reports the alignment; it is outside
   `checkCert`, harmless on arm64 in practice, and needs its own reviewed
   change. The sanitizer runs exclude only `alignment` because of it.
2. `checkCert` does not verify the OCSP responder's signature
   (`OCSP_basic_verify`), so the status is only as trustworthy as the HTTP
   connection to `ocsp.apple.com`. Adding verification would change trust
   semantics and is proposed as a separate change.

## IPA archive safety

`ZagIPAArchiveSafety` checks the ZIP directory before extraction. It
rejects:

- traversal, absolute, backslash, drive-letter and NUL paths
- more than 150,000 entries
- single files over 8 GiB, and more than 16 GiB in total
- symbolic links that are absolute, escape the archive, are empty or
  have targets over 1 KiB
- any entry placed inside a link

The extractor writes links as regular files, so no link is ever created on
disk. `scripts/test-zag-ipa-archive-safety.sh` compiles the validator with
the Minizip of the pinned Zip checkout (2.1.2, `67fa5581`). It runs 29
generated fixtures, including ZIP64 declarations of 9 GiB and 3 × 6 GiB,
and boundary checks of every limit: 61 checks. Removing link detection
or the per-entry limit makes it fail.

## Final internal candidate (2026-12-01)

| | |
|---|---|
| Commit | `84b452ace2a70fecae0c52ee21c78d83041f60fb` |
| Zsign | `3872344d872e81c43c7389e71356bccc9a8b422a` (previously `f34e51a06e803b4aeb2df2c5763c5f1ddfe46cb1`) |
| IDeviceKitten | `5c763b963b04dc8979c904fba4e3899617222e25` |
| Artifact | `~/Documents/ZagStore-Experimental-Builds/Beta6-1.0.0-build6-84b452ac/ZagStore-1.0.0-build6-unsigned-84b452ac.ipa` |
| SHA-256 | `49f1db3a85dbda7c1591dc48c54c9691500dded1dd3db64c621a989ec7fe5550` |
| Metadata | `app.zagstore.ios`, 1.0.0, build 6, MinimumOSVersion 16.4, arm64, iPhone and iPad |
| Build | `make clean && make iphoneos ZAG_BUILD_NUMBER=6`: Release, unsigned (ad hoc); Debug device build also passes |

Checks on the IPA:

- The ZIP is intact and passes `ZagIPAArchiveSafety`.
- Every Mach-O has minos 16.4 or lower.
- No entitlements are embedded; the project's only entitlement,
  `get-task-allow`, is applied at signing.
- `free-account-release-binary` passes.
- The cleanup condition is absent.
- The binary contains the fixed `checkCert`.

**Regression:** all 65 suites pass (64 run directly). The run also covers
the existing-account G5 link and Zag Loader interop at `d9b0fe8b`,
`fffdd811` and `a5566639`. `g5-experiment-binary` runs inside both
`g5-experiment-link` modes. Logs are kept with the IPA.

The pre-fix baseline (`4326bc4c`, Zsign `f34e51a`) is kept in
`Beta6-1.0.0-build6-4326bc4c/`. It has the same results, except that
`zsign-real-certificate` crashed (exit 139).

## Zsign hardening (`3872344` → `2174a55`)

Branch `zag-ocsp-verification` of Zsign-Zag holds three commits on the
certificate status fix. Each one can be reviewed and reverted on its own.

| Commit | Change | Files |
|---|---|---|
| `a614796` | Base64 without undefined behaviour | `src/common/base64.cpp`, `test/zag/base64-check.cpp`, `test/zag/base64-tests.sh` |
| `2169482` | `checkCert` believes only verified, current OCSP answers | `Package.swift`, `src/zag_ocsp.{h,cpp}`, `src/zsign.mm`, tests in `test/zag/` |
| `2174a55` | Opt-in test against Apple's real responder | `test/zag/ocsp-real-apple.sh` |

**Base64 (`a614796`).** `jbase64` loaded and stored `unsigned long` words
through byte pointers. That caused three problems:

- The accesses were unaligned. UBSan reported this as `alignment`, the
  check that was excluded until now.
- The reads ran up to seven bytes past the input.
- Stores ran past the decode buffer. That buffer was also too small for
  lengths that are not a multiple of four.

Invalid characters (index −1) were also shifted left. The loops now read
and write single bytes with the same arithmetic. The left shifts go through
a defined helper, and the decode buffer is `src_len + 4`.

The new tests take the original implementation from git and require
byte-identical output and lengths on 60,000 random, edge-length and
malformed cases. They also run clean under ASan and UBSan with nothing
excluded. The original fails that sanitizer run.

**OCSP verification (`2169482`).** `src/zag_ocsp.cpp`
(`ZagOCSPIssuerTrusted`, `ZagOCSPEvaluate`) applies these checks:

1. Before any request: the certificate is signed by the Apple
   intermediate its issuer name selects, and that intermediate chains to
   the embedded Apple Root CA.
2. The response is signed by that intermediate, or by a responder it
   issued with OCSP Signing, and chains to Apple Root CA
   (`OCSP_basic_verify` with the intermediate as the only extra
   certificate).
3. It answers exactly once, about exactly this certificate (the CertID of
   the trusted intermediate).
4. It is current:
   - `thisUpdate` is at most 5 minutes in the future and at most 7 days
     old
   - `nextUpdate` is present and has not passed by more than 5 minutes
5. Trailing bytes, OCSP error statuses and decoding failures are rejected.

Good (0) and revoked (1) come only from such an answer. Everything else is
2 (unknown), which the app already treats as not revoked: it marks a
certificate revoked only on 1 (`Storage+Certificate.swift`, the only
caller). Unknown results now carry a fixed reason, which the app ignores.

The anchors are copied per evaluation, so concurrent checks share nothing
mutable. The `3872344` memory fix is kept: one CertID owned by the
request, and `d2i_OCSP_RESPONSE` into NULL. The issuer, anchors and AIA
are now freed on every early return.

Apple's live responder is a delegated "WWDR G3 OCSP Responder" with OCSP
Signing, issued by G3. It verifies unchanged under Apple Root CA alone.
Certificates under the retired WWDR G1 intermediate (expired February 2023)
are now unknown, because their intermediate no longer verifies.

**Test identities.** The synthetic tests use a test anchor and an
intermediate with G3's name, trusted only when compiled with
`ZAG_OCSP_TESTING`. The package and the app never define that flag. The
tests also use an impostor intermediate with the same name.

**Validation** (on `2174a55`; wrapper `scripts/test-zag-zsign-ocsp-status.sh`
runs Base64, then OCSP plain and under ASan+UBSan with **no check
excluded**):

| Check | Result |
|---|---|
| Base64: byte-identical to the original on 60,000 cases; ASan+UBSan clean | Pass |
| Issuer trust: signed by intermediate; name-only forgery; impostor intermediate; wrong anchor; expired intermediate | 5/5 |
| Responders: delegated and direct good; revoked; unknown; no OCSP Signing; another intermediate's responder; self-signed; expired; certificate missing; impostor signature | All as expected; every untrusted case unknown |
| Binding: answers about another certificate; two answers for one certificate; wrong anchor | Unknown |
| Freshness at chosen times: ±4 min accepted; 10 min past `nextUpdate`, 10 min before `thisUpdate`, older than 7 days, stale revoked, no `nextUpdate` | All as designed |
| Malformed input, trailing bytes, every truncation (1,422) | All unknown |
| Every single-byte corruption plus 3,000 random ones, for a good and a revoked answer | 0 changed the answer. All but one each were unknown. That one altered only unsigned bytes (the outer signature algorithm's parameters) and kept the signed status. |
| 2,400 concurrent evaluations on one anchor store | All correct |
| `checkCert` end to end: certificate cases; impostor certificate (no request sent); forged good answers for a revoked certificate; responder variants; 1,000 corrupted answers each for valid and revoked (none changed); repetition and concurrency | Pass |
| Mutations: signature, issuer, freshness or binding check removed | Each fails the tests |
| Apple's live responder, real AppTesters certificate (public part only): verifies and good; stale two days later; good answer from a non-Apple responder unknown; 5,631 corruptions changed nothing | Pass. The 199 that kept the status altered only Apple's embedded copy of G3, which verification replaces with its own. |
| `checkCert` live, real certificate | 100/100 sequential and 40/40 concurrent good, no error; real-certificate suite import check identical |
| Zsign signing suite (`test/zag/run-tests.sh`) | 86 + 3 pass |

**Pin and audit.** iOS `690565c1` moves the pin to `2174a55`. The
provenance guard in `test-zag-free-account-signing.sh` accepts only this
chain from the reviewed `f34e51a`, with each link's parent and exact file
list. A forged link with one extra file, and an unrelated object, are
refused. `zag-build-zsign-macos.sh` compiles `zag_ocsp.cpp` when present
(`01de01de`).

## Apple ID transfer: AT04 diagnostics (`87d03c14`)

On the iPhone 8 (iOS 16.7.6), Zag Loader `bfa7aa6f` installed `84b452ac`.
The automatic Apple ID transfer then failed with "AT04: Apple Personal Team
validation failed." That one line covered several separate causes: header
generation, Apple's answer, transport, parsing, and the exact Personal Team
guard in `receiveDesktopAccount()`. A missing header was even reported as a
network error.

The Apple validation stages now append one sanitised cause:

| Code | Meaning |
|---|---|
| `AT04-H` | Authentication headers could not be generated: session expired or incomplete, no on-device profile, library failure, or no session token |
| `AT04-S` | Apple rejected the session (HTTP status and Apple's numeric code) |
| `AT04-T` | Transport: offline, timed out, cancelled, too large, or refused before sending |
| `AT04-M` | Apple's response could not be read |
| `AT04-R` | Rate limited |
| `AT04-A` | Another Apple refusal (HTTP status and numeric code) |
| `AT04-C` | Team classification: no teams; installed team absent, invalid, inactive, not Personal, or not recognised. Membership and status are reduced to known words. |
| `AT04-U` | Unexpected |

Only categories, HTTP statuses and Apple's numeric codes are kept. Tokens,
headers, identifiers, team names and Apple's message text never are. The
log also records whether the on-device authentication profile was
provisioned for this transfer.

The exact Personal Team guard, the certificate inventory check, read-only
consent and the 16-request bound are unchanged.
`test-zag-account-transfer-diagnosis.sh` runs 33 checks, including agreement
with the real guard on every team case.

**Leading hypothesis (unconfirmed).** The desktop obtains the session token
under the Mac's anisette identity (`macLegacy`). The iPhone then presents
it with its own on-device identity. If Apple rejects that pairing, the
device will report `AT04-S`, possibly with Apple's code. If it reports
`AT04-C`, the team list itself differs from what the guard expects. Any fix
needs the Zag Loader side as well and is not made here. The device step is
in acceptance §I.

## Desktop interop (Zag Loader)

Zag Loader moved its sources to `tools/zag-loader` in `be9b84aa`. The
interop test now takes either directory (`08c3b456`). Senders that
implement `pairing-retained-v1` (from `f2e807e6`) report a request-less
retained or failed outcome as authenticated, rather than as declined, and
the test now expects exactly that from them.

| Revision | Checks |
|---|---|
| `d9b0fe8b` | 40 |
| `fffdd811` | 23 |
| `a5566639` | 23 |
| `f2e807e6` | 40 |
| `be9b84aa` (rename) | 40 |
| `bfa7aa6f` (device candidate) | 40 |

All pass. Nothing in the desktop branch was changed.

## BYOC automatic signing configuration

Specification for review only: `docs/BYOC-CERTIFICATE-HANDOFF-SPEC.md`
(`ccef6151`). It covers the protocol, sequence diagram, state machine,
threat model and proposed implementation. No BYOC workflow, website,
gateway or app code has changed.

## Hardened candidate (2026-12-01)

| | |
|---|---|
| Commit | `ccef6151d972ea5ab3b1bca24b106284a7570e84` |
| Zsign | `2174a554ea8f16f8d1cf1133887bd13d8558ca93` |
| Artifact | `~/Documents/ZagStore-Experimental-Builds/Beta6-1.0.0-build6-ccef6151/ZagStore-1.0.0-build6-unsigned-ccef6151.ipa` |
| SHA-256 | `f5dd2412297cff3183d1d0601f7e4bd883af2a932f4bb4092d8242f860b7496a` |
| Metadata | `app.zagstore.ios`, 1.0.0, build 6, MinimumOSVersion 16.4 |

The IPA passes `ZagIPAArchiveSafety`, and the cleanup condition is absent.
The Debug and Release builds have no errors. The `84b452ac` folder is
untouched.

**Validation was targeted**, because `84b452ac` had already passed all 65
suites. These passed:

- the 19 suites the stopped full run completed
- the AT04 suites (8)
- `free-account-signing`
- `free-account-release-binary` (on this IPA)
- `package-guard`
- `zsign-branch`
- `zsign-real-certificate`
- the Zsign tests listed above
- the interop runs at all six Zag Loader revisions

**Deferred:** the remaining unchanged suites of the full regression, which
run at the release gate. Logs are kept with the IPA.

## Physical acceptance checklist

Record the device, OS build, Zag Store build and result for every line.
Nothing in this list has been run yet.

Devices:

| Device | OS | Role |
| --- | --- | --- |
| iPad6,4 | iPadOS 16.7.x | Legacy transport |
| iPhone | iOS 16.4–16.7 | Legacy transport; any model that runs it |
| iPhone 15 Pro Max or iPhone 12 Pro Max | Current iOS | RPPairing, regression |

### A. Fresh free Apple ID installation via Zag Loader (iOS 16 iPhone, iPad)

1. Trust the Mac, sign in to Zag Loader, install Zag Store, and open it.
   - Signing Setup appears.
   - The Apple ID transfers.
   - The identity is imported.
2. With Zag Loader started with `ZAG_PAIRING_HANDOFF_DEV=1`: "Use Pairing from
   This Mac". The device asks to trust the computer; tap Trust and enter the
   passcode. With LocalDevVPN off: `staged`, and Zag Loader says to turn on
   LocalDevVPN. Turn it on, tap Check Again: `activated`. The Mac still sees
   the device as trusted (Finder, Zag Loader device list).
3. Settings › Installation:
   - Pairing is Verified, with the device name and model.
   - Self-Renewal is Ready, or Not Verified until verification completes.
4. Quit Zag Loader and disconnect the cable. Install an app from a source, then
   refresh it.
5. Refresh All with two or more apps. Then renew Zag Store itself (profile
   only).

### B. Existing configurations

1. A device with an AppTesters or manually imported pairing, then Zag Loader
   setup:
   - Replace is offered, with a second confirmation.
   - Keep Current Pairing leaves everything unchanged (`kept`).
2. Run Zag Loader setup again on a device that already has a Zag Loader pairing:
   a new host is paired (Trust prompt) and Replace is asked; Keep leaves the
   working pairing in place. "Not Now" creates no host and no prompt.
3. Replace with LocalDevVPN off: the old pairing is kept (`rejected`,
   reason `busy`).
4. Force-quit during "Confirming pairing…" while replacing, then relaunch:
   the previous pairing is restored.
5. Certificate-signed Zag Store copy: no Signing Setup, and installation
   works as before.

### C. Apple IDs

1. Two Apple IDs signed in, then Zag Loader setup with a third. It is added,
   and the other two and their apps keep their owners.
2. Let the original Apple ID's session expire, then run Zag Loader setup again:
   the session is renewed in place, and its apps renew.
3. Sign out of an Apple ID, then run Zag Loader setup with it: it is not
   restored silently. Sign in manually instead.

### D. Interruptions

Unplug USB:

- during the Apple ID transfer
- while waiting for the pairing
- during the response

Each time, setup ends cleanly, the app stays usable, and setup can be
repeated from the Mac.

### E. Modern iOS

- Signing Setup shows no pairing step (Zag Loader does not offer it on
  iOS 17 and later).
- RPPairing pairing, install, Refresh All and self-update are unchanged.

### F. Setup outcomes (pairing-retained-v1)

Run these with a Zag Loader build that offers `pairing-retained-v1`, and
repeat B1 and B2 with an older Zag Loader (`d9b0fe8b`).

1. On a device whose existing pairing works, tap Keep Current Pairing:
   - A compatible Zag Loader reports "Existing pairing retained".
   - No Trust prompt appears, and no new host appears in the device's
     trusted computers.
   - Settings › Installation still shows Pairing Verified.
2. Tap Not Now: Zag Loader reports "Pairing setup declined".
3. Make setup fail (for example, deny Trust), then close setup on the
   device: Zag Loader reports "Pairing setup failed".
4. With an older Zag Loader, steps 1–3 all read as declined. Nothing
   breaks, and no host is created.
5. Turn LocalDevVPN off and tap Keep Current Pairing. Confirming the
   pairing fails, the offer is shown again, and nothing is sent.

Cleanup evidence (`pairing-disposition-v1`) is **not** in this build. It
needs a separate build with `ZAG_PAIRING_CLEANUP_DEV` and the matching
Zag Loader (docs/PAIRING-CLEANUP-EVIDENCE.md §7).

### G. Certificate status (Zsign `2174a55`)

1. Import the AppTesters certificate.
   - Then open and close Settings › Certificates 20 times.
   - No crash.
   - The certificate is not marked revoked.
2. With Wi-Fi and mobile data off, open Certificates. No crash, and the
   certificate's state is unchanged.
3. Sign and install an app with the imported certificate. Then run
   Refresh All. Both complete as before.
4. On a network that blocks or intercepts `ocsp.apple.com` (for example a
   captive portal), open Certificates. The certificate is not marked
   revoked, and nothing else changes.

### I. Apple ID transfer diagnostics (AT04)

Repeat the Zag Loader `bfa7aa6f` setup that failed with
"AT04: Apple Personal Team validation failed." on the iPhone 8 (iOS 16.7.6).
Open Settings › View Logs, and record:

- the AT04 line, which now ends with a code (`AT04-H`, `-S`, `-T`, `-M`,
  `-R`, `-A`, `-C` or `-U`) and its sanitised reason
- whether the line before it reads "On-device authentication profile
  provisioned for this transfer" or "already provisioned"

No other step changes. The identity and certificate checks are unchanged,
so the failure is expected to repeat with its cause now named.

### H. Certificate recovery and renewal

1. Free Apple ID: sign in, install an app, then quit Zag Store during
   certificate creation and relaunch.
   - The account shows "certificate request unresolved".
   - Check Again submits nothing new.
   - The account recovers with at most one certificate on the Apple
     account.
2. Let a profile approach expiry, or use Refresh All. Renewal keeps the
   same Apple ID and certificate and extends the profile. It also works
   with Zag Loader disconnected.

## Physical test plan

Use a fresh Beta 6 build. Do not revoke certificates, delete device pairing
records or remove apps beyond what each step states.

### iPad6,4, iPadOS 16.7.x

1. Install Beta 6 with Zag Loader. Launch. Expect no freeze at splash or
   welcome. Settings → View Logs: note any `Main thread stalled` lines.
2. Settings → Installation. Tap every row in turn with no pairing file and
   LocalDevVPN off. Each must respond within one second.
3. Import Pairing File → cancel. Then import an RPPairing `.plist` or any
   other plist: expect a clear rejection and no change.
4. Import a valid lockdown pairing file. Expect Pairing: Saved → Verified,
   Device row (name, iPad6,4) once LocalDevVPN is connected.
5. LocalDevVPN off: Device Services → Unreachable, Heartbeat → Waiting for
   VPN, Reconnect stays responsive. Turn it on, tap Reconnect: Connected,
   Heartbeat Active, Developer Mode On/Off as set on the device.
6. Lockdown Diagnostics: run the health check, copy the report.
7. Install a repository app (Update All with one update if available).
   Expect upload and install progress, completion, app launches.
8. Sign and install with a free Apple ID. Then Refresh All / profile-only
   renewal: expect the same Apple ID and certificate, new profile expiry.
9. Signing Setup from Zag Loader on first launch (no pairing): completes key
   import; then with pairing: verifies the existing identity.
10. Self-update path (if a newer signed build exists): expect upgrade in
    place; a missing installed copy must be refused.
11. Replace Pairing File with the same file: identity kept. Remove Pairing
    File: status returns to Import Required; installed apps and Apple IDs
    unaffected.
12. Rotate portrait/landscape on every Installation screen.

### iPhone 15 Pro Max and iPhone 12 Pro Max (modern iOS)

1. Settings → Installation shows the unchanged RPPairing screen.
2. RPPairing health check, repository install, free-account install,
   Refresh All, self-update check: unchanged behaviour.
3. VPN indicator and Mobile Data Fix behave as in Beta 5.
