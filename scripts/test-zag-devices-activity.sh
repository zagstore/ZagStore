#!/bin/bash
# Devices and Activity redesign: host tests of the production models plus
# static checks of the pages (privacy, performance and layout rules).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-devices-activity.XXXXXX")
trap 'chmod -R u+rwx "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
U="$ROOT/Feather/Utilities"

xcrun swiftc -parse-as-library -warnings-as-errors \
	"$U/ZagAccountActivity.swift" "$U/ZagAppOperationLog.swift" "$U/ZagAppActivityTimeline.swift" \
	"$U/ZagStorageUsage.swift" "$U/ZagDeviceProfile.swift" "$U/ZagSigningReadiness.swift" "$U/ZagSourcesOverview.swift" \
	"$ROOT/scripts/ZagDevicesActivityTests.swift" -o "$WORK/tests"
TMPDIR="$WORK/" "$WORK/tests"

python3 - "$ROOT" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
F = root / "Feather"
page = (F / "Views/Activity/ZagActivityPage.swift").read_text()
timelineViews = (F / "Views/Activity/ZagActivityTimelineViews.swift").read_text()
accountViews = (F / "Views/Activity/ZagAccountActivityViews.swift").read_text()
insightsView = (F / "Views/Activity/ZagActivityInsightsView.swift").read_text()
activity = page + timelineViews + accountViews + insightsView
tabbar = (F / "Views/TabView/VariedTabbarView.swift").read_text()
popup = tabbar.split("struct ZagAccountPopup:", 1)[1].split("private struct ZagAccountToolbarHeading", 1)[0]
devices = (F / "Views/Devices/ZagDevicesPage.swift").read_text()
tabs = (F / "Views/TabView/TabEnum.swift").read_text()
profile = (F / "Utilities/ZagDeviceProfile.swift").read_text()
storage = (F / "Utilities/ZagStorageUsage.swift").read_text()
account = (F / "Utilities/ZagAccountActivity.swift").read_text()
timeline = (F / "Utilities/ZagAppActivityTimeline.swift").read_text()
refresh = (F / "Utilities/FreeAccount/ZagFreeAccountRefresh.swift").read_text()
expiry = (root / "NimbleKit/Sources/NimbleExtensions/Color/Color+expiration.swift").read_text()
both = activity + devices
oplog = (F / "Utilities/ZagAppOperationLog.swift").read_text()
recorder = (F / "Utilities/ZagAppOperationRecorder+App.swift").read_text()
library = (F / "Views/Library/LibraryView.swift").read_text()
cell = (F / "Views/Library/LibraryCellView.swift").read_text()
pairing = (F / "RPPairing/ZagRPPairingCore.swift").read_text()
selfupdate = (F / "Utilities/ZagSelfUpdateCoordinator.swift").read_text()
inventory = (F / "Backend/Storage/ZagNativeAppInventory.swift").read_text()
signing = (F / "Utilities/Handlers/SigningHandler.swift").read_text()
def code(text): return re.sub(r"//[^\n]*", "", text)
checks = {
    "the dock still routes to the redesigned pages":
        "case .activity: ZagActivityPage()" in tabs and "case .devices: NavigationStack { ZagDevicesPage() }" in tabs,
    "the old pages are gone from TabEnum":
        "struct ZagDevicesPage" not in tabs and "struct ZagActivityPage" not in tabs and "History Filter" not in tabs,
    "Activity has exactly two scopes in the native scope bar":
        'titles: ["App Activity", "Account Activity"]' in page and page.count("ZagScopeBar(") == 1,
    "Insights reuses the scope bar for its scopes and, separately, its periods":
        insightsView.count("ZagScopeBar(") == 2
        and 'titles: ["App Activity", "Account Activity"]' in insightsView
        and 'titles: ["7 Days", "30 Days", "All Time"]' in insightsView
        and "Picker(" not in insightsView and "Segmented" not in insightsView,
    "Insights closes with the popups' own X button, not Done":
        'Button { dismiss() } label: {\n\t\t\t\t\t\tImage(systemName: "xmark")\n\t\t\t\t\t}\n\t\t\t\t\t.accessibilityLabel("Close")' in insightsView
        and 'Button("Done")' not in insightsView and "ToolbarItem(placement: .topBarTrailing)" in insightsView,
    "Insights draws its trend natively (no chart framework loaded at launch)":
        "import Charts" not in insightsView and "ZagInsightsTrendChart(trend: trend)" in insightsView,
    "the five status tabs are gone":
        '"Ready to Install", "Failed"]' not in activity and "showStatistics" not in activity,
    "Activity reuses the existing update path (no parallel engine)":
        "transactions.prepareAsync(update)" in activity and "transactions.installPreparedUpdate(signedUUID: signedUUID)" in activity,
    "legacy history is read, not rewritten":
        "zagStore.updateActivityHistory.v1" not in activity and "ZagUpdateTransactionManager.shared.activityHistory.map" in activity,
    "artwork is decoded off the main thread and cached":
        "Task.detached(priority: .utility) { () -> UIImage?" in activity and "NSCache<NSURL, UIImage>" in activity,
    "artwork slots have a fixed size":
        ".frame(width: size, height: size)" in activity,
    "Apple Account policy thresholds match ZagAppleIDProfileValidity":
        "case ...172_800: self = .urgent" in refresh and "case ...345_600: self = .soon" in refresh
        and "appleAccountUrgent: TimeInterval = 172_800" in timeline and "appleAccountSoon: TimeInterval = 345_600" in timeline,
    "certificate policy matches Color.expiration (red under 14 days)":
        "case ..<14:" in expiry and "certificateUrgentDays = 14" in timeline,
    "no private device APIs on Devices":
        not re.search(r"MobileGestalt|MGCopyAnswer|identifierForVendor|uniqueIdentifier|serialNumber", code(devices + profile)),
    "no UDID or pairing identity is displayed":
        "udid" not in devices.lower() and "artifactDeviceUDID" not in activity,
    "pairing checks run only on request":
        devices.count("verification.verify()") == 1 and "func requestCheck()" in devices
        and ".onAppear {\n\t\t\tlink.startIfNeeded()\n\t\t\tsigningMonitor.refresh()\n\t\t\tstorage.refresh(force: false)" in devices,
    "Devices: signing readiness comes from the native Apple ID catalog, refreshed on every change":
        "@ObservedObject private var signingMonitor = ZagSigningReadinessMonitor.shared" in devices
        and "signing: signingMonitor.readiness" in devices and "ZagSigningSummary" not in devices
        and ".registry.v2" not in devices,
    "Devices: Zag VPN, device services, pairing and signing are separate rows":
        all(f'statusRow("{t}"' in devices for t in ["Pairing", "Zag VPN", "Device Services"]) and "signingRow(signing)" in devices
        and "LocalDevVPN" not in devices,
    "Signing changes are announced by the Apple ID keychain":
        (F / "Utilities/FreeAccount/ZagNativeAppleIDs.swift").read_text().count("signingStateChanged()") >= 4,
    "storage is measured off the main thread and reused":
        "Task.detached(priority: .utility) { () -> Result<ZagStorageReport, Error>" in devices
        and "reuseInterval: TimeInterval = 5 * 60" in devices,
    "the scanner never follows links or leaves the volume":
        "FTS_PHYSICAL | FTS_XDEV" in storage and "FTS_LOGICAL" not in storage,
    "cleanup never touches certificates, pairing, accounts or settings":
        not re.search(r"resetCertificates|resetUserDefaults|removePersistentDomain|clearContext|HTTPCookieStorage|Keychain|Certificates\"", devices),
    "valuable data needs confirmation and idle operations":
        "role: action.isValuable ? .destructive : nil" in devices and "storage.operationsActive" in devices,
    "battery monitoring only while Devices is visible":
        ".onDisappear { ZagBatterySnapshot.stopMonitoring() }" in devices,
    "account events are provider-neutral (no Patreon coupling)":
        "patreon" not in code(account).lower() and "entitlement" not in code(account).lower(),
    "account history never in UserDefaults (settings backups export those)":
        "UserDefaults" not in account,
    "no new telemetry or network requests in these features":
        not re.search(r"URLSession|dataTask|ZagActivityReporter|ZagFirstLaunchReporter", both + account + storage + profile + timeline),
    "iOS 16.4: no iOS 17-only APIs without availability checks":
        not re.search(r"ContentUnavailableView|\.onChange\(of: [^)]*\) \{ _, |sensoryFeedback|@Observable|\.scrollPosition\(|containerRelativeFrame", both),
    "the search placeholder is exactly \"Updated, Installed and More\" and localisable":
        'prompt: Text("Updated, Installed and More")' in activity and 'String(localized: "Updated, Installed and More")' in activity
        and "Search Activity" not in activity,
    "Today, Yesterday and Earlier use the Apps page's own collapsible header and animation":
        "struct ZagLibraryHeader: View" in library and "private struct ZagLibraryHeader" not in library
        and "ZagLibraryHeader(title: section.title" in activity
        and "static let animation = Animation.easeInOut(duration: 0.28)" in timelineViews
        and "withAnimation(.easeInOut(duration: 0.28))" in library
        and "withAnimation(ZagActivityCollapse.animation) {\n\t\t\t\t\tcollapse.toggle(section.day)" in timelineViews
        and "withAnimation(ZagActivityCollapse.animation) { collapse.setAll(collapsed) }" in page,
    "a section collapses as one piece and releases its rows once closed":
        "ZagCollapsibleReveal(isExpanded: !isCollapsed)" in timelineViews
        and timelineViews.count(".modifier(ZagGeometryGroup())") == 2
        and "isMounted = false" in timelineViews
        and "reduceMotion ? nil : ZagActivityCollapse.animation" in timelineViews
        and "@AppStorage(\"ZagStore.activity.collapsed" not in activity
        and "@StateObject private var collapse = ZagActivityCollapse()" in page,
    "repository logos use the Apps page's own badge, unchanged at the Apps size":
        "ZagRepositoryIconBadge(url: repositoryIconURL)" in cell and "var iconSize: CGFloat = 62" in cell
        and "size: 20 * scale" in cell and ".offset(x: 46 * scale, y: 4 * scale)" in cell
        and activity.count("ZagRepositoryIconBadge(url: icon, iconSize: size)") == 1,
    "the statistics panel is replaced by the pulse; figures live in Insights and match the filters":
        "ZagAppActivitySummary.make" not in timelineViews and "ZagActivityPulseCard(" in timelineViews
        and "ZagActivityInsights.make(items, installedNow: appModel.installedNow)" in insightsView
        and "apply(.app, ZagActivityViewState(filter: filter, period: period))" in insightsView,
    "three statistic cards for the week, in order, filtering the timeline":
        "ForEach([ZagAppActivityFilter.updated, .installed, .signed], id: \\.self) { filter in" in timelineViews
        and "count: pulse.weekCount(kind)" in timelineViews
        and "ZagNumericTextTransition(value: count)" in timelineViews
        and "weekFilter: state.period == .week && state.day == nil ? state.filter : nil" in timelineViews,
    "days are marked with the News calendar tile, drawn natively":
        "struct ZagCalendarTile: View" in timelineViews and "WKWebView" not in activity
        and "ZagActivityDayMarker(date:" in accountViews and "case .day(let date, let count):" in timelineViews,
    "the detail Date row uses the full format, read out in full":
        'LabeledContent("Date", value: ZagActivityTimestamp.detail(item.date' in timelineViews
        and ".accessibilityValue(Text(ZagActivityTimestamp.full(" in timelineViews,
    "main page: Insights and Filter left, More and Avatar right, VPN centred":
        re.search(r"ToolbarItemGroup\(placement: \.topBarLeading\) \{\s*insightsButton\s*filterMenu\s*\}", page) is not None
        and re.search(r"ToolbarItem\(placement: \.principal\) \{ ZagLocalVPNToolbarStatus\(\) \}", page) is not None
        and re.search(r"ToolbarItemGroup\(placement: \.topBarTrailing\) \{\s*moreMenu\s*ZagProfileToolbarButton\(\)", page) is not None,
    "inside the Avatar popup Activity shows no Avatar and keeps its tools":
        page.count("ZagProfileToolbarButton()") == 1
        and page.index("if insideAccountPopup {") < page.index("filterMenu\n\t\t\t\tmoreMenu") < page.index("} else {", page.index("if insideAccountPopup {")),
    "Avatar popup: no Signing row; App Updates, Zag VPN, Installation, Certificates, Devices, Activity, Notifications":
        "AccountDestination.signing" not in popup and "case .signing" not in popup
        and [popup.index(f"NavigationLink(value: AccountDestination.{d})") for d in ["updates", "vpn", "installation", "certificates", "devices", "activity", "notifications"]]
            == sorted(popup.index(f"NavigationLink(value: AccountDestination.{d})") for d in ["updates", "vpn", "installation", "certificates", "devices", "activity", "notifications"]),
    "Avatar popup: Zag VPN opens the same page as Settings":
        "case .vpn: ZagVPNView()" in popup and "ZagVPNView()" in (F / "Views/Settings/SettingsView.swift").read_text()
        and "ZagIntegratedVPN" not in tabbar,
    "the Avatar popup pushes Activity in its own stack with a chevron":
        "NavigationLink(value: AccountDestination.activity)" in popup and "case .activity: ZagActivityScreen()" in popup
        and "onOpenActivity" not in tabbar and "ZagActivityPage()" not in popup and "activityHandoff" not in tabbar,
    "one Activity implementation: the page wraps the same screen":
        "NBNavigationView(\"Activity\") {\n\t\t\tZagActivityScreen()" in page and "struct ZagActivityScreen: View" in page
        and page.count("NavigationStack") == 0,
    "no recursive Avatar popup from Account Activity":
        "if !insideAccountPopup {\n\t\t\t\t\t\tButton(\"Profile\")" in accountViews
        and accountViews.count("Button(\"Profile\")") == 1,
    "Devices hides the Avatar only inside the popup":
        "@Environment(\\.zagInsideAccountPopup) private var insideAccountPopup" in devices
        and "if !insideAccountPopup {\n\t\t\t\tToolbarItem(placement: .topBarTrailing) {\n\t\t\t\t\tZagProfileToolbarButton()" in devices,
    "Devices: Readiness, and Developer Mode without the explanation":
        'ZagSectionHeading(title: "Readiness")' in devices and "Zag Store Readiness" not in devices
        and 'statusRow("Developer Mode", value: "Check in Settings", detail: nil, tone: .neutral)' in devices
        and "doesn't let apps read this setting. It's required" not in devices,
    "an installer-confirmed install is recorded even if the app list can't be read":
        cell.index("ZagAppOperationRecorder.recordApp(.installed, app,") < cell.index("let confirmed = await onInstallCompleted?(app)"),
    "the timeline is lazy and derived once per change, not per redraw":
        "LazyVStack(spacing: 0)" in timelineViews and ".onChange(of: key) { _ in recompute() }" in timelineViews
        and "if next != presentation { presentation = next }" in timelineViews,
    "export writes off the main thread and escapes spreadsheet formulas":
        "Task.detached(priority: .userInitiated) { () -> URL?" in page and '"=+-@\\t\\r".contains(first)' in timeline,
    "an update is recorded as Updated only once installation is confirmed":
        library.count("recordUpdateOutcome(.updated") == 2
        and library.index('recordActivity(updateID: pending.updateID, status: "Installed"') < library.index("recordUpdateOutcome(.updated, updateID: pending.updateID")
        and "recordUpdateOutcome(.updated" not in library[library.index('status: "Ready to Install"') - 300:library.index('status: "Ready to Install"') + 300],
    "an update's version is the installed package's own":
        "version: kind == .updated ? signed?.version : nil" in library,
    "Apple Account outcomes are recorded by the inventory after confirmation":
        inventory.count("recordActivity(") == 4 and "if signedOnly { kind = .signed }" in inventory,
    "Zag Store's own update is recorded only from the verified executable":
        selfupdate.index("actualHash.caseInsensitiveCompare(expectedHash) == .orderedSame") < selfupdate.index("kind: .storeUpdated")
        and "recordImport" not in selfupdate and "recordApp(" not in selfupdate and "if !sha256Only {" in signing,
    "pairing events carry no device name or identifier":
        all("udid" not in line.lower() and "identity" not in line for line in pairing.splitlines() if "ZagAppOperationEvent(" in line),
    "the operation log never uses UserDefaults or the network":
        "UserDefaults" not in code(oplog) and not re.search(r"URLSession|dataTask", oplog + recorder),
}
failed = [name for name, ok in checks.items() if not ok]
for name, ok in checks.items():
    print(("PASS  " if ok else "FAIL  ") + name)
sys.exit(1 if failed else 0)
PY
echo "PASS: Devices and Activity"
