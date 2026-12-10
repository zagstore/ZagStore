# Devices and Activity redesign for 1.0.1 (Build 10), 9 December 2026

Local development only. Nothing was published, deployed or pushed. Version 1.0.1 (10) is unchanged.

## 1. What Activity was

`ZagActivityPage` (in `TabEnum.swift`) consisted of the following parts:

| Part | What it actually did |
|---|---|
| Overview tiles | "Repositories x/y" and "Indexed Apps": catalogue counts, not activity. |
| In Progress | Live update stages (`ZagUpdateTransactionManager.stages`), showing raw identifiers. |
| History plus a **five-way scope bar** (All, Installed, Signed, Prepared, Failed), repeated in a toolbar filter menu | One row per legacy record, with 62 pt artwork, a status line, the app name and the raw identifier. |
| Sort menu | Newest, Oldest, App Name. |
| Statistics sheet | Re-counted the same four statuses. |
| Repository Activity (collapsed) | A second "x/y loaded" figure and a Refresh Repositories button (duplicating Sources). |

It had these problems:

- **No Apple Account signings.** Apple Account signings, refreshes and refresh failures were never shown, because only certificate signing (`SigningHandler`) and repository updates recorded history.
- **Unreliable icons.** Icons often failed to load because signing icons were stored as absolute `file://` URLs inside the app container, and iOS moves the container on every app update, so after updating Zag Store every stored path was dead. Update failures recorded after a relaunch also had no icon.

## 2. The new Activity

`Feather/Views/Activity/ZagActivityPage.swift` has one native scope bar (`ZagScopeBar`, the control Games and Settings use) with two scopes:

**App Activity**

- **Summary row.** One compact row of four counts, each counted once:
  - signed apps, one per bundle ID;
  - available updates, from `UpdateManager`;
  - expiring apps;
  - current problems in the last 7 days. A failure that a later success superseded is not counted.

  Tapping "Signed Apps" or "Updates" opens Apps. Tapping "Problems" filters to problems.
- **In Progress.** Live stages, with real app names and icons from the update.
- **Needs Attention.** The newest signed copy per app, when it expires soon, has expired within the last 7 days, or its certificate is revoked. It uses the Apps page's exact policies and colours:
  - Apple Account: urgent within 2 days, soon within 4 (`ZagAppleIDProfileValidity`);
  - certificate: red under 14 days (`Color.expiration`);
  - the same Apple ID and shield marks as Apps.

  A row opens Apps, where Refresh and Re-sign already exist.
- **History.** One consolidated timeline grouped into Today, Yesterday and Earlier:
  - update milestones collapse into one operation, with a timeline in its details;
  - Apple Account signings, refreshes and failures now appear, with the masked account ("Apple Account e•••@icloud.com");
  - the toolbar filter offers All Activity, Installs & Updates, Signing & Refresh, and Problems;
  - search covers app, status, bundle ID, error and account.
- **Row actions** (context menu and detail sheet), offered only when supported:
  - **Retry Update** uses the same prepare-then-install path as Apps and background updates (`prepareAsync`, then `installPreparedUpdate`);
  - **Open App**;
  - **Resolve in Apps**, for Apple Account refresh failures;
  - **Copy Error**.

**Account Activity.** See section 3.

**Removed rather than kept for compatibility:**
- the five tabs;
- the Statistics sheet, now the summary row;
- the sort menu, since grouping is chronological;
- the Overview catalogue tiles and Repository Activity. Repository counts and refresh live on Sources.

The search field, its dictation button and the Account button are unchanged.

## 3. Account Activity architecture

`Feather/Utilities/ZagAccountActivity.swift` is Foundation-only and covered by host tests.

**Event (`schema` 1)**
- a stable `id` (a UUID locally, the server's ID remotely);
- `occurredAt` and `recordedAt`;
- `category`, an enum that decodes unknown values as `.other`;
- `kind`, an open string set. Unknown kinds get a category title;
- `outcome`, which decodes unknown values as `.unknown`;
- `origin`: `.local` or `.remote(serverID:)`;
- a typed `payload`;
- an owner `scope`.

**Privacy**
- Payloads accept at most 12 short scalar values.
- They refuse keys containing token, password, secret, credential, cookie, session, private key, p12, certificate, pairing, UDID, serial, IMEI, ECID, email or Apple ID.
- They refuse values that look like PEM blocks, bearer tokens, JWTs, UDIDs or long opaque strings.
- Stored or remote payloads that fail validation are dropped on read.

**Isolation.** There is one file per scope (`Application Support/ZagAccountActivity/<kind>-<digest>.json`). The digest is a salted SHA-256 of the account identifier, which is never stored. Every read filters by scope, so a file copied under another account's name shows nothing. History is never stored in UserDefaults, because settings backups export UserDefaults.

**Bounding and deduplication.** History holds at most 300 events, newest first, with unique IDs.

**Migration**
- The file has a `format` field. Older formats migrate in `decode`.
- A **newer** format is neither interpreted nor overwritten.
- One malformed record is skipped without hiding the others.

**Server reconciliation.** `ZagAccountActivityStore.reconciled(local:remote:scope:)`:
- a remote record replaces a local record with the same ID;
- remote batches cannot inject local-origin records;
- remote records for another scope are ignored.

`ZagAccountActivitySource` (a paged interface with an opaque cursor) is the hook for future services. Nothing implements it yet.

**Memberships.** There is no Patreon or provider coupling. Membership kinds exist only as names. The file explicitly states that benefits must come from authenticated server entitlements, never from activity records.

**Recorded today.** These are genuine local events in the guest scope:
- profile photo changed or removed (`ZagProfileAvatarStore`);
- settings backup exported, restored, or failed to restore (`ZagSettingsBackup`).

**Honest state.** No Zag Account sign-in exists in this source; the Account popup shows "Guest User". Account Activity therefore:
- says sign-in isn't available in this version;
- offers **Account and Profile**, the existing popup;
- lists the local events, or explains that there are none yet.

It shows no fabricated backups, syncs, memberships, devices or records.

## 4. Icons

**Fixes**
- Stored `file://` icon paths are re-rooted to the current container by file name, so history icons survive app updates.
- Only `https` artwork is loaded.
- Missing or unsafe artwork falls back to the operation's SF Symbol on a neutral tile. Broken images are never shown.

**How icons load**
- Local icons decode once, off the main thread, as a thumbnail, into a 200-item memory cache.
- Repository icons go through Nuke's existing memory and disk caches, so they don't download repeatedly.
- The slot is a fixed 44 pt, so rows never change height or reflow when artwork arrives.

**Deleted apps.** Legacy history keeps the name and icon file recorded at the time. Apple Account history is derived from current signed records, so it disappears with the app; the legacy format already kept the rest.

## 5. Devices: what was repeated, and where it lives now

| Fact | Before | Now |
|---|---|---|
| Storage | Metric tile, plus bar, plus "System Status" row (3×) | One device bar with Zag Store's share, then Zag Store Storage |
| Battery | Metric tile, plus "System Status" row (2×) | One row in About This Device |
| System version | Header, plus "Device Information" row (2×) | Overview only. The build is in About. |
| Model | "This Device", plus `UIDevice.model`, plus "Device Type" | The marketing name in the overview. Identifier and chip are in About. |

**New: Readiness** (titled "Zag Store Readiness" until section 13). It reuses `ZagRPPairingCore`, `ZagRPPairingLaunchService` and `ZagLocalVPNMonitor` and has these rows:

| Row | Shows |
|---|---|
| Pairing | Not paired, Saved, Verified *x min ago*, Needs renewal, or Cleanup required |
| Connection | LocalDevVPN state and when it was last checked |
| Signing | Apple Accounts from the registry, and valid certificates from Core Data |
| Developer Mode | "Check in Settings" and nothing more, because iOS doesn't let apps read it; never shown as an error or as a state |
| TrollStore | Only if enabled in Settings, labelled as not verifiable |

The section has two actions:
- **Manage Pairing**, which opens the existing Installation screen (modern or legacy);
- **Check Now**, which only runs when tapped. The link monitor keeps its own schedule.

A footer names the pairing protocol for this iOS version.

## 6. Device information sources

| Value | Source | Marked |
|---|---|---|
| Model identifier | `sysctl hw.machine` | measured |
| Model name and chip | Zag Store's list, iPhone 8 to iPhone 16e | † model list |
| Software and build | `UIDevice`, `sysctl kern.osversion` | measured |
| Architecture | `sysctl hw.cputype/cpusubtype` | measured |
| Memory | `ProcessInfo.physicalMemory`, rounded up to whole GB | measured |
| Capacity | `volumeTotalCapacity` | measured |
| Display | `UIScreen.nativeBounds` and `nativeScale` | measured |
| Battery | `UIDevice`, monitored only while Devices is visible | measured |

**Limitations**
- iPads, the iPhone 17 family and unknown identifiers (including the Duo environment) show the family or "Unknown Device" with measured facts only. Nothing is guessed.
- No MobileGestalt, UDID, serial number or identifierForVendor is read.
- The device name isn't shown, because iOS 16+ returns a generic name without an entitlement.

## 7. Storage measurement

`Feather/Utilities/ZagStorageUsage.swift`

**Volume**
- Total is `volumeTotalCapacity`.
- Available is `volumeAvailableCapacity`, which excludes purgeable space.
- Used is total minus available.
- Purgeable space (`…ForImportantUsage` minus available) is stated separately ("iOS can free up to X more") and never mixed into the bar.

**Device bar.** It shows Zag Store, Other Usage and Available, with a matching legend. Zag Store's share is capped at used space, so the parts always add up to the capacity. "Other Usage" is not broken into categories Zag Store can't measure.

**Measurement**
- The scanner uses `fts` with `FTS_PHYSICAL | FTS_XDEV`: symlinks are not followed and the scan never crosses volumes.
- Sizes are allocated sizes (`st_blocks × 512`).
- Hard links are counted once, by device and inode.
- Vanished or unreadable entries are skipped and counted.
- The scan checks for cancellation every 256 entries.
- Each file belongs to exactly one category (longest matching root). The bundle is measured separately.
- Installed apps live outside the sandbox and are never counted.
- APFS clones and compression are noted as making figures estimates.

| Category | Root |
|---|---|
| Zag Store App | `Bundle.main` |
| Downloaded Apps | `Documents/Unsigned` |
| Signed Apps | `Documents/Signed` |
| Exported Packages | `Documents/Archives` |
| Temporary Files | `tmp` |
| Artwork & Image Cache | Nuke data cache, `ZagFeaturedArtwork`, `ZagStore/InstalledAppIcons` |
| Repository & News Cache | URLCache folder, `ZagNews` |
| Other Caches | Rest of `Library/Caches` |
| Logs & Diagnostics | `zag-store.log`, `ZagStartup`, `ZagFirstLaunch` |
| Certificates & Pairing | `Documents/Certificates`, `Application Support/ZagStore` |
| Settings & Databases | Everything else in the container |

**Performance**
- Measurement runs on a detached utility task and never on cold start; it runs only when Devices or Storage appears.
- A result is reused for 5 minutes and cached on disk.
- The previous result stays visible while re-measuring.
- Host benchmark: 30,040 files and 2.12 GB in 250–340 ms (the total matches `du`); cancellation within 11 ms. An iPhone 8 will be several times slower, still off the main thread. **Not measured on a device.**

## 8. Manage Storage and its protections

| Action | Confirmation | Notes |
|---|---|---|
| Clear Artwork & Repository Cache | Light | URLCache, Nuke caches and three allow-listed cache folders. Cookies are kept (unlike Reset). |
| Remove Leftover Temporary Files | Light | Only top-level `tmp` entries whose newest content is over 6 hours old. Unavailable while anything runs. |
| Clear Diagnostic Log | Light | `ZagLogger.clear()`. Startup history for crash investigation is kept. |
| Remove Downloaded Apps | Destructive, with size | `Storage.deleteApp` per Imported record. Signed and installed apps are unaffected. |
| Remove Exported Packages | Destructive, with size | Contents of `Documents/Archives`. |

**Never offered:**
- signed apps, which are needed for renewal (manage them per app in Apps);
- certificates, pairing records and Apple Account data (Keychain);
- settings and databases;
- history;
- other caches;
- the bundle.

Every deletion waits for signing, installing, updating, downloading and device transport to finish (`ZagActiveOperations`). Storage is re-measured afterwards.

## 9. Validation

**`scripts/test-zag-devices-activity.sh`** (new) has 107 checks on the production models and 22 static checks covering:
- migration of the legacy history;
- consolidation, grouping, filters and counts;
- missing and old-container icons, and removed apps;
- masked attribution;
- expiry policies;
- account privacy, isolation, bounding, reconciliation and forward compatibility;
- storage categories, totals, overlap, symlinks, hard links, unreadable folders, cancellation and files vanishing mid-scan;
- cleanup protections;
- known, future and unknown hardware;
- readiness states;
- iOS 16.4 API use, no private device APIs, no new network requests or telemetry.

**`scripts/test-zag-account-activity.sh`** froze the whole of `TabEnum.swift` against an old revision. It now freezes everything except the two replaced pages, which moved, and checks the routing and dictation guard in the new file. Its Git-based parts can't run in this extracted tree, but the narrowed comparison was verified against the untouched `745270e0` copy.

## 10. Still needs a physical device

- Appearance in light and dark, Dynamic Type at accessibility sizes, VoiceOver order, and iPad portrait, landscape and Stage Manager. Simulator builds are impossible because `IDevice.xcframework` has no simulator slice, so **no screenshots were produced**.
- Scrolling on an iPhone 8 with 100 history items.
- Storage scan time on an iPhone 8 with a large library.
- Check Now with modern and legacy pairing, valid and invalid records, and LocalDevVPN off.
- Retry Update from Activity.
- Each cleanup action, followed by a successful sign and install.
- Upgrade from Beta 9 with existing history, including icons from the old container.

## 11. Decisions for the owner

1. **Account Activity as a guest.** Should Account Activity show local guest events (profile photo, settings backups) before Zag Accounts exist? It currently does, labelled "On This Device".
2. **Wording.** "Zag Account sign-in isn't available in this version" deliberately makes no promise about future services.
3. **Repository refresh.** It is no longer in Activity; it remains on Sources.
4. **Needs Attention scope.** It lists the newest signed copy per app, including apps Zag Store holds but that may not be installed, because the installed-app inventory needs a device connection. Expired copies older than 7 days are omitted.
5. **Expansion.** Model-list coverage for iPads and the iPhone 17 family is deliberately not guessed; it can be added from verified identifiers.

---

## 12. Refinement after physical-device review (9 December 2026)

### Why rows were duplicated

Every coordinator recorded history on its own, and nothing linked the stages of an operation:

- `SigningHandler` wrote "Signed" under the signed copy's ID;
- the update coordinator wrote "Ready to Install" and "Installed" under the update ID;
- Apple Account signing and refresh history was reconstructed from each app's current record.

So one update appeared as Signed plus Updated, and installs outside the update flow were never recorded at all.

### The operation log

`Feather/Utilities/ZagAppOperationLog.swift` is versioned and bounded (400 events). It lives in `Application Support/ZagAppActivity/operations.json`, is written atomically off the caller's thread, and is not stored in UserDefaults.

**Correlation keys.** Each event carries the keys of the records it touched:

| Key | Identifies |
|---|---|
| `imported:<uuid>` | The Imported record |
| `signed:<uuid>` | The Signed record (certificate or Apple Account) |
| `update:<id>` | An update attempt |
| `self-update:<sha>` | A Zag Store update |

**Recorded only once confirmed:**

| Outcome | Where it is recorded |
|---|---|
| Imported | `AppFileHandler.addToDatabase`. Repository attribution comes only from a repository download (registered by `DownloadButtonView`); manual imports have none. |
| Signed | `SigningHandler.addToDatabase` (certificate); `ZagNativeAppInventory.save(signedOnly:)` (Apple Account) |
| Installed | Install sheet success (Gate4); `_confirmInstalledApp` (device inventory confirmed); repository Get install; `ZagNativeAppInventory.save`/`confirm` (device-verified) |
| Updated | Update coordinator `completeInstallation` and the native install path, after installation is confirmed. The version is the **installed package's own** `CFBundleShortVersionString`, not the repository listing. |
| Refreshed | `ZagNativeAppInventory` renewal or `confirmProfileRefresh`; certificate refresh in `ZagBatchCoordinator` |
| Failed | Update coordinator (with phase: Download, Import, Signing or Installation); `runInline` (Apple Account sign, install and refresh); certificate install paths; certificate refresh |
| Zag Store updated | `reconcileOnLaunch`, only after the executable-hash proof the post-update message uses. Deduplicated by hash. |
| Source added or removed | `Storage.addSource` (a transfer is one batch); `SourcesViewModel.removeSource` |
| Certificate added | `Storage.addCertificate`, after the save succeeds |
| Paired or Pairing Replaced | Lockdown desktop activation; modern desktop activation; on-device RPPairing completion. No device name or identifier is stored. |
| Cleaned Up | Manage Storage, with the measured bytes freed |

**Never recorded:** probes, repository refreshes, intermediate stages, cancellations or "already running" errors.

Event text is cleaned before it is stored:
- UDIDs, bearer tokens, JWTs and email addresses in error text are masked;
- error text is capped at 300 characters;
- an unmasked account label is dropped;
- artwork must be https or a bare file name.

### Consolidation (`ZagAppActivityTimeline.operations`)

Events are joined into operations by shared keys:

- **An import** joins the first signing of it within an hour. Signing the same import again is a new operation.
- **An install or update** completes a Signed operation whenever it happens, so a copy signed today and installed on Friday is one Installed row.
- **Retrying the same signed package** after a failed installation, within an hour, is one row with the success outcome; the failure stays in Steps. A retry that downloads and signs a new package is a new operation; the earlier failure stays visible, marked "Resolved later" and not counted as a Problem.
- **Two confirmations of the same success within 2 minutes** (installer plus coordinator) are one outcome, keeping the stronger: Updated over Installed.
- **A closed operation is never reopened.** An app installed last week and updated today shows both rows.
- **Batches.** The rows of one Refresh All or Update All with the same outcome merge into one row listing the apps; every app still counts. Failures stay separate.
- **Problems.** A failure is a Problem until a later success for the same app or update resolves it.

**History from before the log** is read conservatively:
- an old update "Installed" becomes Updated, with no version;
- an old "Ready to Install" with no install becomes Signed;
- an old certificate signing is absorbed into an update only when it is the same bundle ID within 3 minutes before that update was prepared;
- Apple Account apps become Installed only if the device verified them (`expiryVerified`), otherwise Signed;
- old-format records written after the log started are ignored, because the log already has them.

### Presentation

- **Summary order:** Updated, Installed, Signed, Problem or Problems. Each figure is exactly the number of apps its filter shows. Tapping one applies that filter; tapping it again shows all.
- **Day sections:** Today, Yesterday and Earlier use the Apps page's own `ZagLibraryHeader`, now internal rather than copied: same typography, chevron, 44 pt hit area, accessibility value and hint, and the same `easeInOut(0.28)` animation. The collapsed state is remembered. The day boundary follows the current calendar and time zone, and regroups on day change, time-zone change and significant time change.
- **Row layout:**
  - **Line 1:** a subtle tinted badge on the left and the time on the right, small and secondary.
  - **Line 2:** the app name, in semibold.
  - **Line 3:** "To 1.2.3" for an update, "Version 1.2.3" for an install, sign or import, the account for a refresh, the phase and reason for a failure, or the apps of a batch.
- **Artwork:** a fixed 62 pt icon with the repository logo, using `ZagRepositoryIconBadge`, which is now shared with Apps.
- **Timestamps:**
  - Today and Yesterday show the time only.
  - Earlier shows the date and time, for example "8 Dec · 14:32" in en_GB or "Dec 8 · 2:32 PM" in en_US, with the year when it isn't this year.
  - The full date is in details and in VoiceOver.
- **Search:** the placeholder reads "Updated, Installed and More". Search matches names, outcomes, versions (including "To 1.2.3"), source names, errors, accounts and batch members.
- **Needs Attention:**
  - Lists installed apps only. An app counts as installed if it is in the device's app list from this session ("Installed on this device"), or, when the device hasn't been read this session, in the last list Zag Store confirmed ("Installed when last checked").
  - Signed packages that aren't installed are never listed.
  - The expiry colour policy is unchanged.
- **Filters:** All Activity, Updated, Installed, Signed, Imported, Refreshed, Problems, and Sources, Pairing & Storage.
- **Localisation:** new strings use `String(localized:)` or `Text` literals, and 47 English keys were added to `Localizable.xcstrings` for translators. No translations were invented.

### Not added, and why

- **Certificate expiry and revocation events:** these are states, not events, and Needs Attention already shows them. Detecting them as events would mean background probing.
- **App removals:** without device evidence this would amount to unsupported uninstall detection. Section 9 of the brief was cut off at this point.
- **Batch summary rows:** never stored separately, so statistics can't double count.

## 13. Activity, redesigned (9 December 2026, third pass)

The second pass worked but looked generic: a four-figure panel over long rows of identical cards. This pass keeps every function and the same data, and changes how they're presented.

### What was wrong with the second pass

- **The summary was disconnected from the history.** Four all-time totals (Updated 15, Installed 0, Signed 48, Problems 2) sat above the list. They didn't say when anything happened, and tapping one filtered the list somewhere below.
- **Every row looked the same.** A badge, a time, a name, a detail line and a 62 pt icon, repeated. An update, a failure and a source being added had the same weight, so the page had no rhythm.
- **There was a lot of empty space and no character.** The cards were spacious but said little, and nothing on the page belonged to Zag Store in particular.
- **The figures were misleading.** "Installed 0" beside "Signed 48" read as a fault; see "Installed 0 and Signed 48" below.

### Direction

Activity is now a **timeline**: one vertical spine per day section, with a time column on the left and a node per entry, tinted by outcome. Each outcome has one colour and one glyph, used everywhere: updated is blue with an up arrow, installed is green with a down arrow, signed is purple with a signature, refreshed is teal, and a failure is red with an exclamation mark. Earlier records get a **dashed** node, so how much is known about an entry is visible at a glance, not hidden in a footnote. Everything is native SwiftUI on the Refraction materials. There are no decorative gradients, no extra cards and no new badges.

### The page

- **Pulse** (it replaces the four-figure panel):
  - The last 7 days as a sentence, for example "4 updated, 2 installed, 1 signed and 3 refreshed", with when the latest entry was recorded.
  - A status at the top right: "N Problems" (tapping it shows them), otherwise "N Expiring", otherwise "All Succeeded" or "All Resolved".
  - A 14-day strip of stacked bars in the outcome colours. The 7 days the sentence counts sit on a faint plate.
  - Tapping a day shows only that day, and the chip that appears removes it. VoiceOver reads each day in full.
- **Focus bar:** while a filter, period or day is chosen, a row of removable chips and the number of entries.
- **In Progress:** the update flow's live stages.
- **Needs Attention:** a horizontal strip of tiles. Each tile has a ring showing the remaining signing lifetime, in the Apps page's expiry colours, and says whether the app was seen on the device this session or when last checked.
- **Today, Yesterday, Earlier:** the Apps page's `ZagLibraryHeader`, collapsible as before. Earlier adds a day marker on the spine for each calendar date.
- **Entries:**
  - A 44 pt icon with the repository badge (scaled with the icon).
  - The name, then the coloured verb, then the detail (for example "To 1.5.0" or "Version 3.2").
  - A batch shows a fan of up to three icons.
  - "On This Device" marks a signed app that is installed now.
  - At accessibility sizes the time moves under the text, and names may wrap.
- **Details:** a pushed page with the steps of the operation and its actions (Retry Update, Open App, Resolve in Apps, Copy Error). The context menu offers the same actions.
- **Empty state:** three steps to the first entry: Sources, Apps, then automatic recording.

**Insights** (a sheet) holds the figures that used to crowd the page, for 7 days, 30 days or all time:
- Outcomes, each of which opens the filtered timeline;
- Reliability;
- Most Active Apps and Repositories;
- On This Device;
- Earlier Records.

### Toolbar

| Position | Tool | Purpose |
|---|---|---|
| Leading 1 | Insights (`chart.bar.xaxis`) | Opens Insights for the current scope |
| Leading 2 | Filter (`line.3.horizontal.decrease`, theme tint when active) | Outcome and period (App) or category (Account); Show All Days; Reset Filters |
| Principal | LOCAL VPN status | Unchanged, and centred on the page because both sides are groups of two |
| Trailing 1 | More (ellipsis, 20 pt semibold like Apps) | Export History… (CSV), Expand or Collapse All Days, Check Installed Apps |
| Trailing 2 | Avatar | Opens the Avatar popup, as on every main page |

Each tool is the system toolbar button used by the other pages, so sizes, rounding and spacing come from the same component. The search bar stays in the navigation drawer, so it doesn't take the full width of the toolbar.

**Inside the Avatar popup** there are no Avatar button and no Insights button. Filter and More sit beside the popup's close button, More gains an Insights item, and the popup's back button returns.

### Activity inside the Avatar popup

- **The Activity row** in the popup is now `NavigationLink(value: AccountDestination.activity)`, with the standard chevron. It pushes `ZagActivityScreen()`, the same view and model the tab uses, onto the popup's own stack.
- **The popup stays open.** The tab behind it never changes, whether or not Activity is a main tab, and the old hand-off that closed the popup and switched tabs is gone.
- **No recursion.** Recursion is prevented with `zagInsideAccountPopup`:
  - no Avatar button;
  - the Account scope's "Profile" button is hidden, so the popup can't present itself again.
- **Leaving the popup.** An action that leads elsewhere ("Resolve in Apps", or opening an entry's app page) closes the popup first, through `zagAccountClose`.
- `ZagAccountActivityHandoff.swift` and its test remain in the tree but are no longer used by the popup.

### Devices

- **Avatar:** hidden inside the popup, through the same `zagInsideAccountPopup` environment value, and kept on the main page.
- **Back navigation:** unchanged.
- **Text:**
  - The section is now "Readiness".
  - The Developer Mode row reads "Check in Settings" with nothing under it, and implies no state.

### Installed 0 and Signed 48

- **What earlier versions recorded:** only the update flow and certificate signing.
  - Their "Installed" status meant an **update** finished, so it is shown as Updated.
  - Installing a new app was never recorded, so those apps appear as **Signed**.
- **The direct install path:** it recorded Installed only when the device's app list could be read afterwards. It now also records Installed when the installer reports success (`LibraryCellView._installImmediately`). The later confirmation merges into the same entry.
- **Apple Account installs:** these are still recorded only after the device confirms them.
- **No fabricated history.** Nothing is backfilled or inferred: a signed app is never relabelled Installed.
- **What the page shows instead:**
  - "On This Device" on a signed entry whose app is installed now;
  - a dashed node for every earlier record;
  - a note under Earlier giving the date recording began;
  - Insights' On This Device ("Signed, on this device now: x of y") and Earlier Records sections.

### Account Activity

- **Contents:** the local guest profile and its own history, on the same spine:
  - an identity card: avatar, "Guest", "Kept on this iPhone only", and the event count;
  - day markers;
  - nodes in the theme colour, red for a failure.
- **Nothing remote:**
  - No membership, sync, backup or device record is shown unless it happened locally.
  - Patreon membership, cloud backup, repository sync and device management remain categories in the existing `ZagAccountActivity` model, with no data yet.
- **Privacy:** the history stays in its own store and never mixes with app history.

### Performance

- **Sections:** built once per change of history revision, filter, search or day, not on every render.
- **Rows:** `LazyVStack` inside each section.
- **Artwork:** decoded off the main thread and cached.
- **Export:** written off the main thread. Cells that a spreadsheet would read as formulas are escaped.
- **Network:** no new requests.

### Visual verification

- **The problem:** the full app can't run in a simulator, because IDevice.xcframework has no simulator slice, and it wasn't changed.
- **The harness:** `scripts/zag-activity-preview.sh` builds a small app from the **real** Activity sources and renders a history produced by the **real** timeline from operation-log events and earlier-format records.
  - The model, the toolbar VPN status and the Avatar are stand-ins with the same surface; they live in `scripts/ZagActivityPreview/`.
  - Artwork is generated locally, and nothing is fetched.
- **Screenshots** were taken on an iPhone 17 Pro and an iPad Air 11-inch (iOS 26.5 simulators):
  - light and dark;
  - the page, scrolled, and in a popup-shaped sheet;
  - the Account scope, empty, Insights and Details;
  - 375 and 320 pt widths;
  - an accessibility text size.
- **Fixes made from them:**
  - Insights labels were tinted;
  - the identity card wrapped;
  - at accessibility sizes, the status pill hyphenated, the headline truncated, the weekday letters collided and names truncated.
- **What the harness can't show:** iOS 16 and 17 rendering, the real toolbar on a physical iPhone 8 or SE, real Core Data history, and real artwork. Those need a device.

### Results

- **Devices and Activity:** 181 model checks and 223 static checks, all passing.
  - New coverage: the 14-day pulse (including a DST day), batch counting, the week window, restriction by period and day, day splitting, insights figures and reliability, compact row text, and CSV formula escaping.
  - Static checks: toolbar layout, tools inside the popup, nesting in the popup, a single implementation, no recursion, the Devices Avatar gate and text, installer-confirmed recording, lazy and cached rows, and off-main export.
- **All 83 `test-zag-*` suites:** 60 pass. The other 23 fail identically on the pristine baseline, run side by side, with the same exit codes and the same FAIL lines. Most need Git history, fixtures, arguments or a Python package this checkout doesn't have.
- **Native Release build** (generic iOS): succeeds, with no warnings in the changed files.


## 14. Final refinements and Your Sources (10 December 2026)

### Statistic cards

The pulse's sentence is replaced by three cards: **Updated**, **Installed** and **Signed**, in that order.
- **Period:** each card counts the last 7 days, the same days the pulse's plate marks. The card header says "Last 7 Days"; all-time figures appear only in Insights, under All Time.
- **What each counts:** apps, as the filters do. Signed is historical signing, never whether the app is on the device. Installed is a confirmed install.
- **Change:** a small arrow and the difference compare with the 7 days before. They appear only once the history covers those days, and only when the figure changed.
- **Interaction:** tapping a card shows that outcome for the week; tapping it again clears the filter. The number uses the shared flipping digits.
- **Layout:** a row on iPhone and iPad, a column at accessibility sizes.

The line under the cards carries what the cards don't: refreshes, then when the history last moved.

### Collapsing

The Apps page's sections are rows of a `List`, so the list animates them. Activity's rows are a lazy stack in a scroll view, and inserting or removing them there moves each row separately: the rows slid apart, the sections below detached from their headers, and rows overlapped for a few frames (recorded in the harness and confirmed frame by frame).

Each section's card now sits in `ZagCollapsibleReveal`:
- the card keeps its own height, and a clip around it animates one height with the Apps page's curve (`easeInOut`, 0.28 s); `ZagActivityCollapse.animation` is that curve;
- the header stays put, and the sections below follow that one height;
- rows fade in place as they appear, and fade while sliding up under the header as they go, as the Apps rows do;
- `ZagGeometryGroup` (now shared from `ZagScopeBar.swift`) moves each card as one piece on iOS 17 and later;
- a closed section's rows are released after the animation, so a long history costs nothing while closed;
- under Reduce Motion the height changes at once and the rows only fade;
- the chevron is the Apps header's own.

A single `ZagActivityCollapse` holds the remembered states, so Expand All and Collapse All animate inside the same transaction.

### Dates

- **Details:** the Date row reads "Thu, 10 Dec 2026 at 12:36 am" in English, in the device's time zone. Other languages use their own abbreviated weekday, day, month, year and time. VoiceOver reads the full date.
- **Timeline:** times are unchanged.
- **Day markers:** each day in every section starts with a calendar tile drawn natively after the News announcement's calendar (the gradient month strip, a large day, the year only when it isn't this year), the weekday, how long ago, and the number of entries. Account Activity uses the same marker.

### Insights

- **Navigation:** Insights uses `ZagScopeBar` twice: once for App and Account, and once, separately, for 7 Days, 30 Days and All Time. It closes with the popups' X button.
- **App panels:**
  - **Outcomes:** the three cards for the chosen period, compared with the period before.
  - **Over Time:** stacked bars per day, or per month when all time spans more than 30 days; the last 12 months are shown and the panel says so.
  - **Reliability**, **Most Active Apps** and **Repositories**, with their icons.
  - **On This Device:** signed apps that are installed now.
  - **Record Completeness.**
- **Account panels:** Profile and By Category, with no invented account figures.
- **Charts:** the bars are drawn without the Charts framework, which added about a second to the first render in the harness.

### Your Sources

The block is now a card. It is the same button, opening all apps from your sources, and the repositories below it are unchanged.
- **The number of apps**, large, with the same flipping digits (`ZagNumericTextTransition(value: totalApps)`), updating live as repositories load or refresh. Until something has loaded it reads "apps loading", not a red 0.
- **The number of repositories**, also flipping.
- **A spectrum:** each repository's share of the apps, largest first, in its feed's own tint, or the theme colour in lighter steps.
- **A legend:** the largest repositories by name and count, then "+N more · M apps".
- **Icons:** the largest repositories' icons, fanned out, through the same cached `LazyImage` the rows use.
- **A status line from the page's own state:**
  - "Refreshing N of M";
  - "Loading your repositories";
  - "N repositories couldn't be loaded" or "…showing their last saved copy", from the last refresh's summary;
  - "All loaded · newest release …".

Nothing is fetched for the card, and every figure comes from `ZagSourcesOverview`, which is tested on the host. iPad (regular width) arranges it in columns across the full width; accessibility sizes stack it. With no repositories the page keeps its existing empty state.

### Harness

The new scenes are:
- `collapse`: Today toggling, for recording;
- `insights-account`;
- `sources`, `sources-one`, `sources-loading`, `sources-live` (counts change every 1.5 s, for recording the flip) and `sources-320`.

`ZAG_PREVIEW_APPEARANCES` and `ZAG_PREVIEW_CONTENT_SIZE` (restored afterwards) select the appearance and text size. The Sources scene uses the real card and model with placeholder repository rows.
