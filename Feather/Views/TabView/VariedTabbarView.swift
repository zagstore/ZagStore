//
//  VariedTabbarView.swift
//  Zag Store
//
//  Created by samara on 11.04.2025.
//

import SwiftUI
import CoreData
import PhotosUI
import Network
import UIKit

extension Notification.Name {
	static let zagProfileAvatarDidChange = Notification.Name("ZagStore.profileAvatarDidChange")
    static let zagUpdatesSheetVisibilityDidChange = Notification.Name("ZagStore.updatesSheetVisibilityDidChange")
    static let zagLaunchSplashVisibilityDidChange = Notification.Name("ZagStore.launchSplashVisibilityDidChange")
}

enum ZagProfileAvatarStore {
	private static let fileName = "zag-profile-avatar.jpg"
	static var customURL: URL {
		FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
			.appendingPathComponent(fileName)
	}
	static func customImage() -> UIImage? { UIImage(contentsOfFile: customURL.path) }
	static func save(_ data: Data) throws {
		let directory = customURL.deletingLastPathComponent()
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		guard let image = UIImage(data: data),
		      let encoded = image.jpegData(compressionQuality: 0.9) else {
			throw CocoaError(.fileReadCorruptFile)
		}
		try encoded.write(to: customURL, options: .atomic)
		NotificationCenter.default.post(name: .zagProfileAvatarDidChange, object: nil)
		ZagAccountActivityRecorder.record(.avatarChanged, category: .profile)
	}
	static func removeCustomImage() {
		let existed = FileManager.default.fileExists(atPath: customURL.path)
		try? FileManager.default.removeItem(at: customURL)
		NotificationCenter.default.post(name: .zagProfileAvatarDidChange, object: nil)
		if existed { ZagAccountActivityRecorder.record(.avatarRemoved, category: .profile) }
	}
}

enum ZagWideGamutTint {
	static func color(hex: String) -> Color {
		// Treat the theme's RGB hex values as native Display P3 components.
		// Converting through UIColor(Color(hex:)) would first interpret them as sRGB.
		// The default App Store-matched blue uses the same #0090FF
		// components in Display P3. Custom themes retain their selected hex.
		if hex.uppercased() == "#0090FF" {
			return Color(uiColor: UIColor(displayP3Red: 0, green: 144.0 / 255.0, blue: 1, alpha: 1))
		}
		let digits = hex.trimmingCharacters(in: .whitespacesAndNewlines)
			.replacingOccurrences(of: "#", with: "")
		guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
			return Color(hex: hex)
		}
		let red = CGFloat((value >> 16) & 0xFF) / 255
		let green = CGFloat((value >> 8) & 0xFF) / 255
		let blue = CGFloat(value & 0xFF) / 255
		return Color(uiColor: UIColor(displayP3Red: red, green: green, blue: blue, alpha: 1))
	}
}

/// The root needs only inventory changes. Observing the whole pairing core
/// re-evaluated the tab hierarchy for every Gate4 publication; this empty
/// view takes those invalidations instead.
private struct ZagInstalledAppsStateObserver: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@ObservedObject private var pairingCore = ZagRPPairingCore.shared
	let onChange: (ZagRPPairingCore.InstalledAppsState) -> Void

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		Color.clear
			.frame(width: 0, height: 0)
			.accessibilityHidden(true)
			.onChange(of: pairingCore.installedAppsState, perform: onChange)
	}
}

struct VariedTabbarView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.horizontalSizeClass) private var windowSizeClass
	@AppStorage("Feather.userTintColor") private var themeColorHex: String = "#0090FF"
	@AppStorage(ZagWallpaperStore.enabledKey) private var wallpaperEnabled = false
	// The root view only calls these models from handlers; its body never
	// reads them. Observing them re-evaluated the whole tab hierarchy for
	// every repository that finished during a refresh.
	private let sourcesViewModel = SourcesViewModel.shared
	private let updateManager = UpdateManager.shared
	@State private var didStartInitialUpdateRefresh = false
    @State private var linkedTab: TabEnum?

	@FetchRequest(
		entity: AltSource.entity(),
		sortDescriptors: [
			NSSortDescriptor(
				keyPath: \AltSource.name,
				ascending: true
			)
		],
		animation: .snappy
	)
	private var sources: FetchedResults<AltSource>

	init() {}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		Group {
			if #available(iOS 18, *) {
				ExtendedTabbarView()
			} else {
				TabbarView()
			}
		}
        // Keep the real window width. Only the main navigation hierarchy
        // adopts the phone-style size-class policy on iPad, so native tabs
        // stay at the bottom and rows/search use the compact layout rules.
        .environment(\.horizontalSizeClass, UIDevice.current.userInterfaceIdiom == .pad ? .compact : windowSizeClass)
        .sheet(isPresented: Binding(get: { linkedTab != nil }, set: { if !$0 { linkedTab = nil } })) {
            if let tab = linkedTab {
                TabEnum.view(for: tab)
                    .onAppear {
                        if let route = ZagStoreRouter.pendingRoute, route.isTabRoot { ZagStoreRouter.consume(route) }
                    }
                    .safeAreaInset(edge: .top) {
                        HStack {
                            Spacer()
                            Button(ZagAppLanguage.localized("Done")) { linkedTab = nil }
                                .padding()
                        }
                    }
                    .presentationDetents([.large])
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .zagStoreRouteRequested)) { note in
            guard let route = note.object as? ZagStoreRoute else { return }
            openHiddenDestination(route)
        }
        .onAppear {
            if let route = ZagStoreRouter.pendingRoute { openHiddenDestination(route) }
        }
		.onAppear {
            // Migrate only the previous built-in blues; leave custom themes intact.
            let previous = themeColorHex.uppercased()
            if ["#3F8EF7", "#4395F8"].contains(previous) {
                themeColorHex = "#0090FF"
            }
            updateDockTint()
        }
		.onChange(of: themeColorHex) { _ in updateDockTint() }
		.background {
			if wallpaperEnabled {
				Color.clear
			}
		}
		.onAppear {
			// The initial update refresh belongs to the application, not a
			// selected tab's SwiftUI .task lifetime. Tab navigation can cancel
			// .task and leave updates unavailable until Apps is opened.
			guard !didStartInitialUpdateRefresh else { return }
			didStartInitialUpdateRefresh = true
			Task { @MainActor in
				await ZagLaunchGate.shared.waitUntilSplashFinishes()
				// Notification permission is optional. It must never delay
				// catalogue loading or the App Updates popup.
				let refreshStarted = ZagPerformanceMonitor.now()
				await sourcesViewModel.fetchSources(sources, refresh: true)
				ZagPerformanceMonitor.shared.record(.sourcesRefresh, since: refreshStarted)
				ZagPerformanceMonitor.shared.markSourcesCompleted()
				await updateManager.requestBadgePermission()
			}
		}
		.background(ZagInstalledAppsStateObserver { state in
			// An inventory query can complete after the startup refresh has
			// timed out and published Signed fallback. Promote it to the
			// authoritative update snapshot without opening the Apps tab.
			guard case .loaded = state,
				!sourcesViewModel.isRefreshing,
				!updateManager.isRepositoryRefreshInProgress else { return }
			let configuredURLs = Set(
				Storage.shared.getSources().compactMap { $0.sourceURL?.absoluteString }
			)
			let activeSources = sourcesViewModel.sources.filter { source, _ in
				guard let url = source.sourceURL?.absoluteString else { return false }
				return configuredURLs.contains(url)
			}
			let loadedURLs = Set(
				activeSources.keys.compactMap { $0.sourceURL?.absoluteString }
			)
			guard configuredURLs == loadedURLs else { return }
			updateManager.refresh(repositories: Array(activeSources.values))
		})
	}

    private func openHiddenDestination(_ route: ZagStoreRoute) {
        guard let tab = TabEnum(rawValue: route.tab) else { return }
        if ZagDockConfiguration.tabs.contains(tab) {
            linkedTab = nil
        } else if linkedTab == tab, route == .activity {
            // Reuse an already-presented hidden destination without another sheet.
            ZagStoreRouter.consume(route)
        } else {
            linkedTab = tab
        }
    }

	private func updateDockTint() {
		let color = UIColor(ZagWideGamutTint.color(hex: themeColorHex))
		// SwiftUI's native tab bar may override tintColor. Set the selected
		// image AND title appearance explicitly, without tinting page content.
		let appearance = UITabBarAppearance()
		appearance.configureWithDefaultBackground()
		for items in [appearance.stackedLayoutAppearance,
		              appearance.inlineLayoutAppearance,
		              appearance.compactInlineLayoutAppearance] {
			items.selected.iconColor = color
			items.selected.titleTextAttributes = [.foregroundColor: color]
            if #available(iOS 18, *) {
                // Keep the modern native appearance.
            } else {
                items.normal.iconColor = .systemGray
                items.normal.titleTextAttributes = [.foregroundColor: UIColor.systemGray]
            }
		}
		UITabBar.appearance().tintColor = color
		UITabBar.appearance().standardAppearance = appearance
		if #available(iOS 15.0, *) {
			UITabBar.appearance().scrollEdgeAppearance = appearance
		}
		for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
			for window in scene.windows {
				updateTabBars(in: window.rootViewController, color: color, appearance: appearance)
                updateTabBarSubviews(in: window, color: color, appearance: appearance)
			}
		}
	}

    private func updateTabBarSubviews(in view: UIView, color: UIColor, appearance: UITabBarAppearance) {
        if let bar = view as? UITabBar {
            bar.tintColor = color
            bar.standardAppearance = appearance
            bar.scrollEdgeAppearance = appearance
        }
        for child in view.subviews { updateTabBarSubviews(in: child, color: color, appearance: appearance) }
    }

	private func updateTabBars(in controller: UIViewController?, color: UIColor, appearance: UITabBarAppearance) {
		guard let controller else { return }
		if let tabs = controller as? UITabBarController {
			tabs.tabBar.tintColor = color
			tabs.tabBar.standardAppearance = appearance
			if #available(iOS 15.0, *) {
				tabs.tabBar.scrollEdgeAppearance = appearance
			}
		}
		for child in controller.children {
			updateTabBars(in: child, color: color, appearance: appearance)
		}
		if let presented = controller.presentedViewController {
			updateTabBars(in: presented, color: color, appearance: appearance)
		}
	}

}

private struct ZagProfilePressStyle: ButtonStyle {
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.scaleEffect(configuration.isPressed ? 1.075 : 1)
			.brightness(configuration.isPressed ? 0.12 : 0)
			.shadow(color: .white.opacity(configuration.isPressed ? 0.32 : 0),
			        radius: configuration.isPressed ? 6 : 0)
			.animation(.spring(response: 0.32, dampingFraction: 0.53),
			           value: configuration.isPressed)
	}
}

// A separate window-level badge layer avoids Liquid Glass clipping. The
// coordinator owns one badge per window and follows the frontmost visible
// avatar anchor, rather than leaving independent UILabels behind on pushes.
private final class ZagProfileBadgeCoordinator: ObservableObject {
    static let shared = ZagProfileBadgeCoordinator()
    private struct Entry {
        weak var anchor: UIView?
        var count: Int
        var hidden: Bool
    }
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var labels: [ObjectIdentifier: UILabel] = [:]
    private var visibleStates: [ObjectIdentifier: Bool] = [:]
    /// Sheets the badge is hidden behind, by presenter: the avatar's updates
    /// sheet ("updates", which posts no id), Add Source and setup sheets.
    @Published private(set) var badgeHidingSheets = ZagBadgePresentations()
    private var importBannerPresented = false
    /// Setup and onboarding sheets currently in front (see zagSuppressesProfileBadge).
    private var launchSplashVisible = ZagSplashPreferences.isEnabled
    // The avatar can move when iOS inserts a temporary transfer banner.
    // Window-level labels must follow its presentation position, not only
    // SwiftUI layout passes (which may not run during ancestor animation).
    private var trackingLink: CADisplayLink?
    private var stableFrames = 0
    private var lastFrames: [ObjectIdentifier: CGRect] = [:]

    private func ensureTracking() {
        guard trackingLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(trackBadgePosition))
        link.add(to: .main, forMode: .common)
        trackingLink = link
        stableFrames = 0
    }

    @objc private func trackBadgePosition() {
        refresh()
    }

    private init() {
        NotificationCenter.default.addObserver(
            forName: .zagUpdatesSheetVisibilityDidChange, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let id = notification.userInfo?["id"] as? String ?? "updates"
            self.badgeHidingSheets.set(id, presented: notification.userInfo?["presented"] as? Bool == true)
            self.refresh()
        }
        NotificationCenter.default.addObserver(
            forName: Notification.Name("ZagStore.importBannerVisibilityDidChange"), object: nil, queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            self.importBannerPresented = notification.userInfo?["visible"] as? Bool ?? false
            self.refresh()
        }
        NotificationCenter.default.addObserver(
            forName: .zagLaunchSplashVisibilityDidChange, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            self.launchSplashVisible = notification.userInfo?["visible"] as? Bool ?? false
            self.refresh()
        }
    }

    private func setBadgeVisible(_ visible: Bool, for key: ObjectIdentifier, label: UILabel) {
        guard visibleStates[key] != visible else { return }
        visibleStates[key] = visible
        label.isHidden = false
        UIView.animate(withDuration: 0.34, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut]) {
            label.alpha = visible ? 1 : 0
        }
    }

    func update(_ anchor: UIView, count: Int, hidden: Bool) {
        entries[ObjectIdentifier(anchor)] = Entry(anchor: anchor, count: count, hidden: hidden)
        ensureTracking()
        refresh()
    }
    func remove(_ anchor: UIView) {
        entries.removeValue(forKey: ObjectIdentifier(anchor))
        refresh()
    }
    func refresh() {
        entries = entries.filter { $0.value.anchor != nil }
        let windows = Set(entries.values.compactMap { $0.anchor?.window }.map { ObjectIdentifier($0) })
        for (key, label) in labels where !windows.contains(key) {
            label.removeFromSuperview()
            labels.removeValue(forKey: key)
            visibleStates.removeValue(forKey: key)
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                let key = ObjectIdentifier(window)
                let candidates = entries.values.compactMap { entry -> (UIView, Entry, CGRect)? in
                    guard let anchor = entry.anchor, anchor.window === window,
                          !anchor.isHidden, anchor.alpha > 0.01,
                          anchor.bounds.width > 0, anchor.bounds.height > 0 else { return nil }
                    let rect = anchor.convert(anchor.bounds, to: window)
                    guard rect.intersects(window.bounds) else { return nil }
                    return (anchor, entry, rect)
                }
                // Pushed navigation pages can coexist briefly with the source.
                // The rightmost visible anchor wins, and only one badge is drawn.
                guard let chosen = candidates.max(by: { a, b in
                    if abs(a.2.maxX - b.2.maxX) > 1 { return a.2.maxX < b.2.maxX }
                    return a.2.minY > b.2.minY
                }) else {
                    if let label = labels[key] { setBadgeVisible(false, for: key, label: label) }
                    continue
                }
                let label: UILabel
                if let existing = labels[key] {
                    label = existing
                } else {
                    label = UILabel()
                    label.alpha = 0
                    label.textAlignment = .center
                    label.textColor = .white
                    label.font = .systemFont(ofSize: 13, weight: .regular)
                    label.backgroundColor = UIColor(displayP3Red: 1, green: 0.12, blue: 0.16, alpha: 1)
                    label.layer.cornerRadius = 9
                    label.layer.masksToBounds = true
                    label.isUserInteractionEnabled = false
                    window.addSubview(label)
                    labels[key] = label
                }
                let count = chosen.1.count
                label.text = count.description
                setBadgeVisible(count > 0 && !chosen.1.hidden && !badgeHidingSheets.isPresented && !importBannerPresented && !launchSplashVisible, for: key, label: label)
                let width = max(23.5, CGFloat(count.description.count * 8) + 8.5)
                let targetFrame = CGRect(x: chosen.2.maxX - width + 7,
                                         y: chosen.2.minY - 7, width: width, height: 18)
                if label.frame != targetFrame {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    label.frame = targetFrame
                    CATransaction.commit()
                    stableFrames = 0
                }
                lastFrames[key] = targetFrame
                window.bringSubviewToFront(label)
            }
        }
        // Track geometry for a short settling window after each SwiftUI
        // update. No permanent display link runs while the interface is idle.
        if trackingLink != nil {
            stableFrames += 1
            if stableFrames > 24 {
                trackingLink?.invalidate()
                trackingLink = nil
            }
        }
    }
}

private struct ZagProfileBadgeAnchor: UIViewRepresentable {
    let count: Int
    let hidden: Bool
    func makeUIView(context: Context) -> ZagProfileBadgeAnchorView {
        ZagProfileBadgeAnchorView()
    }
    func updateUIView(_ view: ZagProfileBadgeAnchorView, context: Context) {
        view.count = count
        view.hiddenBadge = hidden
        ZagProfileBadgeCoordinator.shared.update(view, count: count, hidden: hidden)
    }
}

private final class ZagProfileBadgeAnchorView: UIView {
    var count = 0
    var hiddenBadge = false
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { ZagProfileBadgeCoordinator.shared.remove(self) }
        else { ZagProfileBadgeCoordinator.shared.update(self, count: count, hidden: hiddenBadge) }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        ZagProfileBadgeCoordinator.shared.refresh()
    }
    deinit { ZagProfileBadgeCoordinator.shared.remove(self) }
}

private struct ZagCircularToolbarBorder: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@ViewBuilder
	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if #available(iOS 17.0, *) {
			content.buttonBorderShape(.circle)
		} else {
			content
		}
	}
}

struct ZagProfileToolbarButton: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@ObservedObject private var badge = ZagProfileBadgeCoordinator.shared
	@StateObject private var updateManager = UpdateManager.shared
	@State private var isAccountPresenting = false
	@State private var avatarRevision = UUID()
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		Button {
			withAnimation(.easeInOut(duration: 0.24)) { isAccountPresenting = true }
		} label: {
			ZagGlobalProfileAvatar(revision: avatarRevision)
				.frame(width: 40, height: 40)
				.background {
                    if #available(iOS 17.0, *) {
                        ZagProfileBadgeAnchor(
                            count: updateManager.updateCount,
                            hidden: isAccountPresenting
                        )
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if #available(iOS 17.0, *) {
                        EmptyView()
                    } else if updateManager.updateCount > 0,
                              !isAccountPresenting, !badge.badgeHidingSheets.isPresented {
                        Text(updateManager.updateCount.description)
                            .font(.system(size: 12))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 20, minHeight: 18)
                            .background(Color.red, in: Capsule())
                            .offset(x: 5, y: -4)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
		}
		.buttonStyle(ZagProfilePressStyle())
		.animation(.easeInOut(duration: 0.34), value: badge.badgeHidingSheets.isPresented)
		.zagHidesProfileBadge(while: isAccountPresenting)
		.modifier(ZagCircularToolbarBorder())
		.tint(.primary)
		.contentShape(Circle())
		.accessibilityLabel(ZagAppLanguage.localized("Account and App Updates"))
		.onReceive(NotificationCenter.default.publisher(for: .zagProfileAvatarDidChange)) { _ in
			avatarRevision = UUID()
		}
        .sheet(isPresented: $isAccountPresenting) {
            // Activity, like Devices, opens inside the popup's own stack;
            // the main tab behind it never changes.
            ZagAccountPopup(onClose: { isAccountPresenting = false })
        }
	}
}

struct ZagGlobalProfileAvatar: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    let revision: UUID
    var animatedBorder: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var borderRotation = false

    private let borderSpectrum: [Color] = [
        Color(red: 0.00, green: 0.86, blue: 1.00),
        Color(red: 0.05, green: 0.37, blue: 1.00),
        Color(red: 0.42, green: 0.18, blue: 1.00),
        Color(red: 0.95, green: 0.16, blue: 0.89),
        Color(red: 0.00, green: 0.86, blue: 1.00)
    ]

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        Group {
            if let image = ZagProfileAvatarStore.customImage() {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image("ZagProfileDark")
                    .resizable().scaledToFill()
            }
        }
        .id(revision)
        .clipShape(Circle())
        .overlay {
            if animatedBorder {
                Circle().strokeBorder(
                    AngularGradient(colors: borderSpectrum, center: .center,
                                    angle: .degrees(borderRotation ? 360 : 0)),
                    lineWidth: 1.1
                )
            }
        }
        .onAppear {
            guard animatedBorder && !reduceMotion else { return }
            withAnimation(.linear(duration: 5).repeatForever(autoreverses: false)) {
                borderRotation = true
            }
        }
    }
}

struct ZagAccountPopup: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision)
    private var zagRuntimeTranslationRevision
    let onClose: () -> Void
    @ObservedObject private var updateManager = UpdateManager.shared
    @ObservedObject private var storeUpdateAvailability = ZagSelfUpdateAvailability.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("Feather.userTintColor") private var themeColorHex: String = "#0090FF"
    @State private var avatarRevision = UUID()
    @State private var accountPath = NavigationPath()

    private enum AccountDestination: Hashable {
        case profile, updates, vpn, certificates, installation, notifications, devices, activity, selfUpdate, settings
    }

    private var themeTint: Color { Color(hex: themeColorHex) }

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagRuntimeTranslationRevision
        NavigationStack(path: $accountPath) {
            Form {
                Section {
                    NavigationLink(value: AccountDestination.profile) {
                        HStack(spacing: 8) {
                            ZagGlobalProfileAvatar(revision: avatarRevision)
                                .frame(width: 54, height: 54)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: ZagAppLanguage.localized("Guest User"))
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(verbatim: ZagAppLanguage.localized("Account info and settings"))
                                    .font(.system(size: 15))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 0)
                    }
                    HStack(spacing: 8) {
                        Image(uiImage: ZagSourcesTabIcon.image)
                            .resizable()
                            .renderingMode(.template)
                            .interpolation(.high)
                            .scaledToFit()
                            .foregroundStyle(themeTint)
                            .frame(width: 14, height: 14)
                            .frame(width: 30, height: 30)
                            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                            .frame(width: 54)
                        Text(verbatim: ZagAppLanguage.localized("Account Type"))
                        Spacer()
                        Text(verbatim: ZagAppLanguage.localized("Guest"))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Section {
                    NavigationLink(value: AccountDestination.updates) {
                        HStack {
                            Text(verbatim: ZagAppLanguage.localized("App Updates"))
                            Spacer()
                            if updateManager.updateCount > 0 {
                                Text(updateManager.updateCount.description)
                                    .font(.system(size: 20, weight: .regular))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5.75)
                                    .frame(minWidth: 27.5, minHeight: 26)
                                    .background(Color(red: 1, green: 66.0 / 255.0, blue: 68.0 / 255.0), in: Capsule())
                            }
                        }
                    }
                    // The same Zag VPN page and controller as Settings, in
                    // either Zag VPN or external tunnel mode.
                    NavigationLink(value: AccountDestination.vpn) {
                        Text(verbatim: ZagAppLanguage.localized("Zag VPN"))
                    }
                    NavigationLink(value: AccountDestination.installation) {
                        Text(verbatim: ZagAppLanguage.localized("Installation"))
                    }
                    NavigationLink(value: AccountDestination.certificates) {
                        Text(verbatim: ZagAppLanguage.localized("Certificates"))
                    }
                    NavigationLink(value: AccountDestination.devices) {
                        Text(verbatim: ZagAppLanguage.localized("Devices"))
                    }
                    NavigationLink(value: AccountDestination.activity) {
                        Text(verbatim: ZagAppLanguage.localized("Activity"))
                    }
                    NavigationLink(value: AccountDestination.notifications) {
                        Text(verbatim: ZagAppLanguage.localized("Notifications"))
                    }
                }
                Section {
                    NavigationLink(value: AccountDestination.selfUpdate) {
                        HStack(spacing: 10) {
                            ZagSelfUpdateRotatingIcon(isAnimating: storeUpdateAvailability.availableRelease != nil)
                                .frame(width: 28, height: 28)
                                .foregroundStyle(themeTint)
                            Text(verbatim: ZagAppLanguage.localized("Zag Store Update")).foregroundStyle(themeTint)
                            Spacer(minLength: 8)
                            if storeUpdateAvailability.availableRelease != nil {
                                ZagSelfUpdateSpectrumDot(diameter: 10)
                            }
                        }
                    }
                    NavigationLink(value: AccountDestination.settings) {
                        HStack(spacing: 10) {
                            Image(systemName: "gear")
                                .frame(width: 28, height: 28)
                                .foregroundStyle(themeTint)
                            Text(verbatim: ZagAppLanguage.localized("Zag Store Settings")).foregroundStyle(themeTint)
                        }
                    }
                }
            }
            .navigationTitle("")
            .toolbar {
                if #available(iOS 26.0, *) {
                    ToolbarItem(placement: .topBarLeading) {
                        ZagAccountToolbarHeading()
                    }
                    .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .topBarLeading) {
                        ZagAccountToolbarHeading()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(ZagAppLanguage.localized("Close"))
                }
            }
            .navigationDestination(
                for: ZagSettingsDestination.self
            ) { destination in
                destination.screen
            }
            .navigationDestination(
                for: ZagSelfUpdateDestination.self
            ) { destination in
                destination.screen
            }
            .navigationDestination(for: AccountDestination.self) { destination in
                Group {
                    switch destination {
                    case .profile: ZagAccountAvatarEditor()
                    case .updates: ZagUpdatesPopup(updates: updateManager.updates, embeddedInAccountNavigation: true)
                    case .certificates: CertificatesView()
                    case .vpn: ZagVPNView()
                    case .installation: InstallationView()
                    case .notifications: ZagAccountNotificationsView()
                    case .devices: ZagDevicesPage().tint(themeTint)
                    // The same screen and model as the Activity page, pushed
                    // here; it shows no Avatar inside the popup.
                    case .activity: ZagActivityScreen().tint(themeTint)
                    case .selfUpdate: ZagSelfUpdateStatusView()
                    case .settings:
                        SettingsView(
                            embeddedInAccountNavigation: true,
                            onAccountBack: {
                                if !accountPath.isEmpty { accountPath.removeLast() }
                            },
                            onAccountNavigate: { destination in
                                accountPath.append(destination)
                            }
                        )
                        .navigationBarBackButtonHidden(true)
                    }
                }
                .toolbar {
                    // Settings and Certificates keep their own; Zag VPN puts
                    // the X after its own trailing tools.
                    if destination != .settings && destination != .certificates && destination != .vpn {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: onClose) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 16, weight: .semibold))
                            }
                            .accessibilityLabel(ZagAppLanguage.localized("Close"))
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .toggleStyle(ZagThemeTintToggleStyle())
        .environment(\.zagInsideAccountPopup, true)
        .environment(\.zagAccountClose, onClose)
        .onReceive(NotificationCenter.default.publisher(for: .zagProfileAvatarDidChange)) { _ in
            avatarRevision = UUID()
        }
    }
}

private struct ZagAccountToolbarHeading: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        HStack(spacing: 9) {
            Image("ZagAccountIconDark")
                .resizable()
                .scaledToFill()
                .frame(width: 27, height: 27)
                .clipShape(Circle())
            Text(verbatim: ZagAppLanguage.localized("Zag Account"))
                .font(.headline)
                .fixedSize(horizontal: true, vertical: false)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
    }
}

private struct ZagAccountNotificationsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @AppStorage(UpdateManager.updateNotificationsEnabledKey) private var updateNotificationsEnabled = false

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        Form {
            Section {
                Toggle(ZagAppLanguage.localized("Update Notifications"), isOn: $updateNotificationsEnabled)
                    .onChange(of: updateNotificationsEnabled) { enabled in
                        guard enabled else { return }
                        Task {
                            let granted = await UpdateManager.shared.requestUpdateNotificationPermission()
                            if !granted {
                                await MainActor.run { updateNotificationsEnabled = false }
                            }
                        }
                    }
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("Get notified when Zag Store discovers new app versions."))
            }
        }
        .navigationTitle(ZagAppLanguage.localized("Notifications"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ZagAccountAvatarEditor: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @State private var selection: PhotosPickerItem?
    @State private var revision = UUID()
    @AppStorage("Feather.userTintColor") private var themeColorHex: String = "#0090FF"

    private var themeTint: Color { Color(hex: themeColorHex) }

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        Form {
            Section {
                HStack {
                    Spacer()
                    ZagGlobalProfileAvatar(revision: revision)
                        .frame(width: 112, height: 112)
                    Spacer()
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } header: {
                Text(verbatim: ZagAppLanguage.localized("Profile Avatar"))
            }

            // Keep the avatar preview outside the grouped actions so the
            // actions receive their native rounded top corners, without a
            // divider between the preview and the first button.
            Section {
                PhotosPicker(selection: $selection, matching: .images) {
                    Label {
                        Text(verbatim: ZagAppLanguage.localized("Choose Profile Avatar"))
                    } icon: {
                        Image(systemName: "photo").foregroundStyle(themeTint)
                    }
                }
                .onChange(of: selection) { item in
                    guard let item else { return }
                    Task {
                        if let data = try? await item.loadTransferable(type: Data.self) {
                            try? ZagProfileAvatarStore.save(data)
                            await MainActor.run {
                                revision = UUID()
                                selection = nil
                            }
                        }
                    }
                }
                if ZagProfileAvatarStore.customImage() != nil {
                    Button(role: .destructive) {
                        ZagProfileAvatarStore.removeCustomImage()
                        revision = UUID()
                    } label: {
                        Label {
                            Text(verbatim: ZagAppLanguage.localized("Use Default Avatar"))
                        } icon: {
                            Image(systemName: "arrow.counterclockwise").foregroundStyle(themeTint)
                        }
                    }
                }
            }
        }
        .navigationTitle(ZagAppLanguage.localized("Account Info"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(verbatim: ZagAppLanguage.localized("Account Info"))
                    .font(.headline)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .zagProfileAvatarDidChange)) { _ in
            revision = UUID()
        }
    }
}


struct ZagLocalVPNToolbarStatus: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @StateObject private var monitor = ZagLocalVPNMonitor.shared
    @ObservedObject private var vpn = ZagVPNController.shared
    @ObservedObject private var operations = ZagDeviceOperationCoordinator.shared
    @AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showDetails = false

    private var badge: ZagLocalVPNBadge {
        ZagLocalVPNBadge.make(
            model: monitor.model,
            wifiConnected: monitor.physicalNetworks.contains("Wi-Fi"),
            connectsAutomatically: vpn.connectsAutomatically,
            operationRunning: operations.stage != .idle
        )
    }

    private var presentation: ZagVPNPresentation { .dashboard(vpn: vpn, link: monitor) }
    private var external: Bool { ZagVPNPresentation.displaysExternalVPN(vpn) }
    private var provider: String { external ? ZagAppLanguage.localized("External VPN") : ZagAppLanguage.localized("Zag VPN") }
    private var tint: Color { Color(hex: themeColorHex) }

    // The text reports device readiness, independently of the globe's
    // provider/tunnel artwork. Restore the original Display P3 status palette.
    private static let green = Color(uiColor: UIColor(displayP3Red: 0, green: 1, blue: 0.22, alpha: 1))

    private var statusColor: Color {
        switch badge {
        case .checking, .unknown, .standby: return .secondary
        case .attention, .cellularBlocked: return .orange
        case .failed: return .red
        case .reachable, .working: return Self.green
        }
    }

    private var outlineColor: Color {
        switch presentation.visual {
        case .connected: return tint
        case .limited: return .orange
        case .disconnected: return .secondary
        }
    }

    private var accessibilityText: String {
        switch badge {
        case .checking: return ZagAppLanguage.localized("Checking device services")
        case .unknown: return ZagAppLanguage.localized("Connection status unknown")
        case .standby: return ZagAppLanguage.localized("Connects automatically when needed")
        case .attention: return ZagAppLanguage.localized("Connected, device services unavailable")
        case .cellularBlocked: return ZagAppLanguage.localized("Device services refused over Mobile Data")
        case .failed: return ZagAppLanguage.localized("Not connected or device connection failed")
        case .reachable: return ZagAppLanguage.localized("Device services reachable")
        case .working: return ZagAppLanguage.localized("Device operation in progress")
        }
    }

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        Button {
            withAnimation(.easeInOut(duration: 0.24)) { showDetails = true }
        } label: {
            HStack(spacing: 1) {
                ZagVPNGlobe(visual: presentation.visual, tint: tint, size: 34, compact: true)
                Text(verbatim: external ? ZagAppLanguage.localized("VPN") : ZagAppLanguage.localized("ZAG"))
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(0.35)
                    .foregroundStyle(statusColor)
                    .fixedSize()
            }
            .padding(.leading, 2)
            .padding(.trailing, 8)
            .frame(height: 36)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(outlineColor.opacity(0.18), lineWidth: 0.75)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: presentation.visual)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(provider)
        .accessibilityValue("\(presentation.title). \(accessibilityText)")
        .accessibilityHint(ZagAppLanguage.localized("Shows VPN status and diagnostics"))
        .popover(isPresented: $showDetails, arrowEdge: .top) {
            ZagLocalVPNDetailsView()
                .presentationCompactAdaptation(.popover)
        }
        .onAppear { monitor.startIfNeeded() }
    }
}

private struct ZagLocalVPNDetailsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @ObservedObject private var monitor = ZagLocalVPNMonitor.shared
    @ObservedObject private var vpn = ZagVPNController.shared
    @State private var showDashboard = false

    private var model: ZagDeviceLinkModel { monitor.model }

    private var tunnelText: (String, Color) {
        switch model.tunnel {
        case .unknown: return ("Unknown", .secondary)
        case .interfaceDetected: return ("Detected, no answer", .secondary)
        case .operational: return ("Connected", .green)
        case .disconnected: return ("Not connected", .secondary)
        }
    }

    private var serviceText: (String, Color) {
        if model.checking, model.service == .notChecked { return ("Checking…", .secondary) }
        switch model.service {
        case .notChecked: return ("Not checked", .secondary)
        case .reachable: return ("Reachable", .green)
        case .unreachable(let failure, _): return (failure.summary, .orange)
        case .noResponse: return ("No response", .secondary)
        }
    }

    private var pairingText: (String, Color) {
        // No active transport means no current pairing check. Preserve the
        // saved record and last successful check; don't imply it's invalid.
        if model.tunnel == .disconnected { return ("Not checked", .secondary) }
        switch model.pairing {
        case .notChecked: return ("Not checked", .secondary)
        case .verified: return ("Verified", .green)
        case .failed: return ("Failed", .orange)
        case .awaitingRevalidation: return ("Earlier success; recheck", .secondary)
        }
    }

    private var guidance: String? {
        if case .unreachable(.refused, _) = model.service, !monitor.physicalNetworks.contains("Wi-Fi") {
            return ZagDeviceOperationError.cellularBlocked.localizedDescription
        }
        if model.tunnel != .disconnected,
           case .failed(let kind, _) = model.pairing, model.indicator == .warning {
            return ZagRPPairingFailure.explanation(kind)
        }
        switch model.service {
        case .noResponse:
            return model.tunnel == .disconnected
                ? (vpn.connectsAutomatically
                    ? "Zag VPN is disconnected. It connects by itself for installs, updates and removals."
                    : (vpn.usesExternalTunnel
                        ? "No local tunnel is connected. Turn on your local tunnel app."
                        : "No local tunnel is connected. Open Zag VPN and connect."))
                : "Nothing answered through the tunnel. Reconnect Zag VPN and refresh."
        case .unreachable:
            return "The tunnel works, but the \(ZagDeviceWording.noun) did not accept the RemotePairing connection. Run the RPPairing health check for details."
        default:
            return nil
        }
    }

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(ZagAppLanguage.localized("Zag VPN"), systemImage: "network")
                    .font(.headline)
                Spacer()
                Button {
                    monitor.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.checking)
                .accessibilityLabel(ZagAppLanguage.localized("Refresh Zag VPN status"))
            }
            Divider()
            LabeledContent(ZagAppLanguage.localized("Zag VPN")) {
                Text(verbatim: ZagAppLanguage.localized(vpn.statusTitle)).foregroundStyle(vpn.isConnected ? .green : .secondary)
            }
            LabeledContent(ZagAppLanguage.localized("Tunnel")) {
                Text(tunnelText.0).foregroundStyle(tunnelText.1)
            }
            LabeledContent(ZagAppLanguage.localized("Device service")) {
                Text(serviceText.0)
                    .foregroundStyle(serviceText.1)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent(ZagAppLanguage.localized("RPPairing")) {
                Text(pairingText.0).foregroundStyle(pairingText.1)
            }
            LabeledContent(ZagAppLanguage.localized("Last check")) {
                if let date = monitor.lastSuccess {
                    Text(date, style: .time)
                } else {
                    Text(verbatim: ZagAppLanguage.localized("None")).foregroundStyle(.secondary)
                }
            }
            LabeledContent(ZagAppLanguage.localized("Response time")) {
                if let milliseconds = model.lastResponseMilliseconds {
                    Text(verbatim: ZagAppLanguage.template("{0} ms", arguments: [ZagAppLanguage.argument(milliseconds)]))
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
            if let guidance {
                Text(guidance)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: ZagAppLanguage.template("Checks that the {0} accepts the RemotePairing connection through Zag VPN. RPPairing shows the latest health check or installation.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                withAnimation(.easeInOut(duration: 0.24)) { showDashboard = true }
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "globe").accessibilityHidden(true)
                    Text(verbatim: ZagAppLanguage.localized("Open"))
                }
                    .font(.system(.headline).weight(.bold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(18)
        .frame(width: 300)
        .zagHidesProfileBadge(while: showDashboard)
        .sheet(isPresented: $showDashboard) {
            NavigationStack { ZagVPNView() }
        }
    }
}

private struct ZagSelfUpdateRotatingIcon: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    let isAnimating: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        TimelineView(.animation(minimumInterval: 1.0 / 120.0, paused: !isAnimating || reduceMotion)) { context in
            let angle = isAnimating && !reduceMotion
                ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.0) * 120.0
                : 0.0
            Image(systemName: "arrow.triangle.2.circlepath")
                .rotationEffect(.degrees(angle))
        }
        .accessibilityHidden(true)
    }
}
