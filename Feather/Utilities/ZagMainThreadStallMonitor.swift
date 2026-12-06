import Combine
import Foundation

/// Logs main-thread stalls of 200 ms or more: finely while an install job is
/// running, coarsely (every 250 ms) the rest of the time, with the selected
/// tab and job stages, so freezes on any device leave evidence in the app's
/// log. Logs timing, tab and stage only.
@MainActor
final class ZagMainThreadStallMonitor {
	static let shared = ZagMainThreadStallMonitor()

	private static let threshold: TimeInterval = 0.2
	private let queue = DispatchQueue(label: "zag.main-thread-stall-monitor", qos: .utility)
	private var timer: DispatchSourceTimer?
	private var currentInterval: TimeInterval = 0
	private var watch: AnyCancellable?
	/// Touched only on `queue`.
	nonisolated(unsafe) private var pingPending = false

	private init() {}

	/// Idempotent. Instruments cannot attach to every device (or iOS
	/// version), so the coarse probe always runs: one tiny main-queue hop
	/// every 250 ms.
	func start() {
		guard watch == nil else { return }
		watch = ZagInstallJobs.shared.$jobs
			.map { !$0.isEmpty }
			.removeDuplicates()
			.sink { [weak self] active in
				if active { self?._resume(interval: 0.05) } else { self?._idle() }
			}
	}

	private func _idle() {
		_resume(interval: 0.25)
	}

	private func _resume(interval: TimeInterval) {
		if timer != nil, currentInterval == interval { return }
		_pause()
		currentInterval = interval
		let timer = DispatchSource.makeTimerSource(queue: queue)
		timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(10))
		timer.setEventHandler { [weak self] in self?._ping() }
		timer.resume()
		self.timer = timer
	}

	private func _pause() {
		timer?.cancel()
		timer = nil
	}

	nonisolated private func _ping() {
		guard !pingPending else { return }
		pingPending = true
		let sent = DispatchTime.now()
		DispatchQueue.main.async { [weak self] in
			let delay = Double(DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1e9
			self?.queue.async { self?.pingPending = false }
			guard delay >= Self.threshold else { return }
			MainActor.assumeIsolated {
				let stages = ZagInstallJobs.shared.jobs.values.map { "\($0.stage)" }.sorted().joined(separator: ",")
				let tab = ZagTabSwitchProbe.currentTab.isEmpty ? "launch" : ZagTabSwitchProbe.currentTab
				ZagLogger.shared.warning("Performance", "Main thread stalled \(Int(delay * 1000)) ms | tab=\(tab) | stages=\(stages.isEmpty ? "none" : stages)")
			}
		}
	}
}
