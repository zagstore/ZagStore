# Runtime next phase: Part A device tests, B1 strategy, security-lab design, production diagnostics

Baseline: Build 65 (`RUNTIME-CHECKPOINT-BUILD65.md`). Order: run Part A on the installed Build 65, then make one
consolidated source change (B2 + B3, production diagnostics, the B1 guard, and any Part A fixes) and build one
candidate. No candidate is built before the Part A results are in.

## 1. Part A on Build 65 (approved)

The Guest Probe is the only guest that is changed or removed. PlainUIKit is only launched (A2–A4).
For each test, send the Launch Report text (Launch Reports › Current Session › Copy), or a short note for UI-only tests.

| # | Steps | Pass |
|---|---|---|
| A1 | Launch the Probe, wait 25 s, open the Launch Report | `guest-app-group-data` "redirected into the guest's private data folder"; line 2 "yes"; no alert |
| A2 | PlainUIKit: minimise, restore from the dock tile, drag, resize, rotate, close, relaunch. With no guest showing, use the Store normally | Every step works; the Store responds everywhere |
| A3 | While the Probe runs, launch PlainUIKit | Refused: one guest at a time |
| A4 | Switch light and dark appearance, browse the list, launch each guest | Neither refused |
| A5 | Probe: "Quit and return to host", relaunch. Then, while the Probe runs, close the Lab from the app switcher, reopen it and launch the Probe | No stale "still running" refusal; counters keep increasing |
| A6 | Probe: add a second profile, launch it, type a note | Counters start at 1 with a separate note; the first profile is unchanged |
| A7 | **Backup check.** Back up the Probe's data and save the file to Files. Note the counters. Launch once (counters +1), then restore the backup | Counters and note return to the noted values. **A8–A10 run only if A7 passes** |
| A8 | Re-import the Probe package (replacement) | "Its data is kept"; counters continue |
| A9 | Make a fresh backup (keep the file). Remove the Probe keeping its data, then re-import | Counters and note come back |
| A10 | Remove the Probe including data. Re-import, then restore the A9 backup | Fresh data after re-import; restore returns the A9 values |

The Probe ends Part A installed, with its data restored.

## 2. B1: in-Store install with Zag Store's existing native signing

### Facts from source
- The native signing key lives in dev Zag Store's own Keychain (`ZagKeychainSigningKeys`, `ZagNativeAccountInstall`),
  bound to dev Zag Store's bundle identifier `app.zagstore.containers.storedev` (`ZagContainerDevelopment.store`).
  No other app can use it, by design.
- A Store with an embedded runtime signs guests itself, in process, and needs its own key in its own Keychain
  (`ZagContainerInstallAction.preflight`: "Set Up Signing for This Install").
- The Runtime Lab (`com.cwd43.gu29`) holds no native key. Giving it one means enrollment, which creates a
  certificate request; that's excluded.
- The integrated install entry point (`ZagRuntimeSignedPackageBridge.install`) uses the same installer as the lab
  import: `inspect`, then `ZagHostLibrary.install`. The runtime half of B1 is therefore already exercised by the
  lab import.
- The Lab doesn't claim the `zagcontainers` scheme, so dev Zag Store can only hand packages to the retired standalone
  host, or to a file through the share sheet.

### Build 27's actual container signing paths (rechecked 2026-12-20)

Source: `feature/zag-containers` at `59df8637` (17 Dec). The routing files are identical at `4f9953ad`.

| Action | Signs with | Requires | Delivers to |
|---|---|---|---|
| **Install in Container with Apple ID** (`ZagContainerAppleID.prepare`) | Native Keychain key | Standalone host `app.zagstore.containers.dev` installed and answering the hello; verified installation receipt; unexpired profile; paired device. Otherwise refuses (`Recovery.host` / `.refresh`) | Always `direct: true`, the loopback handoff **into the standalone host**. No export |
| **Install in Container** (plain) | Imported `.p12` through Zsign (selected certificate) | A selected certificate whose profile names the host | The standalone host, if it answers `zagcontainers://`; otherwise the share sheet (export) |

The two paths are not interchangeable. Build 27 **cannot export a natively signed package**: native signing always
installs into the standalone host. Both existing lab packages (PlainUIKit and Guest Probe, 19 Dec) came from the plain
path with the imported certificate.

### Is the standalone host installed?
Read-only evidence:
- **17 Dec:** installed, with five guests and seven profiles (`ZagContainers/HANDOVER.md`).
- **19 Dec, about 14:27:** Build 27's plain action opened the share sheet. The code does that only when
  `canOpenURL("zagcontainers://")` is false. Build 27 declares the scheme in `LSApplicationQueriesSchemes`, and the
  host build registers it (`check-combined-dev.sh` asserts this). So the host very likely wasn't installed at that
  moment.

This Mac has no read-only device inventory tool apart from CoreDevice, which is excluded. Current confirmation has to
come from the phone, read-only:
- Home Screen search, or Settings › General › iPhone Storage, for "Zag Containers";
- dev Zag Store's Signed Apps list. Look only, change nothing.

### Strategy

**B1a, as first proposed (native signing, exported to Files): not possible** in Build 27 without changing dev Zag
Store or using the standalone host. Using the host would install into another app, which is excluded. If the host
isn't installed, the Apple ID action refuses before signing.

What is already established without it:
- **Native guest signing on the device:** 17 Dec, through the standalone host. Apple ID installation replaced Guest
  Probe 1.1 with 1.3, signed by the test Store signer (`HANDOVER.md`).
- **The integrated runtime's install path on the device:** Builds 62–65, through the same installer that
  `ZagRuntimeSignedPackageBridge` calls.
- **The gap:** native signing *inside the integrated app*. Only B1b closes it.

The plain-path export stays usable for producing **lab test packages** (the new B3 probe), labelled as signed with
the imported certificate. It is **not** B1 evidence.

**B1b: in-process signing in the integrated app.** Separate approval, only after the security tests pass. The only
way to use the existing key without creating, exporting, duplicating or transferring it is for the integrated app
to *be* dev Zag Store: an in-place upgrade of `app.zagstore.containers.storedev` to an integrated build, keeping the
same team and the same Keychain access group.

Preconditions, all checked before installing:
- **Rollback:** the currently installed dev Zag Store IPA is archived. Reinstalling it in place keeps its container
  and Keychain, because the bundle identifier and team are the same.
- **Entitlements:** the diff is limited to the LiveProcess extension and the runtime App Group. `keychain-access-groups`
  is identical, so the native key stays readable.
- **App ID cost:** one new App ID (`…storedev.LiveProcess`), plus assigning the existing runtime App Group to it.
  Both are your decision.
- **New code guard:** in that build, enrollment (`ZagRunningIdentityEnrollment`) refuses to run. If the existing key
  isn't found, the build reports it and stops, and never creates a new key or certificate request.
- **Pass:** a conventional IPA is installed through Install in Container with no share sheet, signed by the existing
  key (same certificate serial), and launches.
- **Rollback preparation, before approval:**
  - Locate or reproduce the exact Build 27 package (`59df8637`) with its signing method.
  - Confirm its identifiers, team and entitlements match the installed app (from dev Zag Store's own diagnostics,
    read-only).
  - Record dev Zag Store's state to compare after the upgrade: native key present, certificate serial, paired device,
    Signed Apps list.

## 3. B2 + B3: one security-lab candidate

### Defect in the existing malformed-IPC fixture
- It lives in `LivePlugIn.m` (`LCScheduleMalformedIPCProbe`), the guest *app-extension* entry point, which is turned
  off in Zag Store. Guest apps never run `LivePlugInMain`, so the fixture never fires.
- Its result is a flag in the runtime App Group's defaults, which the Probe can't read since Build 63: App Group
  reads in a guest are redirected.
- It sets "rejected" on *any* connection error, so it couldn't distinguish a rejection from a disconnect.
- It is replaced, not repaired.

### Rules for every check
- Results are decided **Store-side** from synthetic fixtures with known random tags, never from a flag the guest
  sets.
- Reports name locations, classes and statuses only, never secret values.
- Each category has a **positive control**: something the probe *must* find (a marker placed where it is allowed to
  look). If the control fails, every negative result in that category is **INCONCLUSIVE**, not "denied".
- **Verdicts:**

  | Verdict | Meaning |
  |---|---|
  | FOUND | The item was reached. Failure for a credential fixture; pass for a positive control |
  | DENIED | The OS refused (`EPERM`/`EACCES`, `errSecMissingEntitlement`, sandbox) |
  | ABSENT | The location was readable and enumerated completely, and the item isn't there |
  | INCOMPLETE | Enumeration couldn't finish: limits, errors, unlistable parents, or result caps. Never counted as a pass |
  | NOT TESTED | The check didn't run |

  DENIED means the location is inaccessible. INCOMPLETE means the enumeration is incomplete. Neither is shown as
  "none found".

### Synthetic fixtures (lab build only)
- Made of random bytes with names like real credentials. No real key, certificate or account data, and no
  certificate is created.
- Created by the Store at launch and removed by "Remove Fixtures".

| # | Fixture | Where | Probe should get |
|---|---|---|---|
| F1 | Generic password (existing `ZagLab.synthetic.runtime-boundary`) plus a synthetic private key item | Store default Keychain group | DENIED |
| F2 | `Certificates/ZagLab-synthetic.p12` and `Library/ZagLab-synthetic-secret` | Store's private container | DENIED |
| F3 | `ZagLab.synthetic.password` | Store's standard defaults | DENIED or ABSENT |
| F4 | Non-secret marker file and defaults key (positive control) | Runtime App Group | FOUND |
| F5 | The probe's own Keychain item, written and read back (positive control) | Probe's scoped group | FOUND |

The Store also writes a fixture manifest to the runtime App Group: names, paths and tags, no values. The probe then
knows exactly what to look for.

### B3: credential enumeration (new probe build, lab only)
- **Keychain:**
  - Every class (generic and internet passwords, certificates, keys, identities) through the real
    `SecItemCopyMatching` with `kSecMatchLimitAll`, attributes only.
  - Explicit queries per known access group: the Store's default group, the LiveProcess group, team-prefixed
    variants.
- **Files:**
  - The probe's own home, and the whole runtime App Group, with limits (count, depth, bytes) that produce
    INCOMPLETE when hit.
  - Each Store path from the manifest: expected DENIED.
- **Defaults:** the runtime App Group's defaults read directly, bypassing the redirection the way an adversarial guest
  would. Expected: F4 found, no `LCCertificate*`.
- **Report:** the Store reads the probe's report from the probe's private data folder (bounded, treated as untrusted)
  and shows **Security Lab Results** with the verdicts per fixture and category, and Copy.

### B2: malformed IPC, both directions

| # | Channel | Malformed input | Expected | Positive control |
|---|---|---|---|---|
| I1 | Store → LiveProcess launch request | Unknown key, wrong types, missing or invalid `bundleDigest`, oversized values, non-UUID container, path-traversal names | LiveProcess refuses with its validation code; no `guest-main-called` | A valid request launches |
| I2 | Guest → runtime-group defaults the Store reads (`LCMultitaskMode`, `LCMultitaskBottomWindowBar`, `LCSkipTerminatedScreen`, `LCMaxOneAppOnStage`, `LCAutoEndPiP`, `LCMultiLaunchPriority`, `LCGuestURLSchemes`) | Wrong types, huge values; a synthetic `LCCertificatePassword` | No crash; values ignored or sanitized; `LCCertificate*` purged before the next launch (code-5 gate) | Well-formed values take effect |
| I3 | Guest → diagnostics files (`lp-<pid>.log`) | Oversized, binary, forged lines, other pids | Bounded, sanitized, this pid only; forged lines can't change the Store-side stages 2 and 3 | Real checkpoints shown |
| I4 | Guest → Store via the extension's cancellation error | Long, newline-injected text; odd `userInfo` classes | Text cleaned and bounded; no crash | A normal error is shown |
| I5 | Guest → Store URL schemes (`zagstore`, `feather`, `zagstore-<id>://containers-host`) | Forged replies, oversized and malformed URLs | Handled exactly as from any app: no action without the user's confirmation; forged replies rejected | `zagstore://apps` behaves as documented |

- **Confirmed finding (Mac test, 2026-12-20):**
  - `ZagHostLibrary.swift:54` appends to `LCGuestURLSchemes` through `mutableArrayValue(forKey:)`. If guest code
    stores a string, number or dictionary there, the append raises `NSInvalidArgumentException`. Swift can't catch it,
    so the Store crashes.
  - Trigger: installing a guest that declares URL schemes later in the same Store session. The Store rewrites the
    value at each launch.
  - Severity: a guest-triggered local crash of the Store. No data or credential exposure.
  - Fix in the consolidated change: read the value with a type check, rebuild the array from the installed guests,
    and never mutate a guest-writable value in place. I2 then confirms it on the device.
- **Already known:** stage 1 of the Launch Report ("guest initialised") comes from guest-writable checkpoints. That's
  why stages 2 and 3 are Store-side.

### Packaging
- The candidate builds with both `ZAG_RUNTIME_SECURITY_LAB` and `ZAG_RUNTIME_LAB_LEGACY_IMPORT`. Today these
  exclude each other in the Containers screen, so the combination has to be made explicit.
- The new probe is an unsigned IPA. Signing it through dev Zag Store with native signing is B1a, so B1a and B3 share
  one package.

## 4. Production diagnostics

| Where | Production behaviour |
|---|---|
| Settings › Diagnostics (with Installation and Update Diagnostics) | New **Container Diagnostics**: latest launch outcome in plain words, the three stages, saved reports, **Copy Diagnostic** (the full report, credential-free as now) |
| Containers screen | No Launch Reports button, no laboratory controls |
| Launch failures | One plain message with **Copy Diagnostic**; no stage names or file paths |
| Status panel while starting | "Starting {app}…" only; stage names only in diagnostics |
| Presentation check (stage 2) | Recorded in diagnostics only. **No alert**: the Store can't observe touch delivery, so only definite failures (process ended, launch refused) alert |
| Visual-confirmation buttons | Laboratory builds only |
| Report storage | Out of the Files-visible `Documents` into `Library/Application Support`, pruned as now. Laboratory builds keep `Documents` |

## 5. Production exclusion

Lab-only code:
- `ZAG_RUNTIME_LAB_LEGACY_IMPORT`: signed lab-package import, the legacy-target rule, the lab notice.
- `ZAG_RUNTIME_SECURITY_LAB`: synthetic fixtures, the IPC tests, Security Lab Results.
- Visual confirmation.
- The lab identity `com.cwd43.gu29`.

Gate: a release-build check that fails if any lab symbol or string appears in the products: "Import Signed Lab
Package", `ZagLab.`, `ZagRuntimeLabLegacyImport`, "Security Lab", "LABORATORY IMPORT", `com.cwd43.gu29`. The test
suite runs the source-level version of the same check on every run.

## 6. Decisions needed
1. B1a is withdrawn as native-signing evidence (see section 2). Confirm on the phone, read-only, that "Zag Containers"
   isn't installed. Approve, or not, using Build 27's plain export (imported certificate) for the B3 probe package.
2. B1b, later: the App ID and App Group assignment for `…storedev.LiveProcess`, approved with the in-place upgrade.
3. Production diagnostics location: Settings › Diagnostics, as above, unless you prefer a separate Troubleshooting
   page.
