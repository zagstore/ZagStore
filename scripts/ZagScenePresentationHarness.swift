// Drives the production document picker presenter and per-scene appearance
// in a throwaway simulator app. Run by scripts/test-zag-scene-presentation.sh.
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension Color {
	// Stand-in for AltSourceKit's Color(hex:), which the app links.
	init(hex: String) {
		var value: UInt64 = 0
		Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
		self.init(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
	}
}

@MainActor
final class Probe: ObservableObject {
	static let shared = Probe()
	@Published var rootPicker = false
	@Published var sheetPicker = false
	@Published var showSheet = false
	var multiSelect = false
	var results: [[URL]] = []
	var lines: [String] = []

	func log(_ line: String) {
		lines.append(line)
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("scene-presentation.log")
		try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
	}

	func check(_ ok: Bool, _ message: String) {
		log((ok ? "PASS: " : "FAIL: ") + message)
	}
}

struct SceneRoot: View {
	@ObservedObject private var probe = Probe.shared

	var body: some View {
		Text("Scene")
			.documentPicker(
				isPresented: $probe.rootPicker,
				allowedContentTypes: [.data],
				allowsMultipleSelection: probe.multiSelect
			) { urls in
				probe.results.append(urls)
			}
			.sheet(isPresented: $probe.showSheet) {
				Text("Sheet")
					.documentPicker(isPresented: $probe.sheetPicker, allowedContentTypes: [.data]) { urls in
						probe.results.append(urls)
					}
			}
			.zagSceneAppearance()
	}
}

@main
struct HarnessApp: App {
	init() {
		UserDefaults.standard.set(UIUserInterfaceStyle.dark.rawValue, forKey: "Feather.userInterfaceStyle")
		UserDefaults.standard.set("#FF0000", forKey: "Feather.userTintColor")
		Task { @MainActor in await Driver.run() }
	}

	var body: some Scene {
		WindowGroup { SceneRoot() }
	}
}

@MainActor
enum Driver {
	static var probe: Probe { .shared }

	static func pause(_ seconds: Double = 0.8) async {
		try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
	}

	static var windows: [UIWindow] {
		UIApplication.shared.connectedScenes
			.compactMap { $0 as? UIWindowScene }
			.flatMap(\.windows)
			.filter { $0.rootViewController != nil }
	}

	static func pickers(in window: UIWindow) -> [UIDocumentPickerViewController] {
		var found: [UIDocumentPickerViewController] = []
		var controller = window.rootViewController
		while let current = controller {
			if let picker = current as? UIDocumentPickerViewController { found.append(picker) }
			controller = current.presentedViewController
		}
		return found
	}

	static func allPickers() -> [UIDocumentPickerViewController] {
		windows.flatMap { pickers(in: $0) }
	}

	/// The picker is a remote view controller: UIKit installs it once the
	/// Files service has connected, which can take seconds on a cold simulator.
	static func awaitPicker() async {
		for _ in 0..<80 where allPickers().isEmpty { await pause(0.1) }
		await pause(0.3)
	}

	static func finish(_ picker: UIDocumentPickerViewController, _ action: @escaping (UIDocumentPickerViewController) -> Void) async {
		// The system picker dismisses itself, then tells its delegate.
		await withCheckedContinuation { continuation in
			picker.dismiss(animated: false) {
				action(picker)
				continuation.resume()
			}
		}
		await pause(0.4)
	}

	static func run() async {
		await pause(2)
		let isPad = UIDevice.current.userInterfaceIdiom == .pad
		probe.log("DEVICE \(isPad ? "pad" : "phone")")

		// Scene appearance: the stored style and tint reach the window at launch.
		guard let first = windows.first else { probe.check(false, "a window exists"); probe.log("DONE"); return }
		probe.check(first.overrideUserInterfaceStyle == .dark, "stored Dark style applied to the window at launch")
		probe.check(first.tintColor.isEqual(UIColor(Color(hex: "#FF0000"))), "stored tint applied to the window at launch")

		// Root-level picker: presented natively, once, from this scene.
		probe.multiSelect = true
		probe.rootPicker = true
		probe.rootPicker = true
		await awaitPicker()
		var shown = allPickers()
		for window in windows {
			var chain: [String] = []
			var controller = window.rootViewController
			while let current = controller { chain.append(String(describing: type(of: current))); controller = current.presentedViewController }
			probe.log("CHAIN \(chain.joined(separator: " > "))")
		}
		probe.check(shown.count == 1, "one picker presented for repeated requests (\(shown.count))")
		probe.check(shown.first?.view.window?.windowScene === first.windowScene, "picker presented in the requesting scene")
		probe.check(shown.first?.allowsMultipleSelection == true, "multiple selection passed through")
		if let picker = shown.first {
			let urls = [URL(fileURLWithPath: "/tmp/a.ipa"), URL(fileURLWithPath: "/tmp/b.ipa")]
			await finish(picker) { $0.delegate?.documentPicker?($0, didPickDocumentsAt: urls) }
			probe.check(probe.results.last == urls, "picked URLs delivered unchanged")
			probe.check(!probe.rootPicker, "binding reset after picking")
		}

		// Cancel reports an empty selection exactly once.
		probe.multiSelect = false
		probe.results.removeAll()
		probe.rootPicker = true
		await awaitPicker()
		if let picker = allPickers().first {
			probe.check(picker.allowsMultipleSelection == false, "single selection by default")
			await finish(picker) { $0.delegate?.documentPickerWasCancelled?($0) }
			probe.check(probe.results == [[]], "cancel reports [] once (\(probe.results.count))")
			probe.check(!probe.rootPicker, "binding reset after cancel")
		} else {
			probe.check(false, "picker presented for cancel test")
		}

		// Swipe-to-dismiss counts as cancel.
		probe.results.removeAll()
		probe.rootPicker = true
		await awaitPicker()
		if let picker = allPickers().first, let presentation = picker.presentationController {
			await finish(picker) { _ in
				presentation.delegate?.presentationControllerDidDismiss?(presentation)
			}
			probe.check(probe.results == [[]], "interactive dismissal reports [] once")
			probe.check(!probe.rootPicker, "binding reset after interactive dismissal")
		} else {
			probe.check(false, "picker presented for dismissal test")
		}

		// Turning the binding off closes the picker without a callback.
		probe.results.removeAll()
		probe.rootPicker = true
		await awaitPicker()
		probe.check(allPickers().count == 1, "picker shown before turning the binding off")
		probe.rootPicker = false
		for _ in 0..<50 where !allPickers().isEmpty { await pause(0.1) }
		await pause(0.3)
		probe.check(allPickers().isEmpty && probe.results.isEmpty, "binding off dismisses without reporting (pickers \(allPickers().count), reports \(probe.results))")

		// Picker requested from inside a sheet presents above the sheet.
		probe.showSheet = true
		await pause()
		probe.sheetPicker = true
		await awaitPicker()
		shown = allPickers()
		let stack = pickers(in: first)
		probe.check(shown.count == 1 && stack.count == 1, "picker presented above the sheet")
		if let picker = shown.first {
			let url = URL(fileURLWithPath: "/tmp/cert.p12")
			await finish(picker) { $0.delegate?.documentPicker?($0, didPickDocumentsAt: [url]) }
			probe.check(probe.results.last == [url] && !probe.sheetPicker, "sheet picker delivers and resets")
			var controller = first.rootViewController
			var sheetStillShown = false
			while let current = controller { if current !== first.rootViewController { sheetStillShown = true }; controller = current.presentedViewController }
			probe.check(sheetStillShown, "the sheet itself stays open after picking")
		}
		probe.showSheet = false
		await pause()

		// A second window (iPad): appearance follows, and pickers stay in their own scene.
		if isPad {
			UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil) { error in
				Probe.shared.log("SCENE-ERROR \(error.localizedDescription)")
			}
			// A loaded runner can take several seconds to connect the scene and
			// apply its appearance; wait for both rather than a fixed delay.
			for _ in 0..<100 {
				let open = windows
				if open.count >= 2, open.allSatisfy({ $0.overrideUserInterfaceStyle == .dark }) { break }
				await pause(0.1)
			}
			let all = windows
			for window in all {
				let root = window.rootViewController.map { String(describing: type(of: $0)) } ?? "nil"
				probe.log("WINDOW \(type(of: window)) scene=\(window.windowScene?.session.persistentIdentifier.prefix(8) ?? "-") root=\(root.prefix(60)) style=\(window.overrideUserInterfaceStyle.rawValue) tint=\(window.tintColor.isEqual(UIColor(Color(hex: "#FF0000"))) ? "red" : "other")")
			}
			probe.check(all.count >= 2, "second window opened (\(all.count))")
			if all.count >= 2 {
				probe.check(all.allSatisfy { $0.overrideUserInterfaceStyle == .dark }, "Dark style applied to every window")
				probe.check(all.allSatisfy { $0.tintColor.isEqual(UIColor(Color(hex: "#FF0000"))) }, "tint applied to every window")
				UserDefaults.standard.set(UIUserInterfaceStyle.light.rawValue, forKey: "Feather.userInterfaceStyle")
				UserDefaults.standard.set("#00FF00", forKey: "Feather.userTintColor")
				await pause(1.2)
				probe.check(all.allSatisfy { $0.overrideUserInterfaceStyle == .light }, "style change reaches every window")
				probe.check(all.allSatisfy { $0.tintColor.isEqual(UIColor(Color(hex: "#00FF00"))) }, "tint change reaches every window")
			}
		}
		probe.log("DONE")
	}
}
