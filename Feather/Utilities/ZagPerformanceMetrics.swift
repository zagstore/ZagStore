//
//  ZagPerformanceMetrics.swift
//  Feather
//
//  Opt-in, local-only performance samples. No app names, repository URLs,
//  identities, or device identifiers are collected or transmitted.
//

import Foundation
import Combine
import SwiftUI
import UIKit

enum ZagPerformanceSettings {
    static let enabledKey = "ZagStore.performanceMetricsEnabled"
    static let samplesKey = "ZagStore.performanceMetrics.v1"
}

enum ZagPerformanceCategory: String, CaseIterable, Codable, Sendable {
    case launchInteractive
    case launchSources
    case sourcesRefresh
    case repositoriesFetch
    case repositoryOrigins
    case repositoryInventory
    case updateReconciliation
    case appsListPreparation
    case gamesCatalogueIndex
    case todayIndex
    case promotionalArtwork
    case catalogueLookup
    case featuredArtwork
    case galleryFirst
    case galleryComplete
    case previewFullResolution
    case galleryScroll
    case tabSwitchCold
    case tabSwitchWarm
    case selfUpdateStage

    var title: String {
        switch self {
        case .launchInteractive: return "Launch → Interactive"
        case .launchSources: return "Launch → Sources"
        case .sourcesRefresh: return ZagAppLanguage.localized("Repositories Refresh")
        case .repositoriesFetch: return ZagAppLanguage.localized("Repositories Fetch + Decode")
        case .repositoryOrigins: return ZagAppLanguage.localized("Repository Origin Reconciliation")
        case .repositoryInventory: return ZagAppLanguage.localized("Installed Apps + Updates")
        case .updateReconciliation: return ZagAppLanguage.localized("Update Reconciliation (CPU)")
        case .appsListPreparation: return ZagAppLanguage.localized("Apps List Preparation")
        case .gamesCatalogueIndex: return ZagAppLanguage.localized("Games Catalogue Index")
        case .todayIndex: return ZagAppLanguage.localized("Today Discovery Index")
        case .promotionalArtwork: return ZagAppLanguage.localized("Promotional Artwork")
        case .catalogueLookup: return ZagAppLanguage.localized("Apple Catalogue")
        case .featuredArtwork: return ZagAppLanguage.localized("Featured Artwork")
        case .galleryFirst: return "First 3 Screenshots"
        case .galleryComplete: return ZagAppLanguage.localized("Screenshot Gallery")
        case .previewFullResolution: return ZagAppLanguage.localized("Full-Resolution Preview")
        case .galleryScroll: return ZagAppLanguage.localized("Screenshot Scrolling")
        case .tabSwitchCold: return ZagAppLanguage.localized("Tab Switch (First Visit)")
        case .tabSwitchWarm: return ZagAppLanguage.localized("Tab Switch (Revisit)")
        case .selfUpdateStage: return ZagAppLanguage.localized("Software Update Stage")
        }
    }
}

struct ZagPerformanceSample: Identifiable, Codable, Sendable {
    let id: UUID
    let date: Date
    let category: ZagPerformanceCategory
    let milliseconds: Double
    let result: String
    let longFrameGaps: Int?

    init(
        category: ZagPerformanceCategory,
        milliseconds: Double,
        result: String = "",
        longFrameGaps: Int? = nil
    ) {
        self.id = UUID()
        self.date = Date()
        self.category = category
        self.milliseconds = milliseconds
        self.result = result
        self.longFrameGaps = longFrameGaps
    }
}

@MainActor
final class ZagPerformanceMonitor: ObservableObject {
    static let shared = ZagPerformanceMonitor()

    @Published private(set) var samples: [ZagPerformanceSample] = []

    // Disk writes do not run on the main/UI thread.
    private let persistenceQueue = DispatchQueue(
        label: "ZagStore.PerformanceMetricsStorage",
        qos: .utility
    )
    private var launchUptime: TimeInterval?
    private var didRecordInteractive = false
    private var didRecordSources = false

    private init() {
        if let stored = UserDefaults.standard.data(forKey: ZagPerformanceSettings.samplesKey),
           let restored = try? JSONDecoder().decode([ZagPerformanceSample].self, from: stored) {
            samples = Array(restored.prefix(120))
        }
    }

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: ZagPerformanceSettings.enabledKey)
    }

    static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    func markLaunchStarted(at time: TimeInterval) {
        guard isEnabled, launchUptime == nil else { return }
        launchUptime = time
    }

    func markInteractive() {
        guard !didRecordInteractive, let launchUptime else { return }
        didRecordInteractive = true
        record(.launchInteractive, since: launchUptime)
    }

    func markSourcesCompleted() {
        guard !didRecordSources, let launchUptime else { return }
        didRecordSources = true
        record(.launchSources, since: launchUptime)
    }

    func record(
        _ category: ZagPerformanceCategory,
        since start: TimeInterval,
        result: String = "",
        longFrameGaps: Int? = nil
    ) {
        guard isEnabled else { return }
        let duration = max(0, (Self.now() - start) * 1000)
        guard duration.isFinite, duration < 600_000 else { return }
        let sample = ZagPerformanceSample(
            category: category,
            milliseconds: duration,
            result: result,
            longFrameGaps: longFrameGaps
        )
        samples.insert(sample, at: 0)
        if samples.count > 120 {
            samples.removeLast(samples.count - 120)
        }
        persist()
    }

    func clear() {
        samples.removeAll()
        // Serializes clear after any previously enqueued writes.
        persist()
    }

    private func persist() {
        let snapshot = samples
        persistenceQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            UserDefaults.standard.set(data, forKey: ZagPerformanceSettings.samplesKey)
        }
    }

    func report() -> String {
        var lines = [
            "Zag Store Performance Diagnostics",
            "Local-only measurements. Durations are in milliseconds.",
            "Samples: \(samples.count)",
            ""
        ]
        for category in ZagPerformanceCategory.allCases {
            let allSamples = samples.filter { $0.category == category }
            let measured = allSamples.filter {
                category != .previewFullResolution || $0.result == "loaded"
            }
            let values = measured.map(\.milliseconds).sorted()
            if values.isEmpty {
                if !allSamples.isEmpty {
                    lines.append("\(category.title): 0 uncached loads, \(allSamples.count) prefetched/unavailable samples")
                }
                continue
            }
            let middle = values.count / 2
            let median = values.count.isMultiple(of: 2)
                ? (values[middle - 1] + values[middle]) / 2
                : values[middle]
            let p95Index = min(values.count - 1, Int(ceil(Double(values.count) * 0.95)) - 1)
            let p95 = values[p95Index]
            let suffix = category == .previewFullResolution
                ? ", \(allSamples.count - measured.count) prefetched/unavailable" : ""
            lines.append("\(category.title): n=\(values.count), median=\(Int(median.rounded()))ms, p95=\(Int(p95.rounded()))ms\(suffix)")
        }
        lines.append("")
        for sample in samples {
            let gapText = sample.longFrameGaps.map { ", >50ms gaps=\($0)" } ?? ""
            lines.append("\(sample.date.formatted(date: .numeric, time: .standard)) | \(sample.category.title) | \(Int(sample.milliseconds))ms | \(sample.result)\(gapText)")
        }
        return lines.joined(separator: "\n")
    }
}

// Only samples while the gallery is scrolling. This is a frame-gap proxy,
// NOT a precise FPS or compositor dropped-frame count.
@MainActor
final class ZagGalleryScrollFrameSampler: NSObject, ObservableObject {
    private var displayLink: CADisplayLink?
    private var startUptime: TimeInterval = 0
    private var previousTimestamp: CFTimeInterval?
    private var longFrameGaps = 0

    func start() {
        guard ZagPerformanceMonitor.shared.isEnabled, displayLink == nil else { return }
        startUptime = ZagPerformanceMonitor.now()
        previousTimestamp = nil
        longFrameGaps = 0
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        if let previousTimestamp,
           link.timestamp - previousTimestamp > 0.050 {
            longFrameGaps += 1
        }
        previousTimestamp = link.timestamp
    }

    func stop() {
        guard let link = displayLink else { return }
        link.invalidate()
        displayLink = nil
        guard ZagPerformanceMonitor.now() - startUptime > 0.15 else { return }
        ZagPerformanceMonitor.shared.record(
            .galleryScroll,
            since: startUptime,
            result: "scroll interval",
            longFrameGaps: longFrameGaps
        )
    }
}

// One sample per Software Update stage (download, verification, signing,
// transfer, installation): its duration, frame gaps over 50 ms and the longest
// gap, so a main-thread stall can be attributed to the stage that caused it.
// Same frame-gap proxy as the gallery sampler; idle unless metrics are on.
@MainActor
final class ZagUpdateStageFrameSampler: NSObject, ObservableObject {
    private var displayLink: CADisplayLink?
    private var stage: String?
    private var startUptime: TimeInterval = 0
    private var previousTimestamp: CFTimeInterval?
    private var longFrameGaps = 0
    private var longestGap: CFTimeInterval = 0

    func enter(_ next: String?) {
        guard next != stage else { return }
        finishStage()
        guard let next, ZagPerformanceMonitor.shared.isEnabled else { return }
        stage = next
        startUptime = ZagPerformanceMonitor.now()
        previousTimestamp = nil
        longFrameGaps = 0
        longestGap = 0
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        if let previousTimestamp {
            let gap = link.timestamp - previousTimestamp
            if gap > 0.050 { longFrameGaps += 1 }
            longestGap = max(longestGap, gap)
        }
        previousTimestamp = link.timestamp
    }

    private func finishStage() {
        displayLink?.invalidate()
        displayLink = nil
        guard let finished = stage else { return }
        stage = nil
        ZagPerformanceMonitor.shared.record(
            .selfUpdateStage,
            since: startUptime,
            result: "\(finished), longest frame \(Int((longestGap * 1000).rounded()))ms",
            longFrameGaps: longFrameGaps
        )
    }
}

struct ZagGalleryScrollMetricsModifier: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @StateObject private var sampler = ZagGalleryScrollFrameSampler()

    @ViewBuilder
    func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        if #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase in
                    if phase.isScrolling {
                        sampler.start()
                    } else {
                        sampler.stop()
                    }
                }
                .onDisappear { sampler.stop() }
        } else {
            content
        }
    }
}

/// Times a dock tap to the first frame drawn after it: the main-thread work
/// of switching (page bodies, layout, appear handlers), cold or warm.
@MainActor
enum ZagTabSwitchProbe {
    private static var visited: Set<String> = []
    private static var link: CADisplayLink?
    private static var target: Target?

    private final class Target: NSObject {
        let startedAt: TimeInterval
        let tab: String
        let cold: Bool
        init(startedAt: TimeInterval, tab: String, cold: Bool) {
            self.startedAt = startedAt; self.tab = tab; self.cold = cold
        }
        @objc func frame(_ link: CADisplayLink) {
            link.invalidate()
            MainActor.assumeIsolated {
                ZagPerformanceMonitor.shared.record(cold ? .tabSwitchCold : .tabSwitchWarm, since: startedAt, result: tab)
                ZagTabSwitchProbe.link = nil
                ZagTabSwitchProbe.target = nil
            }
        }
    }

    /// The launch page counts as visited.
    static func markVisited(_ tab: String) { visited.insert(tab) }

    /// The selected tab, for main-thread stall logs.
    private(set) static var currentTab = ""

    static func selectionWillChange(from old: String, to new: String) {
        currentTab = new
        let cold = visited.insert(new).inserted
        guard old != new, ZagPerformanceMonitor.shared.isEnabled else { return }
        link?.invalidate()
        let target = Target(startedAt: ZagPerformanceMonitor.now(), tab: new, cold: cold)
        let link = CADisplayLink(target: target, selector: #selector(Target.frame(_:)))
        // Added on the next turn, so the first callback is the frame that
        // shows the new page, not one already in flight.
        DispatchQueue.main.async { link.add(to: .main, forMode: .common) }
        self.target = target
        self.link = link
    }
}
