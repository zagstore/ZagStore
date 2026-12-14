import SwiftUI
import Combine
import CoreData
import NimbleViews
import NukeUI

// Activity: what Zag Store has done, as a timeline.
//
// App Activity opens with the fortnight's pulse (what happened each day and
// what the last seven days add up to), then anything that needs a decision
// (problems, expiring installed apps, operations running now), then the
// timeline itself: one entry per operation on a spine, coloured by outcome,
// grouped into collapsible Today, Yesterday and Earlier sections with a
// marker for every earlier day. Outcomes come from the operation log
// (ZagAppOperationLog), which records only what was confirmed.
//
// Account Activity shows the local guest profile's history on the same
// spine, isolated from app history, and is ready for Zag Account later.
//
// The same screen is a main page (VPN status centred between two pairs of
// tools) and a destination inside the Avatar popup, where the popup's back
// navigation and close button take the place of the Avatar.

enum ZagActivityScope: String { case app, account }

/// The standalone page: a navigation stack of its own around the screen.
struct ZagActivityPage: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		NBNavigationView(ZagAppLanguage.localized("Activity")) {
			ZagActivityScreen()
		}
	}
}

/// The filters, period and day the timeline is showing, shared by the
/// toolbar tools and the content.
struct ZagActivityViewState: Equatable {
	var filter = ZagAppActivityFilter.all
	var period = ZagActivityPeriod.all
	/// One day picked from the pulse, overriding the period.
	var day: Date?
	var accountCategory: ZagAccountActivityCategory?

	var isFiltered: Bool { filter != .all || period != .all || day != nil }
}

/// Activity's content and tools, wherever it is presented. Inside the Avatar
/// popup it is pushed onto the popup's own stack: no second Avatar, no
/// second navigation stack.
struct ZagActivityScreen: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@AppStorage("ZagStore.activity.scope") private var scopeRaw = ZagActivityScope.app.rawValue
	/// Which day sections are collapsed: one owner for the headers and
	/// Expand All / Collapse All, so every change animates.
	@StateObject private var collapse = ZagActivityCollapse()
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@Environment(\.zagInsideAccountPopup) private var insideAccountPopup
	@StateObject private var appModel = ZagAppActivityModel.shared
	@StateObject private var accountModel = ZagAccountActivityModel()
	@ObservedObject private var pairingCore = ZagRPPairingCore.shared
	@State private var scopeSlide = ZagTabSlideState()
	@State private var state = ZagActivityViewState()
	@State private var searchText = ""
	@State private var showInsights = false
	/// Filters chosen in Insights for the other scope: applied once the
	/// scope has changed, instead of the usual reset.
	@State private var pendingState: ZagActivityViewState?
	@State private var export: ZagActivityExportFile?
	@State private var exportFailed = false
	@FocusState private var searchFieldFocused: Bool
	@State private var dictationAvailable = false

	private var scope: ZagActivityScope { ZagActivityScope(rawValue: scopeRaw) ?? .app }
	private var themeTint: Color { Color(hex: themeColorHex) }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ScrollView {
			VStack(alignment: .leading, spacing: 20) {
				ZagScopeBar(
					selection: $scopeRaw.zagTabSlide($scopeSlide, order: [ZagActivityScope.app.rawValue, ZagActivityScope.account.rawValue]),
					titles: ["App Activity", "Account Activity"],
					values: [ZagActivityScope.app.rawValue, ZagActivityScope.account.rawValue]
				)
				.frame(maxWidth: .infinity)
				.frame(height: ZagScopeBar.controlHeight)
				.accessibilityLabel(ZagAppLanguage.localized("Activity Type"))

				Group {
					switch scope {
					case .app: ZagAppActivityContent(model: appModel, collapse: collapse, state: $state, query: searchText)
					case .account: ZagAccountActivityContent(model: accountModel, state: $state, query: searchText)
					}
				}
				.zagTabSlideIn(scopeSlide)
				.id(scope)
			}
			.padding(.horizontal, ZagListLayout.horizontalInset)
			.padding(.top, 12)
			.padding(.bottom, 24)
			// A readable column on iPad; the full width on iPhone.
			.frame(maxWidth: 820)
			.frame(maxWidth: .infinity)
		}
		.zagDockClearance()
		.zagWallpaperSurface()
		.navigationTitle(ZagAppLanguage.localized("Activity"))
		// Inline like the popup's other destinations; the main page keeps its own.
		.modifier(ZagInlineTitleInPopup(inPopup: insideAccountPopup))
		.navigationDestination(for: ZagActivityItemRoute.self) { route in
			ZagActivityDetailRoute(route: route, model: appModel)
		}
		.searchable(text: $searchText, placement: .platform(), prompt: Text(verbatim: ZagAppLanguage.localized("Updated, Installed and More")))
		.modifier(ZagRepositorySearchFocusModifier(isFocused: $searchFieldFocused))
		.background {
			ZagNativeSearchMicInstaller(
				isAvailable: dictationAvailable,
				action: startDictationFromSearchMic,
				prompt: ZagAppLanguage.localized("Updated, Installed and More"),
				activePrompt: ZagAppLanguage.localized("Updated, Installed and More")
			)
			.frame(width: 0, height: 0)
		}
		.onAppear {
			appModel.start()
			accountModel.start()
			probeSystemDictation()
		}
		.onChange(of: scopeRaw) { _ in
			// Filters belong to the scope they were set in.
			state = pendingState ?? ZagActivityViewState()
			pendingState = nil
		}
		.toolbar { toolbar }
		.sheet(isPresented: $showInsights) {
			ZagActivityInsightsView(scope: scope, appModel: appModel, accountModel: accountModel) { target, filters in
				withAnimation(.easeInOut(duration: 0.25)) {
					if target == scope {
						state = filters
					} else {
						pendingState = filters
						scopeRaw = target.rawValue
					}
				}
			}
			.tint(themeTint)
		}
		.sheet(item: $export) { file in
			ZagActivityShareSheet(items: [file.url])
		}
		.alert(ZagAppLanguage.localized("Couldn't Export Activity"), isPresented: $exportFailed) {
			Button(ZagAppLanguage.localized("OK"), role: .cancel) {}
		}
	}

	// MARK: Tools

	/// Main page: Filter and Insights on the left, More and the Avatar on the
	/// right, the VPN status centred between them. Inside the Avatar popup the
	/// popup's back button leads, so Insights moves into More and the
	/// popup's close button replaces the Avatar.
	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		if insideAccountPopup {
			ToolbarItemGroup(placement: .topBarTrailing) {
				filterMenu
				moreMenu
			}
		} else {
			ToolbarItemGroup(placement: .topBarLeading) {
				filterMenu
				insightsButton
			}
			ToolbarItem(placement: .principal) { ZagLocalVPNToolbarStatus() }
			ToolbarItemGroup(placement: .topBarTrailing) {
				moreMenu
				ZagProfileToolbarButton()
					.tint(.primary)
					.padding(.trailing, -2)
			}
		}
	}

	private var insightsButton: some View {
		Button {
			showInsights = true
		} label: {
			Image(systemName: "chart.bar.xaxis")
				.font(.system(size: 18, weight: .regular))
		}
		.foregroundStyle(.primary)
		.accessibilityLabel(ZagAppLanguage.localized("Insights"))
		.accessibilityHint(scope == .app ? ZagAppLanguage.localized("Shows what your app activity adds up to") : ZagAppLanguage.localized("Shows a summary of account activity"))
	}

	private var filterMenu: some View {
		let active = scope == .app ? state.isFiltered : state.accountCategory != nil
		return Menu {
			switch scope {
			case .app:
				Picker(ZagAppLanguage.localized("Show"), selection: $state.filter) {
					ForEach(ZagAppActivityFilter.allCases, id: \.self) { Text(verbatim: ZagAppLanguage.localized($0.title)).tag($0) }
				}
				Picker(selection: $state.period) {
					ForEach(ZagActivityPeriod.allCases, id: \.self) { Text(verbatim: ZagAppLanguage.localized($0.title)).tag($0) }
				} label: {
					Label(ZagAppLanguage.localized("Period"), systemImage: "calendar")
				}
				.pickerStyle(.menu)
				if let day = state.day {
					Button {
						state.day = nil
					} label: {
						Label(ZagAppLanguage.template("Show All Days ({0})", arguments: [String(describing: day.formatted(.dateTime.day().month(.abbreviated)))]), systemImage: "calendar.badge.minus")
					}
				}
			case .account:
				Picker(ZagAppLanguage.localized("Show"), selection: $state.accountCategory) {
					Text(verbatim: ZagAppLanguage.localized("All Account Activity")).tag(ZagAccountActivityCategory?.none)
					ForEach(accountModel.categories, id: \.self) { Text(verbatim: ZagAppLanguage.localized($0.title)).tag(Optional($0)) }
				}
			}
			if active {
				Divider()
				Button(role: .destructive) {
					withAnimation(.easeInOut(duration: 0.25)) { state = ZagActivityViewState() }
				} label: {
					Label(ZagAppLanguage.localized("Reset Filters"), systemImage: "xmark.circle")
				}
			}
		} label: {
			ZagNavigationZSlidersGlyph(selected: active)
		}
		.foregroundStyle(active ? themeTint : Color.primary)
		.accessibilityLabel(ZagAppLanguage.localized("Filter Activity"))
		.accessibilityValue(active ? Text(verbatim: ZagAppLanguage.localized("Filtered")) : Text(verbatim: ZagAppLanguage.localized("All Activity")))
	}

	private var moreMenu: some View {
		Menu {
			if insideAccountPopup {
				Button {
					showInsights = true
				} label: {
					Label(ZagAppLanguage.localized("Insights"), systemImage: "chart.bar.xaxis")
				}
			}
			Button {
				exportHistory()
			} label: {
				Label(ZagAppLanguage.localized("Export History…"), systemImage: "square.and.arrow.up")
			}
			if scope == .app {
				Section {
					Button {
						setAllCollapsed(false)
					} label: {
						Label(ZagAppLanguage.localized("Expand All Days"), systemImage: "rectangle.expand.vertical")
					}
					.disabled(collapse.collapsed.isEmpty)
					Button {
						setAllCollapsed(true)
					} label: {
						Label(ZagAppLanguage.localized("Collapse All Days"), systemImage: "rectangle.compress.vertical")
					}
					.disabled(collapse.collapsed.count == ZagAppActivitySection.Day.allCases.count)
				}
				Section {
					Button {
						checkInstalledApps()
					} label: {
						Label(ZagAppLanguage.localized("Check Installed Apps"), systemImage: "arrow.triangle.2.circlepath")
					}
					.disabled(!pairingCore.pairingFileExists || pairingCore.installedAppsState == .refreshing)
				} footer: {
					Text(verbatim: ZagAppLanguage.template("Updates which apps are on this {0}.", arguments: [String(describing: ZagDeviceWording.noun)]))
				}
			}
		} label: {
			Image(systemName: "ellipsis")
				.font(.system(size: 20, weight: .semibold))
		}
		.foregroundStyle(.primary)
		.accessibilityLabel(ZagAppLanguage.localized("More Activity Actions"))
	}

	private func setAllCollapsed(_ collapsed: Bool) {
		withAnimation(ZagActivityCollapse.animation) { collapse.setAll(collapsed) }
	}

	/// The device's app list, read through the existing pairing; it updates
	/// Needs Attention and which signed apps are on this device.
	private func checkInstalledApps() {
		try? pairingCore.refreshInstalledApps(joinExisting: true) { _ in
			Task { @MainActor in ZagAppActivityModel.shared.scheduleRebuild() }
		}
	}

	/// What the timeline shows now, as CSV in a temporary file for the share
	/// sheet. Written off the main thread; nothing leaves the device unless
	/// the user shares it.
	private func exportHistory() {
		let name = ZagAppLanguage.localized("Zag Store Activity") + " " + Date().formatted(.iso8601.year().month().day())
		let text: String
		switch scope {
		case .app:
			text = ZagActivityExport.csv(appModel.visibleItems(state: state, query: searchText, now: Date()))
		case .account:
			text = ZagActivityExport.accountCSV(accountModel.visible(category: state.accountCategory, query: searchText))
		}
		Task {
			let url = await Task.detached(priority: .userInitiated) { () -> URL? in
				let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ZagActivityExport", isDirectory: true)
				try? FileManager.default.removeItem(at: directory)
				let url = directory.appendingPathComponent(name + ".csv")
				do {
					try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
					try Data(text.utf8).write(to: url, options: .atomic)
					return url
				} catch {
					return nil
				}
			}.value
			if let url { export = ZagActivityExportFile(url: url) } else { exportFailed = true }
		}
	}

	// MARK: Dictation

	// The search field's system dictation button, unchanged from the
	// previous Activity page (iOS 17 and later only).
	private func probeSystemDictation() {
		guard #available(iOS 17.0, *) else { return }
		guard let cls = NSClassFromString("UIDictationController") as? NSObject.Type,
			  cls.responds(to: NSSelectorFromString("sharedInstance")),
			  let controller = cls.perform(NSSelectorFromString("sharedInstance"))?.takeUnretainedValue() as? NSObject
		else {
			dictationAvailable = false
			return
		}
		dictationAvailable = controller.responds(to: NSSelectorFromString("startDictation"))
	}

	private func startDictationFromSearchMic() {
		guard #available(iOS 17.0, *) else { return }
		searchFieldFocused = true
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
			guard let cls = NSClassFromString("UIDictationController") as? NSObject.Type,
				  cls.responds(to: NSSelectorFromString("sharedInstance")),
				  let controller = cls.perform(NSSelectorFromString("sharedInstance"))?.takeUnretainedValue() as? NSObject
			else { return }
			let preheat = NSSelectorFromString("preheatIfNecessary")
			if controller.responds(to: preheat) { _ = controller.perform(preheat) }
			let start = NSSelectorFromString("startDictation")
			if controller.responds(to: start) { _ = controller.perform(start) }
		}
	}
}

struct ZagActivityExportFile: Identifiable {
	let url: URL
	var id: URL { url }
}

struct ZagActivityShareSheet: UIViewControllerRepresentable {
	let items: [Any]

	func makeUIViewController(context: Context) -> UIActivityViewController {
		UIActivityViewController(activityItems: items, applicationActivities: nil)
	}

	func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct ZagInlineTitleInPopup: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let inPopup: Bool

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if inPopup {
			content.navigationBarTitleDisplayMode(.inline)
		} else {
			content
		}
	}
}

// MARK: - App Activity model

/// Builds the timeline from the operation log and the records that predate
/// it. Inputs are copied into value types on the main actor; consolidation
/// and file checks run off it.
@MainActor
final class ZagAppActivityModel: ObservableObject {
	static let shared = ZagAppActivityModel()

	@Published private(set) var items: [ZagAppActivityItem] = []
	@Published private(set) var attention: [ZagActivityAttention] = []
	@Published private(set) var loaded = false
	/// Bundle IDs on the device: its list read this session, or else the last
	/// list Zag Store confirmed. Present state, never history.
	@Published private(set) var installedNow: Set<String> = []
	@Published private(set) var installedNowIsLive = false
	/// When the operation log began; earlier rows come from older records.
	@Published private(set) var recordingSince: Date?
	/// Advances whenever the items change, so views can cache what they
	/// derive from them.
	@Published private(set) var revision = 0

	private var observations = Set<AnyCancellable>()
	private var rebuildTask: Task<Void, Never>?
	private var started = false

	static var iconsDirectory: URL { ZagAppOperationRecorder.iconsDirectory }

	func start() {
		guard !started else { return }
		started = true
		ZagLibraryPresentation.shared.start()
		NotificationCenter.default.publisher(for: .zagAppOperationLogDidChange)
			.debounce(for: .milliseconds(250), scheduler: RunLoop.main)
			.sink { [weak self] _ in self?.scheduleRebuild() }
			.store(in: &observations)
		ZagUpdateTransactionManager.shared.$activityHistory
			.dropFirst()
			.sink { [weak self] _ in self?.scheduleRebuild() }
			.store(in: &observations)
		ZagLibraryPresentation.shared.$rows
			.dropFirst()
			.sink { [weak self] _ in self?.scheduleRebuild() }
			.store(in: &observations)
		ZagRPPairingCore.shared.$installedApps
			.dropFirst()
			.removeDuplicates { $0.keys.sorted() == $1.keys.sorted() }
			.sink { [weak self] _ in self?.scheduleRebuild() }
			.store(in: &observations)
		NotificationCenter.default.publisher(for: .NSManagedObjectContextDidSave)
			.debounce(for: .milliseconds(400), scheduler: RunLoop.main)
			.sink { [weak self] _ in self?.scheduleRebuild() }
			.store(in: &observations)
		scheduleRebuild()
	}

	func scheduleRebuild() {
		rebuildTask?.cancel()
		let legacy = ZagUpdateTransactionManager.shared.activityHistory.map {
			ZagActivityLegacyRecord(id: $0.id, updateID: $0.updateID, status: $0.status, detail: $0.detail,
									timestamp: $0.timestamp, appName: $0.appName, iconURL: $0.iconURL,
									sourceIconURL: $0.sourceIconURL)
		}
		let (native, expiries) = Self.signedInputs()
		let installed = Self.installedBundleIDs()
		let directory = Self.iconsDirectory
		let bundle = Bundle.main.bundleIdentifier
		rebuildTask = Task { [weak self] in
			let result = await Task.detached(priority: .utility) { () -> ([ZagAppActivityItem], [ZagActivityAttention], Date?) in
				let log = ZagAppOperationLog.shared.snapshot()
				let manager = FileManager.default
				let inputs = ZagAppActivityTimeline.Inputs(events: log.events, startedAt: log.startedAt, legacy: legacy,
														   native: native, iconsDirectory: directory,
														   zagStoreBundleIdentifier: bundle)
				let items = ZagAppActivityTimeline.items(inputs, fileExists: { manager.fileExists(atPath: $0.path) })
				return (items, ZagActivityAttentionPolicy.items(expiries, now: Date()), log.startedAt)
			}.value
			guard !Task.isCancelled, let self else { return }
			if self.items != result.0 {
				self.items = result.0
				self.revision &+= 1
			}
			if self.attention != result.1 { self.attention = result.1 }
			if self.recordingSince != result.2 { self.recordingSince = result.2 }
			if self.installedNow != installed.ids { self.installedNow = installed.ids }
			if self.installedNowIsLive != installed.live { self.installedNowIsLive = installed.live }
			self.loaded = true
		}
	}

	/// What the timeline shows for the given filters, newest first.
	func visibleItems(state: ZagActivityViewState, query: String, now: Date,
					  calendar: Calendar = .autoupdatingCurrent) -> [ZagAppActivityItem] {
		let filtered = ZagAppActivityTimeline.filtered(items, filter: state.filter, query: query)
		return ZagAppActivityTimeline.restricted(filtered, period: state.period, day: state.day, now: now, calendar: calendar)
	}

	private static func installedBundleIDs() -> (ids: Set<String>, live: Bool) {
		let live = ZagRPPairingCore.shared.installedApps
		if !live.isEmpty { return (Set(live.keys), true) }
		let data = UserDefaults.standard.data(forKey: "zagStore.managedInstalledBundleIDs") ?? Data()
		return ((try? JSONDecoder().decode(Set<String>.self, from: data)) ?? [], false)
	}

	/// What is known about each app being on the device: the device's list
	/// read this session, or else the last list Zag Store confirmed.
	private static func installation(of bundle: String, live: [String: ZagRPPairingCore.InstalledAppInfo],
									 lastKnown: Set<String>) -> ZagActivityExpiryInput.Installation {
		if live[bundle] != nil { return .verified }
		if !live.isEmpty { return .notInstalled }
		return lastKnown.contains(bundle) ? .lastKnown : .notInstalled
	}

	/// Signed apps as the Apps page sees them: Apple Account records from the
	/// native inventory, certificate expiry from the profile receipt or the
	/// certificate. Staged update packages are not installed apps.
	private static func signedInputs() -> ([ZagActivityNativeRecord], [ZagActivityExpiryInput]) {
		let request = Signed.fetchRequest()
		request.sortDescriptors = [NSSortDescriptor(keyPath: \Signed.date, ascending: false)]
		request.fetchLimit = 500
		let signed = (try? Storage.shared.context.fetch(request)) ?? []
		let presentation = ZagLibraryPresentation.shared
		let accounts = ZagAppOperationRecorder.maskedAppleAccounts()
		let live = ZagRPPairingCore.shared.installedApps
		let lastKnownData = UserDefaults.standard.data(forKey: "zagStore.managedInstalledBundleIDs") ?? Data()
		let lastKnown = (try? JSONDecoder().decode(Set<String>.self, from: lastKnownData)) ?? []
		let transactions = ZagUpdateTransactionManager.shared
		var native: [ZagActivityNativeRecord] = []
		var expiries: [ZagActivityExpiryInput] = []
		for app in signed {
			guard let uuid = app.uuid, !transactions.isPendingInstallationSigned(uuid: uuid) else { continue }
			let name = app.name ?? ZagAppLanguage.localized("App")
			let row = presentation.row(for: app)
			var handled = false
			#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
			if let entry = row?.native {
				let record = entry.installation.record
				handled = true
				let account = record.owner.flatMap { accounts[$0.scope.accountID] }
				let verified = entry.pendingInstall == nil && record.expiryVerified == true
				native.append(ZagActivityNativeRecord(
					signedUUID: uuid, appName: entry.name, bundleIdentifier: record.bundleIdentifier,
					signedAt: record.signedAt, lastSuccessfulRefresh: record.lastSuccessfulRefresh,
					lastFailure: record.lastFailure.map { ($0.at, failureText($0.reason), $0.reason.needsUser) },
					account: account, iconFile: row?.nativeIcon?.path, verifiedInstalled: verified, version: entry.version))
				expiries.append(ZagActivityExpiryInput(
					signedUUID: uuid, appName: entry.name, bundleIdentifier: record.bundleIdentifier,
					signedAt: record.signedAt, expiresAt: record.expiresAt, method: .appleAccount, revoked: false,
					artwork: row?.nativeIcon.map { .localFile($0) } ?? .none,
					installation: verified ? installation(of: record.bundleIdentifier, live: live, lastKnown: lastKnown) : .notInstalled))
			}
			#endif
			guard !handled, let bundle = app.identifier else { continue }
			let certificate = Storage.shared.getCertificate(from: app)
			expiries.append(ZagActivityExpiryInput(
				signedUUID: uuid, appName: name, bundleIdentifier: bundle, signedAt: app.date ?? .distantPast,
				expiresAt: row?.receiptExpiry ?? certificate?.expiration, method: .certificate,
				revoked: certificate?.revoked == true,
				artwork: ZagAppOperationRecorder.signedIcon(uuid).map { .localFile(iconsDirectory.appendingPathComponent($0)) } ?? .none,
				installation: installation(of: bundle, live: live, lastKnown: lastKnown)))
		}
		return (native, expiries)
	}

	static func failureText(_ reason: ZagRefreshFailureReason) -> String {
		switch reason {
		case .signedOut: return ZagAppLanguage.localized("The Apple Account is signed out. Sign in again to refresh.")
		case .network: return ZagAppLanguage.localized("The network was unavailable.")
		case .deviceUnreachable: return ZagAppLanguage.localized("This device didn't respond. Check Zag VPN.")
		case .appIDCapacity: return ZagAppLanguage.localized("The Apple Account has reached its App ID limit.")
		case .installSlots: return ZagAppLanguage.localized("The Apple Account has no free app slots on this device.")
		case .signingFailed: return ZagAppLanguage.localized("Signing didn't finish.")
		case .installFailed: return ZagAppLanguage.localized("Installation didn't finish.")
		case .notVerified: return "iOS didn't confirm the new expiry date."
		case .cancelled: return ZagAppLanguage.localized("The refresh was cancelled.")
		case .interrupted: return ZagAppLanguage.localized("Zag Store closed while the refresh was running.")
		case .noOwner: return ZagAppLanguage.localized("This app has no signing account. Sign it again to enable refreshing.")
		case .accountRemoved: return ZagAppLanguage.localized("The Apple Account that signed this app was removed.")
		case .teamUnavailable: return ZagAppLanguage.localized("The account no longer belongs to the team that signed this app.")
		case .manualRecovery: return ZagAppLanguage.localized("This app needs to be signed again.")
		}
	}
}

// MARK: - Account Activity model

@MainActor
final class ZagAccountActivityModel: ObservableObject {
	@Published private(set) var events: [ZagAccountActivityEvent] = []
	@Published private(set) var loaded = false
	/// No Zag Account sign-in exists yet; the guest profile is the scope.
	let scope = ZagAccountActivityScope.guest
	private var observation: AnyCancellable?

	/// Categories that have events, in their natural order.
	var categories: [ZagAccountActivityCategory] {
		let present = Set(events.map(\.category))
		return ZagAccountActivityCategory.allCases.filter(present.contains)
	}

	func start() {
		guard observation == nil else { return }
		reload()
		observation = NotificationCenter.default.publisher(for: .zagAccountActivityDidChange)
			.sink { [weak self] _ in self?.reload() }
	}

	func reload() {
		let scope = scope
		Task {
			let events = await Task.detached(priority: .utility) { ZagAccountActivityStore.standard.events(for: scope) }.value
			if self.events != events { self.events = events }
			self.loaded = true
		}
	}

	func visible(category: ZagAccountActivityCategory?, query: String) -> [ZagAccountActivityEvent] {
		let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
		return events.filter { event in
			(category == nil || event.category == category)
				&& (trimmed.isEmpty || event.title.localizedCaseInsensitiveContains(trimmed)
					|| event.category.title.localizedCaseInsensitiveContains(trimmed))
		}
	}
}
