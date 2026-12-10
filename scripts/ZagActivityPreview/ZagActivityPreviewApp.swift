import SwiftUI
import UIKit

// A preview harness for Activity, which can't run in the full app on a
// simulator (IDevice.xcframework has no simulator slice). The Activity views
// are the real sources; the history is built by the real timeline from
// operation-log events and earlier-format records, exactly as on a device.
//
// ZAG_PREVIEW_SCENE chooses what is shown: page, page-375, page-320, popup,
// account, empty, insights, insights-account, detail; and for the Sources
// page's Your Sources card: sources, sources-one, sources-loading,
// sources-live (counts change every 1.5 seconds), sources-320.
// ZAG_PREVIEW_TAP activates the control with that accessibility label every
// 1.6 seconds, as VoiceOver would, to record a section collapsing.

@main
struct ZagActivityPreviewApp: App {
	private let scene = ProcessInfo.processInfo.environment["ZAG_PREVIEW_SCENE"] ?? "page"

	init() {
		ZagActivityPreviewData.install(empty: scene == "empty")
		UserDefaults.standard.set(scene == "account" ? "account" : "app", forKey: "ZagStore.activity.scope")
		for day in ["today", "yesterday", "earlier"] {
			UserDefaults.standard.set(false, forKey: "ZagStore.activity.collapsed.\(day)")
		}
	}

	var body: some Scene {
		WindowGroup {
			content
				.onAppear {
					Self.scrollIfAsked()
					Self.tapIfAsked()
				}
		}
	}

	/// ZAG_PREVIEW_OFFSET scrolls the page down by that many points, to see
	/// what's below the first screen.
	private static func scrollIfAsked() {
		guard let offset = ProcessInfo.processInfo.environment["ZAG_PREVIEW_OFFSET"].flatMap(Double.init) else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
			let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
			func scrollViews(_ view: UIView) -> [UIScrollView] {
				((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
			}
			guard let scroll = windows.flatMap({ scrollViews($0) })
				.filter({ $0.contentSize.height > $0.bounds.height })
				.max(by: { $0.contentSize.height < $1.contentSize.height }) else { return }
			let maximum = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
			scroll.setContentOffset(CGPoint(x: 0, y: min(CGFloat(offset), maximum) - scroll.adjustedContentInset.top), animated: false)
		}
	}

	/// Activates a control through accessibility, repeatedly: the real
	/// button's own action, as VoiceOver's double tap runs it.
	private static func tapIfAsked() {
		guard let label = ProcessInfo.processInfo.environment["ZAG_PREVIEW_TAP"], !label.isEmpty else { return }
		// SwiftUI builds its accessibility tree only for assistive
		// technology or automation; turn automation on, as XCTest does.
		if let handle = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
		   let symbol = dlsym(handle, "_AXSSetAutomationEnabled") {
			typealias SetEnabled = @convention(c) (Bool) -> Void
			unsafeBitCast(symbol, to: SetEnabled.self)(true)
		}
		func find(_ element: NSObject) -> NSObject? {
			if element.accessibilityLabel == label { return element }
			let children: [NSObject] = (element.accessibilityElements as? [NSObject])
				?? ((element as? UIView)?.subviews ?? [])
			for child in children { if let found = find(child) { return found } }
			if let view = element as? UIView, element.accessibilityElements != nil {
				for child in view.subviews { if let found = find(child) { return found } }
			}
			return nil
		}
		Timer.scheduledTimer(withTimeInterval: 1.6, repeats: true) { _ in
			let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
			for window in windows {
				if let target = find(window) {
					_ = target.accessibilityActivate()
					return
				}
			}
		}
	}

	@ViewBuilder
	private var content: some View {
			switch scene {
			case "page-375": narrow(375)
			case "page-320": narrow(320)
			case "popup": ZagActivityPreviewPopup()
			case "collapse": ZagActivityPreviewCollapse()
			case "insights", "insights-account":
				ZagActivityInsightsView(scope: scene == "insights" ? .app : .account, appModel: .shared,
										accountModel: ZagActivityPreviewData.accountModel()) { _, _ in }
			case "sources": ZagSourcesPreviewPage(mode: .many)
			case "sources-one": ZagSourcesPreviewPage(mode: .one)
			case "sources-loading": ZagSourcesPreviewPage(mode: .loading)
			case "sources-live": ZagSourcesPreviewPage(mode: .live)
			case "sources-uneven": ZagSourcesPreviewPage(mode: .uneven)
			case "sources-uneven-320":
				ZStack {
					Color.black.ignoresSafeArea()
					ZagSourcesPreviewPage(mode: .uneven).frame(width: 320).clipped()
				}
			case "sources-320":
				ZStack {
					Color.black.ignoresSafeArea()
					ZagSourcesPreviewPage(mode: .many).frame(width: 320).clipped()
				}
			case "detail":
				NavigationStack {
					ZagActivityDetailRoute(route: ZagActivityItemRoute(id: ZagAppActivityModel.shared.items.first { $0.outcome == .updated }?.id ?? ""),
										   model: .shared)
				}
			default: ZagActivityPage()
			}
	}

	/// A narrower window inside a wider simulator: iPhone 8 / SE widths.
	private func narrow(_ width: CGFloat) -> some View {
		ZStack {
			Color.black.ignoresSafeArea()
			ZagActivityPage()
				.frame(width: width)
				.clipped()
		}
	}
}

/// The timeline with Today collapsing and expanding every 1.6 seconds, as
/// its header's button does it, for recording the animation.
private struct ZagActivityPreviewCollapse: View {
	@StateObject private var collapse = ZagActivityCollapse()
	@State private var state = ZagActivityViewState()

	var body: some View {
		NavigationStack {
			ScrollView {
				ZagAppActivityContent(model: .shared, collapse: collapse, state: $state, query: "")
					.padding(.horizontal, 16)
			}
			.background(Color(uiColor: .systemGroupedBackground))
		}
		.onAppear {
			withAnimation(nil) { collapse.setAll(false) }
			Timer.scheduledTimer(withTimeInterval: 1.6, repeats: true) { _ in
				withAnimation(ZagActivityCollapse.animation) { collapse.toggle(.today) }
			}
		}
	}
}

/// The Avatar popup's shape: a sheet with its own stack, Activity pushed on
/// it, the popup's close button beside Activity's tools.
private struct ZagActivityPreviewPopup: View {
	@State private var path: [Int] = [1]

	var body: some View {
		Color(uiColor: .systemBackground)
			.ignoresSafeArea()
			.sheet(isPresented: .constant(true)) {
				NavigationStack(path: $path) {
					List { Text("Zag Account") }
						.navigationDestination(for: Int.self) { _ in
							ZagActivityScreen()
								.toolbar {
									// As the Avatar popup draws its close button.
									ToolbarItem(placement: .topBarTrailing) {
										Button {} label: { Image(systemName: "xmark") }
											.accessibilityLabel("Close")
									}
								}
						}
				}
				.environment(\.zagInsideAccountPopup, true)
			}
	}
}

// MARK: - Data

enum ZagActivityPreviewData {
	static let icons = FileManager.default.temporaryDirectory.appendingPathComponent("ZagPreviewIcons", isDirectory: true)
	static let remote = FileManager.default.temporaryDirectory.appendingPathComponent("ZagPreviewRemote", isDirectory: true)

	@MainActor
	static func install(empty: Bool) {
		try? FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
		try? FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
		let store = ZagAccountActivityStore.standard
		try? FileManager.default.removeItem(at: store.url(for: .guest))
		let model = ZagAppActivityModel.shared
		guard !empty else {
			model.loaded = true
			return
		}
		let now = Date()
		let calendar = Calendar.autoupdatingCurrent
		func at(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Date {
			let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now))!
			return min(calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!, now.addingTimeInterval(-60))
		}
		let apps: [(String, String, String, UIColor, UIColor)] = [
			("weather", "Pixel Weather", "cloud.sun.fill", .systemBlue, .systemCyan),
			("notes", "Lumen Notes", "note.text", .systemYellow, .systemOrange),
			("orbit", "Orbit", "circle.hexagongrid.fill", .systemIndigo, .systemPurple),
			("arcade", "Retro Arcade", "gamecontroller.fill", .systemPink, .systemRed),
			("chess", "Chess Club", "checkerboard.rectangle", .darkGray, .black),
			("tide", "Tide", "water.waves", .systemTeal, .systemBlue),
			("atlas", "Atlas Maps", "map.fill", .systemGreen, .systemMint),
			("reader", "Reader", "book.fill", .systemBrown, .systemOrange),
			("camera", "Halide Lite", "camera.aperture", .systemGray, .black),
			("music", "Waveform", "waveform", .systemPurple, .systemPink),
			("timer", "Focus Timer", "timer", .systemOrange, .systemRed),
		]
		for app in apps { icon(app.2, app.3, app.4, to: icons.appendingPathComponent(app.0 + ".png")) }
		icon("z.square.fill", .systemBlue, .systemIndigo, to: remote.appendingPathComponent("zagrepo.png"))
		icon("sparkles", .systemPink, .systemOrange, to: remote.appendingPathComponent("aurora.png"))
		let zag = ZagAppOperationSource(name: "Zag Repo", identity: "https://repo.zagstore.example/apps.json", iconURL: "https://repo.zagstore.example/zagrepo.png")
		let aurora = ZagAppOperationSource(name: "Aurora Apps", identity: "https://aurora.example/apps.json", iconURL: "https://aurora.example/aurora.png")
		func name(_ id: String) -> String { apps.first { $0.0 == id }!.1 }
		func bundle(_ id: String) -> String { "com.example." + id }
		func event(_ kind: ZagAppOperationKind, _ date: Date, _ id: String, keys: [String], version: String? = nil,
				   previous: String? = nil, source: ZagAppOperationSource? = nil, method: ZagAppOperationEvent.Method? = nil,
				   account: String? = nil, detail: String? = nil, phase: String? = nil, updateID: String? = nil, batch: String? = nil) -> ZagAppOperationEvent {
			ZagAppOperationEvent(occurredAt: date, kind: kind, keys: keys, name: name(id), bundleIdentifier: bundle(id), version: version,
								 previousVersion: previous, source: source, artwork: id + ".png", method: method, account: account,
								 detail: detail, phase: phase, updateID: updateID, batchID: batch)
		}
		var events: [ZagAppOperationEvent] = []
		// Today
		events += [
			event(.imported, at(0, 9, 38), "weather", keys: ["imported:W1"], version: "1.5.0", source: zag),
			event(.signed, at(0, 9, 39), "weather", keys: ["signed:W1", "imported:W1"], version: "1.5.0", method: .certificate),
			event(.updated, at(0, 9, 41), "weather", keys: ["update:com.example.weather", "signed:W1", "imported:W1"], version: "1.5.0", previous: "1.4.2", source: zag),
			event(.imported, at(0, 8, 13), "notes", keys: ["imported:N1"], version: "3.2", source: aurora),
			event(.signed, at(0, 8, 14), "notes", keys: ["signed:N1", "imported:N1"], version: "3.2", method: .certificate),
			event(.installed, at(0, 8, 15), "notes", keys: ["signed:N1"], version: "3.2", source: aurora),
			event(.refreshed, at(0, 7, 2), "tide", keys: ["signed:R1"], method: .appleAccount, account: "z•••@icloud.com", batch: "B1"),
			event(.refreshed, at(0, 7, 2), "atlas", keys: ["signed:R2"], method: .appleAccount, account: "z•••@icloud.com", batch: "B1"),
			event(.refreshed, at(0, 7, 3), "reader", keys: ["signed:R3"], method: .appleAccount, account: "z•••@icloud.com", batch: "B1"),
			event(.failed, at(0, 6, 50), "orbit", keys: ["signed:O1"], detail: "The device didn't respond. Check that LocalDevVPN is connected.", phase: "Installation"),
		]
		// Yesterday
		events += [
			event(.signed, at(1, 21, 10), "arcade", keys: ["signed:A1", "imported:A1"], version: "2.0.4", method: .certificate),
			ZagAppOperationEvent(occurredAt: at(1, 18, 0), kind: .sourceAdded, name: "Aurora Apps", source: aurora, detail: "aurora.example"),
			ZagAppOperationEvent(id: "store-update-preview", occurredAt: at(1, 12, 30), kind: .storeUpdated, keys: ["self-update:preview"],
								 name: "Zag Store", bundleIdentifier: "app.zagstore", version: "1.0.1", build: "10", previousVersion: "1.0"),
			event(.imported, at(1, 10, 3), "chess", keys: ["imported:C1"], version: "5.1", source: zag),
			event(.signed, at(1, 10, 4), "chess", keys: ["signed:C1", "imported:C1"], version: "5.1", method: .certificate),
			event(.installed, at(1, 10, 5), "chess", keys: ["signed:C1"], version: "5.1", source: zag),
		]
		// Earlier, since the log began
		events += [
			event(.updated, at(3, 19, 20), "camera", keys: ["signed:U1"], version: "4.0", previous: "3.9", source: zag, batch: "B2"),
			event(.updated, at(3, 19, 22), "music", keys: ["signed:U2"], version: "2.6.1", previous: "2.6", source: zag, batch: "B2"),
			ZagAppOperationEvent(occurredAt: at(3, 17, 45), kind: .storageCleaned, name: "Temporary Files", bytes: 327_155_712),
			ZagAppOperationEvent(occurredAt: at(4, 11, 12), kind: .devicePaired, name: "This iPhone"),
			event(.imported, at(4, 10, 30), "timer", keys: ["imported:T1"], version: "1.0"),
		]
		let startedAt = at(5, 9, 0)
		// From before the log: what earlier versions kept.
		let legacy = [
			ZagActivityLegacyRecord(id: UUID(), updateID: "op-1", status: "Signed", detail: bundle("reader"), timestamp: at(7, 20, 15), appName: name("reader"), iconURL: "reader.png"),
			ZagActivityLegacyRecord(id: UUID(), updateID: "op-2", status: "Signed", detail: bundle("atlas"), timestamp: at(8, 13, 2), appName: name("atlas"), iconURL: "atlas.png"),
			ZagActivityLegacyRecord(id: UUID(), updateID: bundle("tide"), status: "Installed", detail: nil, timestamp: at(9, 16, 40), appName: name("tide"), iconURL: "tide.png"),
			ZagActivityLegacyRecord(id: UUID(), updateID: "op-3", status: "Signed", detail: bundle("music"), timestamp: at(11, 9, 5), appName: name("music"), iconURL: "music.png"),
			// From last year: its calendar tile shows the year.
			ZagActivityLegacyRecord(id: UUID(), updateID: "op-4", status: "Signed", detail: bundle("chess"), timestamp: at(400, 18, 20), appName: name("chess"), iconURL: "chess.png"),
		]
		let inputs = ZagAppActivityTimeline.Inputs(events: events, startedAt: startedAt, legacy: legacy,
												   iconsDirectory: icons, zagStoreBundleIdentifier: "app.zagstore")
		model.items = ZagAppActivityTimeline.items(inputs, fileExists: { FileManager.default.fileExists(atPath: $0.path) })
		model.recordingSince = startedAt
		model.installedNow = [bundle("arcade"), bundle("reader"), bundle("atlas")]
		model.attention = ZagActivityAttentionPolicy.items([
			expiry("tide", .appleAccount, signed: now.addingTimeInterval(-6 * 86_400), expires: now.addingTimeInterval(20 * 3600)),
			expiry("atlas", .appleAccount, signed: now.addingTimeInterval(-3.6 * 86_400), expires: now.addingTimeInterval(3.4 * 86_400), installation: .lastKnown),
			expiry("arcade", .certificate, signed: now.addingTimeInterval(-355 * 86_400), expires: now.addingTimeInterval(9 * 86_400)),
		], now: now)
		model.revision = 1
		model.loaded = true

		ZagUpdateTransactionManager.shared.stages = [bundle("timer"): .signing]
		UpdateManager.shared.updates = [.init(id: bundle("timer"), app: .init(iconURL: icons.appendingPathComponent("timer.png"), currentName: name("timer")))]

		store.record(.avatarChanged, category: .profile, at: at(0, 8, 2))
		store.record(.settingsBackupExported, category: .backup, at: at(2, 22, 41))
		store.record(.avatarChanged, category: .profile, at: at(6, 14, 9))
		store.record(.settingsBackupFailed, category: .backup, outcome: .failed, at: at(6, 14, 30))

		func expiry(_ id: String, _ method: ZagActivityExpiryInput.Method, signed: Date, expires: Date,
					installation: ZagActivityExpiryInput.Installation = .verified) -> ZagActivityExpiryInput {
			ZagActivityExpiryInput(signedUUID: id, appName: name(id), bundleIdentifier: bundle(id), signedAt: signed, expiresAt: expires,
								   method: method, revoked: false, artwork: .localFile(icons.appendingPathComponent(id + ".png")),
								   installation: installation)
		}
	}

	@MainActor
	static func accountModel() -> ZagAccountActivityModel {
		let model = ZagAccountActivityModel()
		model.start()
		return model
	}

	/// An app icon: a gradient tile with a symbol.
	static func icon(_ symbol: String, _ top: UIColor, _ bottom: UIColor, to url: URL) {
		let size = CGSize(width: 180, height: 180)
		let image = UIGraphicsImageRenderer(size: size).image { context in
			let colors = [top.cgColor, bottom.cgColor] as CFArray
			let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
			context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
			let configuration = UIImage.SymbolConfiguration(pointSize: 84, weight: .semibold)
			if let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
				glyph.draw(at: CGPoint(x: (size.width - glyph.size.width) / 2, y: (size.height - glyph.size.height) / 2))
			}
		}
		try? image.pngData()?.write(to: url)
	}
}
