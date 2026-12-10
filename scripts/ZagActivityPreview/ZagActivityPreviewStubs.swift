import SwiftUI
import Combine

// Stand-ins for what Activity reads from the rest of the app, with the same
// surface. The Activity views themselves are compiled from the real sources.

// MARK: Model (the app's model reads Core Data and the signing stack)

@MainActor
final class ZagAppActivityModel: ObservableObject {
	static let shared = ZagAppActivityModel()
	@Published var items: [ZagAppActivityItem] = []
	@Published var attention: [ZagActivityAttention] = []
	@Published var loaded = true
	@Published var installedNow: Set<String> = []
	@Published var installedNowIsLive = true
	@Published var recordingSince: Date?
	@Published var revision = 0

	func start() {}
	func scheduleRebuild() {}

	/// As in the app.
	func visibleItems(state: ZagActivityViewState, query: String, now: Date,
					  calendar: Calendar = .autoupdatingCurrent) -> [ZagAppActivityItem] {
		let filtered = ZagAppActivityTimeline.filtered(items, filter: state.filter, query: query)
		return ZagAppActivityTimeline.restricted(filtered, period: state.period, day: state.day, now: now, calendar: calendar)
	}
}

final class ZagRPPairingCore: ObservableObject {
	enum InstalledAppsState { case idle, refreshing }
	static let shared = ZagRPPairingCore()
	var pairingFileExists = true
	@Published var installedAppsState = InstalledAppsState.idle
	func refreshInstalledApps(joinExisting: Bool = false, completion: ((Result<Set<String>, Error>) -> Void)? = nil) throws {}
}

@MainActor
final class ZagUpdateTransactionManager: ObservableObject {
	enum Stage: Equatable { case downloading, importing, signing, readyToInstall, installing, failed(String) }
	static let shared = ZagUpdateTransactionManager()
	@Published var stages: [String: Stage] = [:]
	func isRetryable(_ update: UpdateManager.AvailableUpdate) -> Bool { false }
	func stage(for update: UpdateManager.AvailableUpdate) -> Stage? { stages[update.id] }
	func prepareAsync(_ update: UpdateManager.AvailableUpdate) async throws -> String { "" }
	func installPreparedUpdate(signedUUID: String) async throws -> Bool { true }
}

@MainActor
final class UpdateManager: ObservableObject {
	struct App { var iconURL: URL?; var currentName: String }
	struct AvailableUpdate { var id: String; var app: App }
	static let shared = UpdateManager()
	@Published var updates: [AvailableUpdate] = []
}

final class ZagLogger {
	static let shared = ZagLogger()
	func warning(_ category: String, _ message: String) {}
	func info(_ category: String, _ message: String) {}
}

// MARK: Environment (defined in SettingsView in the app)

private struct ZagInsideAccountPopupKey: EnvironmentKey { static let defaultValue = false }
private struct ZagAccountCloseKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }

extension EnvironmentValues {
	var zagInsideAccountPopup: Bool {
		get { self[ZagInsideAccountPopupKey.self] }
		set { self[ZagInsideAccountPopupKey.self] = newValue }
	}
	var zagAccountClose: (() -> Void)? {
		get { self[ZagAccountCloseKey.self] }
		set { self[ZagAccountCloseKey.self] = newValue }
	}
}

extension Notification.Name {
	static let zagProfileAvatarDidChange = Notification.Name("ZagStore.profileAvatarDidChange")
}

// MARK: Chrome around Activity (replicas of the app's toolbar pieces)

/// The app's LOCAL VPN status, drawn as it is in the toolbar (44 x 39).
struct ZagLocalVPNToolbarStatus: View {
	var body: some View {
		VStack(spacing: 0) {
			Text("LOCAL").font(.system(size: 8, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
			Text("VPN").font(.system(size: 13.34, weight: .bold, design: .rounded)).foregroundStyle(.primary)
			Text("ON").font(.system(size: 9, weight: .bold, design: .rounded))
				.foregroundStyle(Color(uiColor: UIColor(displayP3Red: 0, green: 1, blue: 0.22, alpha: 1)))
		}
		.frame(width: 44, height: 39)
	}
}

struct ZagGlobalProfileAvatar: View {
	let revision: UUID
	var animatedBorder = false
	var body: some View {
		Circle()
			.fill(LinearGradient(colors: [Color(white: 0.32), Color(white: 0.14)], startPoint: .top, endPoint: .bottom))
			.overlay { Image(systemName: "person.fill").resizable().scaledToFit().padding(10).foregroundStyle(.white.opacity(0.85)) }
			.overlay { if animatedBorder { Circle().strokeBorder(AngularGradient(colors: [.cyan, .blue, .purple, .pink, .cyan], center: .center), lineWidth: 1.1) } }
	}
}

/// The app's Avatar button: a 40 pt avatar.
struct ZagProfileToolbarButton: View {
	var body: some View {
		Button {} label: { ZagGlobalProfileAvatar(revision: UUID()).frame(width: 40, height: 40) }
			.accessibilityLabel("Account and App Updates")
	}
}

struct ZagAccountPopup: View {
	let onClose: () -> Void
	var body: some View { Text("Account") }
}

struct ZagNativeSearchMicInstaller: View {
	let isAvailable: Bool
	let action: () -> Void
	let prompt: String
	let activePrompt: String
	var body: some View { EmptyView() }
}

struct ZagRepositorySearchFocusModifier: ViewModifier {
	var isFocused: FocusState<Bool>.Binding
	func body(content: Content) -> some View { content.focused(isFocused) }
}

extension View {
	/// No wallpaper chosen: the page's plain surface.
	func zagWallpaperSurface() -> some View {
		background(Color(uiColor: .systemBackground).ignoresSafeArea())
	}
}
