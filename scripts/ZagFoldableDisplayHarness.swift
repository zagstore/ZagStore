// Renders the production foldable-display modifiers in a throwaway simulator
// app: a sidebar-adaptable tab view with the vertical toolbar enabled, and a
// floating banner that avoids a half-open fold. Logs what the scene reports so
// the runner can record it next to screenshots.
// Run by scripts/test-zag-foldable-display.sh.
import SwiftUI
import UIKit

private func log(_ line: String) {
	let url = FileManager.default.temporaryDirectory.appendingPathComponent("foldable.log")
	let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
	try? (existing + line + "\n").write(to: url, atomically: true, encoding: .utf8)
}

struct Banner: View {
	var body: some View {
		Text("Downloading Example.ipa  42%")
			.font(.subheadline.weight(.semibold))
			.padding(.horizontal, 16).padding(.vertical, 10)
			.frame(maxWidth: .infinity)
			.background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
			.padding(.horizontal, 12)
	}
}

struct Page: View {
	let title: String
	@Environment(\.zagHingePosture) private var posture
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass

	var body: some View {
		NavigationStack {
			List {
				Section("Scene") {
					LabeledContent("Width class", value: horizontalSizeClass == .regular ? "Regular" : "Compact")
					LabeledContent("Hinge", value: "\(posture.status)")
					LabeledContent("Angle", value: posture.angleDegrees.map { String(format: "%.0f°", $0) } ?? "–")
					LabeledContent("Foldable APIs compiled", value: ZagFoldableDisplay.nativeAPIsCompiled ? "Yes" : "No")
				}
				Section("Content") {
					ForEach(1..<12) { Text("\(title) row \($0)") }
				}
			}
			.navigationTitle(title)
		}
		.onAppear {
			log("PAGE \(title) class=\(horizontalSizeClass == .regular ? "regular" : "compact") hinge=\(posture.status) compiled=\(ZagFoldableDisplay.nativeAPIsCompiled)")
		}
		.onChange(of: posture) { log("HINGE \($0.status) angle=\($0.angleDegrees ?? -1)") }
	}
}

/// `-ZagPosture closed|partiallyOpen|fullyOpen` renders the production layout
/// as if the hinge reported that posture, because simctl cannot fold the
/// simulator. The real reading is still logged (REAL) beside it.
private let injectedPosture: ZagHingePosture? = {
	let args = ProcessInfo.processInfo.arguments
	guard let i = args.firstIndex(of: "-ZagPosture"), i + 1 < args.count else { return nil }
	switch args[i + 1] {
	case "closed": return ZagHingePosture(status: .closed, angleDegrees: 0)
	case "partiallyOpen": return ZagHingePosture(status: .partiallyOpen, angleDegrees: 90)
	case "fullyOpen": return ZagHingePosture(status: .fullyOpen, angleDegrees: 180)
	default: return nil
	}
}()

private struct RealPostureLogger: View {
	@Environment(\.zagHingePosture) private var posture
	var body: some View {
		Color.clear
			.onAppear { log("REAL hinge=\(posture.status) injected=\(injectedPosture.map { "\($0.status)" } ?? "none")") }
			.onChange(of: posture) { log("REAL HINGE \($0.status) angle=\($0.angleDegrees ?? -1)") }
	}
}

private extension View {
	@ViewBuilder
	func injectingPosture() -> some View {
		if let injectedPosture { environment(\.zagHingePosture, injectedPosture) } else { self }
	}
}

struct Root: View {
	var body: some View {
		Group {
			if #available(iOS 18, *) {
				TabView {
					Tab("Discover", systemImage: "sparkles") { Page(title: "Discover") }
					Tab("Apps", systemImage: "square.stack.3d.up.fill") { Page(title: "Apps") }
					Tab("Settings", systemImage: "gear") { Page(title: "Settings") }
				}
				.tabViewStyle(.sidebarAdaptable)
				.zagVerticalToolbar()
			} else {
				TabView {
					Page(title: "Discover").tabItem { Label("Discover", systemImage: "sparkles") }
					Page(title: "Settings").tabItem { Label("Settings", systemImage: "gear") }
				}
			}
		}
		.overlay(alignment: .top) {
			Banner().padding(.top, 4).zagFoldAvoiding()
		}
		.injectingPosture()
		.background(RealPostureLogger())
		.zagHingePostureReader()
		.background(GeometryReader { proxy in
			Color.clear.onAppear { log("CANVAS \(Int(proxy.size.width))x\(Int(proxy.size.height))") }
		})
	}
}

@main
struct HarnessApp: App {
	init() {
		let screen = UIScreen.main
		log("SCREEN \(Int(screen.bounds.width))x\(Int(screen.bounds.height)) scale=\(screen.scale) model=\(ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "?") os=\(UIDevice.current.systemVersion)")
		DispatchQueue.main.asyncAfter(deadline: .now() + 4) { log("READY") }
	}

	var body: some Scene {
		WindowGroup { Root() }
	}
}
