import Foundation
import CoreGraphics

// Compiled with the production ZagLaunchHistory.swift and
// ZagSplashOrientationPolicy.swift by test-zag-launch-resilience.sh.

@main
enum ZagLaunchResilienceTests {
    static var failures = 0

    static func check(_ condition: Bool, _ label: String) {
        print("\(condition ? "PASS" : "FAIL")  \(label)")
        if !condition { failures += 1 }
    }

    static func launch(_ build: String, _ stages: [String]) -> ZagLaunchRecord {
        ZagLaunchRecord(build: build, system: "27.3", stages: stages)
    }

    static func main() {
        typealias H = ZagLaunchHistoryPolicy
        let ok = launch("10", ["storage.begin", "splash.video", "splash.video-playing", "ui.interactive"])
        let diedInVideo = launch("10", ["storage.begin", "delegate.begin", "splash.video", "splash.video-playing"])
        let diedBeforeVideo = launch("10", ["storage.begin", "delegate.begin", "splash.video"])
        let diedInCoreAnimation = launch("10", ["storage.begin", "splash.core-animation"])
        let diedInDelegate = launch("10", ["storage.begin", "delegate.begin"])
        let backgrounded = launch("10", ["storage.begin", "splash.video", "splash.video-playing", "app.background"])

        check(!H.endedEarly(ok), "an interactive launch did not end early")
        check(H.endedEarly(diedInVideo), "a launch without ui.interactive ended early")
        check(!H.endedEarly(backgrounded), "a launch that went to the background is not a failure")

        check(H.videoFailureStreak([ok, diedInVideo, diedBeforeVideo], build: "10") == 2, "two consecutive video-path failures")
        check(H.prefersCoreAnimationSplash([diedInVideo, diedInVideo], build: "10"), "two video failures select the Core Animation splash")
        check(!H.prefersCoreAnimationSplash([diedInVideo], build: "10"), "one failure keeps the video")
        check(!H.prefersCoreAnimationSplash([diedInVideo, ok], build: "10"), "a successful launch resets the streak")
        check(!H.prefersCoreAnimationSplash([diedInVideo, diedInVideo], build: "11"), "a new build retries the video")
        check(!H.prefersCoreAnimationSplash([diedInDelegate, diedInDelegate], build: "10"), "failures outside the splash do not change it")
        check(!H.prefersCoreAnimationSplash([diedInCoreAnimation, diedInCoreAnimation], build: "10"), "Core Animation failures are not blamed on the video")
        check(!H.prefersCoreAnimationSplash([backgrounded, backgrounded], build: "10"), "backgrounded launches are not failures")

        let summary = H.previousLaunchSummary([ok, diedInVideo]) ?? ""
        check(summary.contains("Last stage: splash.video-playing") && summary.contains("build 10"), "summary names the last stage and build")
        check(H.previousLaunchSummary([diedInVideo, ok]) == nil, "no summary after a good launch")

        var record = launch("10", [])
        for index in 0..<100 { record = H.appending("stage.\(index)", to: record) }
        check(record.stages.count == H.maximumStages, "stages are bounded")
        check(H.trimmed(Array(repeating: ok, count: 20)).count == H.maximumLaunches, "launch history is bounded")

        // Persistence: a launch that never reaches ui.interactive is reported by the next one.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zag-launch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = ZagLaunchHistory(directory: folder, build: "10", system: "27.3")
        first.record("storage.begin")
        first.record("splash.video")
        first.record("splash.video-playing")
        let second = ZagLaunchHistory(directory: folder, build: "10", system: "27.3")
        check(second.previousLaunchSummary?.contains("splash.video-playing") == true, "persisted record survives a crash")
        check(!second.prefersCoreAnimationSplash, "one persisted failure keeps the video")
        second.record("splash.video")
        second.record("splash.video-playing")
        let third = ZagLaunchHistory(directory: folder, build: "10", system: "27.3")
        check(third.prefersCoreAnimationSplash, "two persisted failures select the Core Animation splash")
        third.record("splash.core-animation")
        third.record("ui.interactive")
        third.record("late.marker")
        let fourth = ZagLaunchHistory(directory: folder, build: "10", system: "27.3")
        check(fourth.previousLaunchSummary == nil && !fourth.prefersCoreAnimationSplash, "an interactive launch clears the fallback")
        let stored = (try? String(contentsOf: folder.appendingPathComponent("ZagStartup/launches.json"), encoding: .utf8)) ?? ""
        check(!stored.contains("late.marker"), "markers after ui.interactive are not stored")
        check(!stored.contains(NSUserName()) && !stored.contains("/"), "the record holds no names or paths")

        // Orientation policy.
        typealias O = ZagSplashOrientationPolicy
        let portrait = CGSize(width: 820, height: 1180), landscape = CGSize(width: 1180, height: 820)
        check(O.orientation(interfaceIsPortrait: true, size: portrait) == .portrait, "upright tall scene is portrait")
        check(O.orientation(interfaceIsPortrait: false, size: landscape) == .landscape, "landscape scene")
        check(O.orientation(interfaceIsPortrait: true, size: landscape) == .landscape, "a wide window on an upright display is not portrait")
        check(O.orientation(interfaceIsPortrait: nil, size: portrait) == .portrait, "unknown orientation falls back to shape")
        check(O.orientation(interfaceIsPortrait: true, size: .zero) == .unknown, "no size yet is unknown")

        check(O.next(.awaitingPortrait, requiresPortraitCheck: false, scene: .unknown, waitExpired: false) == .animated, "iPhone plays at once")
        check(O.next(.awaitingPortrait, requiresPortraitCheck: true, scene: .portrait, waitExpired: false) == .animated, "iPad in portrait plays")
        check(O.next(.awaitingPortrait, requiresPortraitCheck: true, scene: .landscape, waitExpired: false) == .awaitingPortrait, "iPad in landscape waits for the requested rotation")
        check(O.next(.awaitingPortrait, requiresPortraitCheck: true, scene: .unknown, waitExpired: false) == .awaitingPortrait, "iPad waits for its first geometry")
        check(O.next(.awaitingPortrait, requiresPortraitCheck: true, scene: .landscape, waitExpired: true) == .skip, "declined rotation skips the animation")
        check(O.next(.awaitingPortrait, requiresPortraitCheck: true, scene: .unknown, waitExpired: true) == .skip, "no geometry within the wait skips")
        check(O.next(.animated, requiresPortraitCheck: true, scene: .landscape, waitExpired: true) == .skip, "turning landscape mid-splash withdraws it")
        check(O.next(.animated, requiresPortraitCheck: true, scene: .portrait, waitExpired: true) == .animated, "portrait keeps playing after the wait")
        check(O.next(.skip, requiresPortraitCheck: true, scene: .portrait, waitExpired: false) == .skip, "skip is final")
        check(O.next(.skip, requiresPortraitCheck: false, scene: .portrait, waitExpired: false) == .skip, "skip is final on iPhone")
        check(O.maximumDuration > 5.05 + 0.31 && O.maximumDuration < 20, "watchdog outlasts the 5.04 s video and its fade, and is bounded")

        print(failures == 0 ? "All launch resilience tests passed" : "\(failures) launch resilience test(s) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
