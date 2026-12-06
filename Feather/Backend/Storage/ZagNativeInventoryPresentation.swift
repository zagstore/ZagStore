#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
import Combine
import CoreData
import Foundation
import UIKit

/// Display-only inventory. Installation and renewal retain their authoritative
/// read path when the user invokes an action.
@MainActor
final class ZagNativeInventoryPresentation {
    typealias Entry = ZagNativeAppInventory.Entry
    static let shared = ZagNativeInventoryPresentation()

    struct Snapshot: Sendable {
        var byBundle: [String: Entry] = [:]
        var byOriginal: [String: Entry] = [:]
        var pendingIDs: Set<String> = []

        func entry(installed: String?, original: String?) -> Entry? {
            installed.flatMap { byBundle[$0] } ?? original.flatMap { byOriginal[$0] }
        }

        nonisolated static func load(_ rows: [Row]) -> Snapshot {
            var snapshot = Snapshot()
            var ambiguous = Set<String>()
            for row in rows {
                guard !Task.isCancelled, let entry = ZagNativeAppInventory.readEntry(row.id) else { continue }
                if let bundle = row.bundle,
                   snapshot.byBundle[bundle] == nil ||
                   (snapshot.byBundle[bundle]?.pendingInstall != nil && entry.pendingInstall == nil) {
                    snapshot.byBundle[bundle] = entry
                }
                if entry.pendingInstall != nil { snapshot.pendingIDs.insert(entry.uuid) }
                let original = entry.installation.record.originalBundleIdentifier
                guard entry.pendingInstall == nil, !ambiguous.contains(original) else { continue }
                if snapshot.byOriginal.updateValue(entry, forKey: original) != nil {
                    snapshot.byOriginal.removeValue(forKey: original)
                    ambiguous.insert(original)
                }
            }
            return snapshot
        }
    }

    struct Row: Sendable {
        let id: String
        let bundle: String?
    }

    @Published private(set) var snapshot: Snapshot?
    private var observations = Set<AnyCancellable>()
    private var worker: Task<Void, Never>?
    private var revision = 0

    private init() {}

    func start() {
        guard observations.isEmpty else { return }
        ZagNativeAppInventory.changes.sink { [weak self] _ in self?.invalidate() }
            .store(in: &observations)
        // Core Data reports inserts, updates and deletions even when a caller
        // does not write a native inventory file.
        NotificationCenter.default.publisher(for: .NSManagedObjectContextObjectsDidChange,
                                              object: Storage.shared.context)
            .sink { [weak self] notification in
                let keys = [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey,
                            NSRefreshedObjectsKey, NSInvalidatedObjectsKey]
                if notification.userInfo?[NSInvalidatedAllObjectsKey] != nil ||
                   keys.contains(where: { key in
                       (notification.userInfo?[key] as? Set<NSManagedObject>)?.contains { $0 is Signed } == true
                   }) {
                    self?.invalidate()
                }
            }.store(in: &observations)
        NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.invalidate() }.store(in: &observations)
        invalidate()
    }

    private func invalidate() {
        revision += 1
        guard worker == nil else { return }
        worker = Task { [weak self] in await self?.refresh() }
    }

    private func refresh() async {
        defer { worker = nil }
        while !Task.isCancelled {
            // Collapse file and Core Data notifications from the same operation.
            try? await Task.sleep(nanoseconds: 30_000_000)
            let generation = revision
            let request = Signed.fetchRequest()
            guard let signed = try? Storage.shared.context.fetch(request) else { return }
            let rows = signed.compactMap { row in row.uuid.map { Row(id: $0, bundle: row.identifier) } }
            let load = Task.detached(priority: .utility) { Snapshot.load(rows) }
            let value = await load.value
            guard generation == revision else { continue }
            snapshot = value
            return
        }
    }
}
#endif
