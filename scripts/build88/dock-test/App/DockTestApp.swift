// Build 88 dock drag test app. Hosts SwiftUI content shaped like the Store's
// dock (a rail of buttons with a long-press, and the collapsed edge tab) in
// UIHostingControllers added to the key window, exactly as
// MultitaskDockManager does, and attaches the real ZagDockDragController
// (extracted from MultitaskDockView.swift by run-dock-drag-test.sh).
// While a finger is down it samples every display frame: the view's frame,
// what is drawn (presentation layer), where touches land (hit test) and the
// pan's translation. The UI test reads the summary from the "result" label.
import SwiftUI
import UIKit

final class Probe: ObservableObject {
	@Published var taps = 0
	@Published var summary = "idle"
}

struct RailContent: View {
	@ObservedObject var probe: Probe
	var body: some View {
		VStack(spacing: 8) {
			ForEach(0..<4) { i in
				Button { probe.taps += 1 } label: {
					RoundedRectangle(cornerRadius: 12).fill(Color.blue.opacity(0.3 + Double(i) * 0.15)).frame(width: 52, height: 52)
				}
				.simultaneousGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in })
				.accessibilityIdentifier("rail-button-\(i)")
			}
		}
		.padding(9)
		.background(.thinMaterial, in: RoundedRectangle(cornerRadius: 26))
	}
}

struct TabContent: View {
	@ObservedObject var probe: Probe
	var body: some View {
		Button { probe.taps += 1 } label: {
			Capsule().fill(Color.gray.opacity(0.5)).frame(width: 30, height: 84)
		}
		.accessibilityIdentifier("tab-button")
	}
}

final class Sampler {
	struct Sample { let frame: CGRect; let previous: CGRect; let shown: CGRect; let translation: CGPoint; let hit: Bool; let animations: Int }
	let view: UIView
	let drag: ZagDockDragController
	var samples: [Sample] = []
	var start: CGRect = .zero
	var settles: [(during: Bool, start: CGRect, moved: CGRect)] = []
	init(view: UIView, drag: ZagDockDragController) { self.view = view; self.drag = drag }
	var idle: CGRect = .zero
	func tick() {
		// The start is where the view rested before the finger came down.
		guard drag.isDragging, let window = view.window else { idle = view.frame; return }
		if samples.isEmpty { start = idle }
		let shown = view.layer.presentation()?.frame ?? view.frame
		let centre = CGPoint(x: shown.midX, y: shown.midY)
		let hit = window.hitTest(centre, with: nil)?.isDescendant(of: view) ?? false
		let previous = samples.last?.frame ?? start
		samples.append(Sample(frame: view.frame, previous: previous, shown: shown, translation: drag.pan.translation(in: view.superview),
							  hit: hit, animations: view.layer.animationKeys()?.count ?? 0))
	}
	func report(_ name: String) -> String {
		let moving = samples.filter { abs($0.translation.x) + abs($0.translation.y) > 1 }
		let distinct = Set(moving.map { "\(Int($0.frame.minX)),\(Int($0.frame.minY))" }).count
		let lag = moving.map { s in max(abs(s.frame.minX - (start.minX + s.translation.x)), abs(s.frame.minY - (start.minY + s.translation.y))) }.max() ?? -1
		// What is drawn is the view's frame, or the one before it when this
		// display tick runs before Core Animation commits the latest touch.
		let off = { (a: CGRect, b: CGRect) in max(abs(a.minX - b.minX), abs(a.minY - b.minY)) }
		let drawn = moving.map { s in min(off(s.shown, s.frame), off(s.shown, s.previous)) }.max() ?? -1
		let animated = moving.map(\.animations).max() ?? -1
		let hits = moving.allSatisfy(\.hit)
		let maxT = moving.map { max(abs($0.translation.x), abs($0.translation.y)) }.max() ?? 0
		let settleOK = settles.count == 1 && !settles[0].during
		return "\(name) samples=\(moving.count) positions=\(distinct) travel=\(Int(maxT)) lag=\(String(format: "%.1f", lag)) drawnOff=\(String(format: "%.1f", drawn)) animations=\(animated) hits=\(hits) settles=\(settles.count) settleAfterLift=\(settleOK)"
	}
}

final class Root: UIViewController {
	let probe = Probe()
	var samplers: [String: Sampler] = [:]
	var link: CADisplayLink?
	var hosts: [UIViewController] = []
	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		guard hosts.isEmpty, let window = view.window else { return }
		view.backgroundColor = .systemBackground
		let label = UILabel(frame: CGRect(x: 10, y: 60, width: window.bounds.width - 20, height: 200))
		label.numberOfLines = 0; label.font = .systemFont(ofSize: 10)
		label.accessibilityIdentifier = "result"
		view.addSubview(label)
		func add<V: View>(_ name: String, _ content: V, frame: CGRect) {
			let host = UIHostingController(rootView: AnyView(content))
			host.view.backgroundColor = .clear
			host.view.autoresizingMask = [.flexibleTopMargin, .flexibleLeftMargin, .flexibleRightMargin, .flexibleBottomMargin]
			window.addSubview(host.view)
			host.view.frame = frame
			host.view.accessibilityIdentifier = name
			let drag = ZagDockDragController(view: host.view)
			let sampler = Sampler(view: host.view, drag: drag)
			drag.settle = { [weak sampler] start, moved, _ in
				guard let sampler else { return }
				sampler.settles.append((during: sampler.drag.isDragging, start: start, moved: moved))
				// As the dock does: settle at the nearest edge, animated.
				let x = moved.midX > window.bounds.width / 2 ? window.bounds.width - moved.width : 0
				UIView.animate(withDuration: 0.3) { host.view.frame = CGRect(x: x, y: moved.minY, width: moved.width, height: moved.height) }
			}
			samplers[name] = sampler
			hosts.append(host)
		}
		let b = window.bounds
		add("rail", RailContent(probe: probe), frame: CGRect(x: b.width - 70, y: 200, width: 70, height: 262))
		add("tab", TabContent(probe: probe), frame: CGRect(x: b.width - 30, y: 560, width: 30, height: 84))
		link = CADisplayLink(target: self, selector: #selector(tick))
		link?.add(to: .main, forMode: .common)
	}
	@objc func tick() {
		samplers.values.forEach { $0.tick() }
		let text = ["rail", "tab"].compactMap { samplers[$0]?.report($0) }.joined(separator: "\n") + "\ntaps=\(probe.taps)"
		if let label = view.subviews.compactMap({ $0 as? UILabel }).first, label.text != text {
			label.text = text; label.accessibilityLabel = text
		}
	}
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
	var window: UIWindow?
	func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
		window = UIWindow(frame: UIScreen.main.bounds)
		window?.rootViewController = Root()
		window?.makeKeyAndVisible()
		return true
	}
}
