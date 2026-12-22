// Simulator screen harness (Build 85). Renders the production workspace views
// with the artboards' sample data, so their screenshots can be compared with
// the approved designs. Sample data lives only here; it is never compiled
// into Zag Store. Select a screen with ZAG_SCREEN.
import SwiftUI

struct HarnessIcon: View {
	let colors: [Color]
	let symbol: String
	var body: some View {
		GeometryReader { g in
			LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
				.overlay(Image(systemName: symbol).font(.system(size: g.size.width * 0.46, weight: .semibold)).foregroundStyle(.white))
		}
	}
}

enum Sample {
	static func icon(_ name: String) -> AnyView {
		switch name {
		case "notelet": return AnyView(HarnessIcon(colors: [Color(red: 1, green: 0.83, blue: 0.23), Color(red: 0.96, green: 0.62, blue: 0)], symbol: "text.alignleft"))
		case "pixel": return AnyView(HarnessIcon(colors: [Color(red: 0.69, green: 0.59, blue: 0.99), Color(red: 0.4, green: 0.25, blue: 0.85)], symbol: "gamecontroller.fill"))
		case "trail": return AnyView(HarnessIcon(colors: [Color(red: 0.22, green: 0.85, blue: 0.66), Color(red: 0.05, green: 0.52, blue: 0.6)], symbol: "mountain.2.fill"))
		case "lumen": return AnyView(HarnessIcon(colors: [Color(red: 1, green: 0.53, blue: 0.53), Color(red: 0.88, green: 0.19, blue: 0.19)], symbol: "book.fill"))
		case "chess": return AnyView(HarnessIcon(colors: [Color(red: 0.35, green: 0.36, blue: 0.4), Color(red: 0.13, green: 0.14, blue: 0.16)], symbol: "crown.fill"))
		case "pod": return AnyView(HarnessIcon(colors: [Color(red: 0.97, green: 0.51, blue: 0.67), Color(red: 0.76, green: 0.16, blue: 0.42)], symbol: "mic.fill"))
		case "tide": return AnyView(HarnessIcon(colors: [Color(red: 0.39, green: 0.9, blue: 0.75), Color(red: 0.03, green: 0.5, blue: 0.36)], symbol: "water.waves"))
		case "sudoku": return AnyView(HarnessIcon(colors: [Color(red: 0.65, green: 0.85, blue: 1), Color(red: 0.26, green: 0.39, blue: 0.92)], symbol: "square.grid.3x3.fill"))
		case "beacon": return AnyView(HarnessIcon(colors: [Color(red: 1, green: 0.75, blue: 0.47), Color(red: 0.85, green: 0.28, blue: 0.06)], symbol: "sun.max.fill"))
		case "habit": return AnyView(HarnessIcon(colors: [Color(red: 0.3, green: 0.67, blue: 0.97), Color(red: 0.11, green: 0.44, blue: 0.85)], symbol: "checkmark"))
		default: return AnyView(HarnessIcon(colors: [Color(red: 1, green: 0.66, blue: 0.3), Color(red: 0.91, green: 0.35, blue: 0.05)], symbol: "pencil"))
		}
	}

	static let day: TimeInterval = 86_400
	static var workspace: ZagWorkspaceSnapshot {
		var s = ZagWorkspaceSnapshot()
		let now = Date()
		s.apps = [
			.init(id: "lumen", name: "Lumen Reader", profileCount: 2, size: 1_200_000_000, favorite: true, lastLaunched: now - day, needsResigning: false, running: false, icon: icon("lumen")),
			.init(id: "chess", name: "Chess Clock", profileCount: 1, size: 38_000_000, favorite: false, lastLaunched: now - 2 * day, needsResigning: false, running: false, icon: icon("chess")),
			.init(id: "pod", name: "Podcatch", profileCount: 1, size: 640_000_000, favorite: false, lastLaunched: now - 3 * day, needsResigning: false, running: false, icon: icon("pod")),
			.init(id: "tide", name: "Tidepool", profileCount: 3, size: 220_000_000, favorite: false, lastLaunched: now - 40 * day, needsResigning: false, running: false, icon: icon("tide")),
			.init(id: "sudoku", name: "Sudoku Zen", profileCount: 1, size: 80_000_000, favorite: false, lastLaunched: nil, needsResigning: true, running: false, icon: icon("sudoku")),
			.init(id: "beacon", name: "Beacon", profileCount: 1, size: 96_000_000, favorite: false, lastLaunched: now - 20 * day, needsResigning: false, running: false, icon: icon("beacon")),
		]
		s.sessions = [
			.init(id: "w", appID: "notelet", appName: "Notelet", profileName: "Work", state: .running, startMemory: 2_900_000_000, tint: Color(red: 1, green: 0.78, blue: 0.2), icon: icon("notelet")),
			.init(id: "d", appID: "pixel", appName: "Pixel Forge", profileName: "Default", state: .minimized, startMemory: 1_700_000_000, tint: Color(red: 0.6, green: 0.45, blue: 0.95), icon: icon("pixel")),
		]
		s.updates = [.init(id: "trail", appID: "trail", name: "Trailmap", installed: "2.3", available: "2.4", backsUpProfiles: 3, icon: icon("trail"))]
		s.ready = [.init(id: "habit", name: "Habitkit", version: "1.0", icon: icon("habit")),
				   .init(id: "sketch", name: "Sketchpad", version: "2.1", icon: icon("sketch"))]
		s.installedCount = 9
		s.profileCount = 14
		s.sessionLimit = 2
		s.experimental = true
		s.signedCount = 8
		s.needsResigningCount = 1
		return s
	}
}

extension Sample {
	static var guest: ZagGuestSnapshot {
		var g = ZagGuestSnapshot()
		g.name = "Trailmap"; g.originalName = "Trailmap"; g.version = "2.3"; g.bundleIdentifier = "com.example.trailmap"
		g.tint = Color(red: 0.13, green: 0.72, blue: 0.62); g.icon = icon("trail"); g.signing = .current; g.canResign = true
		g.update = "2.4"; g.autoBackup = true; g.launchMedian = 1.8; g.launchSamples = 7
		let a = "A1B2C3D4-0000-4000-8000-000000000001", b = "A1B2C3D4-0000-4000-8000-000000000002", c = "A1B2C3D4-0000-4000-8000-000000000003"
		g.profiles = [
			.init(id: a, name: "Work", isDefault: true, size: 268_000_000, lastOpened: Date(), running: true, windowMode: "compact", hasSavedWindow: true),
			.init(id: b, name: "Personal", isDefault: false, size: 121_000_000, lastOpened: Date() - day, running: false, windowMode: "default", hasSavedWindow: false),
			.init(id: c, name: "Testing", isDefault: false, size: 23_000_000, lastOpened: Date() - 9 * day, running: false, windowMode: "default", hasSavedWindow: false)]
		let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
		g.backups = [.init(id: "1", date: f.date(from: "2026-12-20 18:42")!, profileName: "Work"),
					 .init(id: "2", date: f.date(from: "2026-12-14 09:10")!, profileName: "Personal")]
		return g
	}
}

@main
struct ZagScreensApp: App {
	var body: some Scene {
		WindowGroup {
			ZagThemeReader {
				HarnessRoot(screen: ProcessInfo.processInfo.environment["ZAG_SCREEN"] ?? "workspace")
			}
			.onAppear(perform: HarnessOrientation.apply)
		}
	}
}

struct HarnessRoot: View {
	let screen: String
	var body: some View {
		switch screen {
		case "app", "profiles":
			NavigationStack {
				ScrollView {
					if screen == "app" { ZagGuestHome(snapshot: Sample.guest, actions: ZagGuestActions()) }
					else { ZagGuestProfilesView(snapshot: Sample.guest, actions: ZagGuestActions()) }
				}
				.background(ZagWorkspaceGround(tint: Sample.guest.tint))
				.background(Color(uiColor: .systemBackground))
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItem(placement: .topBarTrailing) { Image(systemName: screen == "app" ? "star" : "plus") }
				}
			}
		case "running":
			ZStack {
				Color(uiColor: .systemBackground).ignoresSafeArea()
				ZagWorkspaceGround()
			}
			.sheet(isPresented: .constant(true)) {
				ZagRunningOverview(sessions: Sample.workspace.sessions, sessionLimit: 2, experimental: true, lowMemorySince: 30, actions: ZagRunningActions())
					.presentationDetents([.large])
					.presentationDragIndicator(.visible)
			}
		case "memory":
			NavigationStack {
				ZagMemoryDashboard(snapshot: Sample.memory, actions: ZagMemoryDashboardActions())
					.navigationTitle("Memory Management").navigationBarTitleDisplayMode(.inline)
			}
		case "window", "window-max", "dock", "dock-collapsed":
			HarnessWindowScreen(screen: screen)
		case "dashboard":
			NavigationStack {
				ScrollView { ZagWorkspaceDashboard(snapshot: Sample.dashboard, actions: ZagWorkspaceDashboardActions()) }
					.background(ZagWorkspaceGround())
					.background(Color(uiColor: .systemBackground))
					.navigationTitle("Your Workspace").navigationBarTitleDisplayMode(.inline)
			}
		case "dashboard-bottom":
			NavigationStack {
				ScrollViewReader { proxy in
					ScrollView {
						ZagWorkspaceDashboard(snapshot: Sample.dashboard, actions: ZagWorkspaceDashboardActions())
						Color.clear.frame(height: 1).id("end")
					}
					.onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { proxy.scrollTo("end", anchor: .bottom) } }
				}
				.background(ZagWorkspaceGround())
				.background(Color(uiColor: .systemBackground))
				.navigationTitle("Your Workspace").navigationBarTitleDisplayMode(.inline)
			}
		case "info":
			ZStack { Color(uiColor: .systemBackground).ignoresSafeArea(); ZagWorkspaceGround() }
				.sheet(isPresented: .constant(true)) {
					NavigationStack {
						ZagContainersInfo(clean: {}, licences: "")
							.toolbar { ToolbarItem(placement: .navigationBarTrailing) { ZagSheetCloseButton {} } }
					}
				}
		default:
			NavigationStack {
				ScrollView {
					ZagWorkspaceView(snapshot: Sample.workspace, actions: ZagWorkspaceActions())
				}
				.background(ZagWorkspaceGround())
				.background(Color(uiColor: .systemBackground))
				.navigationTitle("Containers")
				.searchable(text: .constant(""), prompt: "Guest Apps and More")
				.toolbar {
					ToolbarItem(placement: .topBarLeading) { Image(systemName: "info.circle") }
					ToolbarItem(placement: .topBarTrailing) { Image(systemName: "plus") }
				}
			}
		}
	}
}

/// Harness stand-in for the UIKit window frame and guest content. The chip,
/// pill, options panel, snap hint and dock rail are the production views.
struct HarnessGuestNotes: View {
	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text("Notes").font(.largeTitle.bold())
			VStack(spacing: 0) {
				ForEach(["Trip packing list|Yesterday", "Meeting notes|Monday", "Recipes|12 Dec", "Reading list|2 Dec"], id: \.self) { row in
					let parts = row.split(separator: "|")
					VStack(alignment: .leading) { Text(parts[0]).font(.headline); Text(parts[1]).font(.subheadline).foregroundStyle(.secondary) }
						.frame(maxWidth: .infinity, alignment: .leading).padding(13)
					Divider()
				}
			}
			.background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
			Spacer()
		}
		.padding(.horizontal, 16)
	}
}

struct HarnessWindowScreen: View {
	let screen: String
	var targets: [ZagWindowTarget] { [.init(id: "d", name: "Pixel Forge", detail: "Minimized", icon: Sample.icon("pixel"))] }
	var body: some View {
		GeometryReader { g in
			ZStack(alignment: .topLeading) {
				if screen == "window" || screen == "dock" {
					Color(uiColor: .systemBackground).ignoresSafeArea()
					ZagWorkspaceGround()
					ScrollView { ZagWorkspaceView(snapshot: Sample.workspace, actions: ZagWorkspaceActions()).padding(.top, 60) }
						.opacity(screen == "window" ? 0.4 : 1).disabled(true)
				} else {
					Color(uiColor: .systemBackground).ignoresSafeArea()
					HarnessGuestNotes().padding(.top, 60)
				}
				if screen == "window" {
					let top = g.size.height * 0.08
					ZagSnapHint(text: "Release to fill the top half")
						.frame(width: g.size.width - 8, height: g.size.height / 2 - 4).offset(x: 4, y: 4)
					VStack(spacing: 0) {
						ZStack(alignment: .top) {
							Capsule().fill(Color.primary.opacity(0.28)).frame(width: 36, height: 5).padding(.top, 4)
							HStack {
								ZagWindowTitleChip(name: "Notelet", profile: "Work", icon: Sample.icon("notelet"), targets: targets)
								Spacer()
								HStack(spacing: 0) {
									ForEach(["slider.horizontal.3", "minus", "arrow.up.left.and.arrow.down.right", "xmark"], id: \.self) {
										Image(systemName: $0).font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
									}
								}
								.zagGlass(Capsule())
							}
							.padding(.horizontal, 6).padding(.top, 6)
						}
						.frame(height: 56)
						HarnessGuestNotes().padding(.top, 6).frame(height: g.size.height * 0.5)
					}
					.frame(width: g.size.width * 0.94)
					.background(Color(uiColor: .systemBackground))
					.clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
					.shadow(color: .black.opacity(0.45), radius: 30, y: 16)
					.scaleEffect(1.02)
					.offset(x: g.size.width * 0.03, y: top)
				}
				if screen == "window-max" {
					Color.black.opacity(0.35).ignoresSafeArea()
					VStack(spacing: 12) {
						ZagWindowPill(name: "Notelet", icon: Sample.icon("notelet"), expanded: true)
						ZagWindowOptions(layout: 0, wide: false, scale: 1.0, targets: targets).padding(.horizontal, 12)
					}
					.frame(maxWidth: .infinity)
				}
				if screen == "dock-collapsed" {
					ZagWindowPill(name: "Notelet", icon: Sample.icon("notelet")).frame(maxWidth: .infinity)
				}
				if screen == "dock" || screen == "dock-collapsed" {
					let items: [ZagDockItem] = [
						.init(id: "w", name: "Notelet", profile: "Work", profileKey: "A1B2C3D4-0000-4000-8000-000000000001", state: .running, icon: Sample.icon("notelet")),
						.init(id: "d", name: "Pixel Forge", profile: nil, profileKey: "d", state: .minimized, icon: Sample.icon("pixel"))]
					ZagDockRail(items: items, collapsed: screen == "dock-collapsed")
						.frame(maxWidth: .infinity, alignment: .trailing)
						.padding(.trailing, screen == "dock" ? 10 : 0)
						.offset(y: g.size.height * 0.36)
				}
			}
		}
	}
}

extension Sample {
	/// Harness sample only (never shown in the app): one capability through
	/// all stages, one waiting for the runtime refresh.
	/// Harness sample only (Build 86 dashboard).
	static var dashboard: ZagWorkspaceDashboardSnapshot {
		var d = ZagWorkspaceDashboardSnapshot()
		let w = workspace
		d.sessions = w.sessions; d.sessionLimit = 2; d.concurrent = true; d.savedWindows = 3
		d.storage = [
			ZagWorkspaceStorageItem(id: "pixel", name: "Pixel Forge", appBytes: 1_240_000_000, dataBytes: 530_000_000, profileCount: 2, icon: icon("pixel")),
			ZagWorkspaceStorageItem(id: "notelet", name: "Notelet", appBytes: 182_000_000, dataBytes: 96_000_000, profileCount: 3, icon: icon("notelet")),
			ZagWorkspaceStorageItem(id: "trail", name: "Trailmap", appBytes: 88_000_000, dataBytes: 410_000_000, profileCount: 1, icon: icon("trail")),
		]
		d.unusedBytes = 64_000_000; d.unusedCount = 2
		d.backupBytes = 220_000_000; d.backupCount = 6; d.autoBackupApps = 2
		d.installedCount = w.installedCount; d.profileCount = w.profileCount; d.favoriteCount = 2
		d.signedCount = w.signedCount; d.needsResigningCount = w.needsResigningCount; d.refreshableCount = 6
		d.updates = w.updates
		d.teamIdentifier = "A1B2C3D4E5"; d.profileExpiry = Date(timeIntervalSince1970: 1_830_000_000)
		d.memoryAvailable = true
		return d
	}

	static var memory: ZagMemoryDashboardSnapshot {
		var m = ZagMemoryDashboardSnapshot()
		m.available = 3_350_000_000
		m.capabilities = [
			.init(id: "iml", title: "Increased Memory Limit", requested: true, granted: .done, storeSigned: .done, runtimeSigned: .done, refused: false),
			.init(id: "eva", title: "Extended Virtual Addressing", requested: true, granted: .done, storeSigned: .done, runtimeSigned: .waiting, refused: false)]
		m.with = (bytes: 3_100_000_000, count: 6)
		m.without = (bytes: 1_900_000_000, count: 9)
		m.running = [(name: "Notelet · Work", bytes: 3_050_000_000)]
		let now = Date()
		m.events = [.init(id: "1", date: now.addingTimeInterval(-3600), kind: .critical, name: nil),
					.init(id: "2", date: now.addingTimeInterval(-3500), kind: .closed, name: "Pixel Forge")]
		m.hasRefusals = false
		return m
	}
}

/// ZAG_ORIENTATION=landscape asks the scene to rotate (harness only).
enum HarnessOrientation {
	static func apply() {
		guard ProcessInfo.processInfo.environment["ZAG_ORIENTATION"] == "landscape" else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
			for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
				scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
			}
		}
	}
}
