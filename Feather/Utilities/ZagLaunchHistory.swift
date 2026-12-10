import Foundation

/// A bounded, local-only record of how far the last few launches got, so a
/// launch that dies before the interface is interactive (a crash, a watchdog
/// termination) leaves evidence that the next launch can report in the logs.
///
/// Only fixed stage names (the ZagStartupDiagnostics markers), the app build
/// and the OS version are kept. No account, certificate, pairing, device
/// identifier, path or URL is recorded, and nothing is transmitted.
struct ZagLaunchRecord: Codable, Equatable {
    var build: String
    var system: String
    var stages: [String] = []
}

enum ZagLaunchHistoryPolicy {
    static let maximumLaunches = 6
    static let maximumStages = 40
    /// Marks the launch as having reached the interactive interface.
    static let interactiveStage = "ui.interactive"
    /// The app left the foreground; an end after this is not a launch failure.
    static let backgroundStage = "app.background"
    /// Stages of the cinematic video path ("splash.video", then
    /// "splash.video-playing" once playback starts).
    static let videoStagePrefix = "splash.video"
    /// Consecutive failed launches during the video before the next launch
    /// uses the existing Core Animation splash instead.
    static let videoFailureLimit = 2

    static func appending(_ stage: String, to record: ZagLaunchRecord) -> ZagLaunchRecord {
        var record = record
        if record.stages.count < maximumStages { record.stages.append(stage) }
        return record
    }

    /// A launch that ended before it became interactive while still in the foreground.
    static func endedEarly(_ record: ZagLaunchRecord) -> Bool {
        !record.stages.contains(interactiveStage) && !record.stages.contains(backgroundStage)
    }

    /// The most recent earlier launches of this build that ended while the
    /// cinematic video was the last thing on screen, newest first, unbroken.
    static func videoFailureStreak(_ previous: [ZagLaunchRecord], build: String) -> Int {
        var streak = 0
        for record in previous.reversed() {
            guard record.build == build, endedEarly(record),
                  record.stages.last(where: { $0.hasPrefix("splash.") })?.hasPrefix(videoStagePrefix) == true else { break }
            streak += 1
        }
        return streak
    }

    static func prefersCoreAnimationSplash(_ previous: [ZagLaunchRecord], build: String) -> Bool {
        videoFailureStreak(previous, build: build) >= videoFailureLimit
    }

    /// One log line describing the previous launch, if it ended early.
    static func previousLaunchSummary(_ previous: [ZagLaunchRecord]) -> String? {
        guard let last = previous.last, endedEarly(last) else { return nil }
        let stage = last.stages.last ?? "none"
        let trail = last.stages.suffix(6).joined(separator: " > ")
        return "Previous launch (build \(last.build), iOS \(last.system)) ended before the interface was interactive. Last stage: \(stage). Recent stages: \(trail)"
    }

    static func trimmed(_ launches: [ZagLaunchRecord]) -> [ZagLaunchRecord] {
        Array(launches.suffix(maximumLaunches))
    }
}

final class ZagLaunchHistory {
    static let shared = ZagLaunchHistory()

    private let lock = NSLock()
    private let url: URL?
    private let previous: [ZagLaunchRecord]
    private var current: ZagLaunchRecord

    init(directory: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
         build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
         system: String = ProcessInfo.processInfo.operatingSystemVersionString) {
        let folder = directory?.appendingPathComponent("ZagStartup", isDirectory: true)
        url = folder?.appendingPathComponent("launches.json")
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let stored = url.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([ZagLaunchRecord].self, from: $0) } ?? []
        previous = ZagLaunchHistoryPolicy.trimmed(stored)
        current = ZagLaunchRecord(build: build, system: system)
        save()
    }

    var previousLaunchSummary: String? { ZagLaunchHistoryPolicy.previousLaunchSummary(previous) }

    var prefersCoreAnimationSplash: Bool {
        ZagLaunchHistoryPolicy.prefersCoreAnimationSplash(previous, build: current.build)
    }

    func record(_ stage: String) {
        lock.lock()
        defer { lock.unlock() }
        // Later markers after the interactive point add nothing to a launch record.
        guard !current.stages.contains(ZagLaunchHistoryPolicy.interactiveStage)
              || stage == ZagLaunchHistoryPolicy.backgroundStage,
              current.stages.last != stage else { return }
        current = ZagLaunchHistoryPolicy.appending(stage, to: current)
        save()
    }

    private func save() {
        guard let url,
              let data = try? JSONEncoder().encode(ZagLaunchHistoryPolicy.trimmed(previous + [current])) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
