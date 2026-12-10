import Combine
import CoreData
import Foundation
import UIKit

/// Display values only. Install and retry actions still validate their files
/// and select the authoritative Core Data record at tap time.
@MainActor
final class ZagRepositoryRowInventory {
    static let shared = ZagRepositoryRowInventory()
    static let certificateReceiptChanged = Notification.Name("ZagRepositoryRowCertificateReceiptChanged")

    struct SignedValue: Equatable, Sendable {
        let uuid: String?
        let version: String?
        let build: String?
        let expiration: Date?
    }

    struct ImportedValue: Equatable, Sendable {
        let bundle: String?
        let version: String?
    }

    struct Snapshot: Sendable {
        var signed: [String: [SignedValue]] = [:]
        var imported: [String: ImportedValue] = [:]
    }

    private struct SignedInput: Sendable {
        let bundle: String
        let uuid: String?
        let version: String?
        let hasCertificate: Bool
        let certificateExpiration: Date?
    }

    private struct ImportedInput: Sendable {
        let uuid: String
        let value: ImportedValue
    }

    @Published private(set) var snapshot: Snapshot?
    private var observations = Set<AnyCancellable>()
    private var revision = 0
    private var worker: Task<Void, Never>?

    private init() {}

    func start() {
        guard observations.isEmpty else { return }
        NotificationCenter.default.publisher(for: .NSManagedObjectContextObjectsDidChange,
                                              object: Storage.shared.context)
            .sink { [weak self] notification in
                let keys = [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey,
                            NSRefreshedObjectsKey, NSInvalidatedObjectsKey]
                if notification.userInfo?[NSInvalidatedAllObjectsKey] != nil ||
                    keys.contains(where: { key in
                        (notification.userInfo?[key] as? Set<NSManagedObject>)?.contains {
                            $0 is Signed || $0 is Imported || $0 is CertificatePair
                        } == true
                    }) {
                    self?.invalidate()
                }
            }.store(in: &observations)
        for name in [Self.certificateReceiptChanged, UIApplication.protectedDataDidBecomeAvailableNotification] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.invalidate() }
                .store(in: &observations)
        }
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
            try? await Task.sleep(nanoseconds: 30_000_000)
            let generation = revision
            let context = Storage.shared.context
            let signedRequest: NSFetchRequest<Signed> = Signed.fetchRequest()
            signedRequest.relationshipKeyPathsForPrefetching = ["certificate"]
            let signed = (try? context.fetch(signedRequest)) ?? []
            let importedRequest: NSFetchRequest<Imported> = Imported.fetchRequest()
            let imported = (try? context.fetch(importedRequest)) ?? []
            let signedInputs = signed.compactMap { row in
                row.identifier.map {
                    SignedInput(bundle: $0, uuid: row.uuid, version: row.version,
                                hasCertificate: row.certificate != nil, certificateExpiration: row.certificate?.expiration)
                }
            }
            let importedInputs = imported.compactMap { row in
                row.uuid.map { ImportedInput(uuid: $0, value: ImportedValue(bundle: row.identifier, version: row.version)) }
            }
            let load = Task.detached(priority: .utility) { Self.load(signedInputs, importedInputs) }
            let value = await load.value
            guard generation == revision else { continue }
            snapshot = value
            return
        }
    }

    private nonisolated static func load(_ signed: [SignedInput], _ imported: [ImportedInput]) -> Snapshot {
        var result = Snapshot()
        for row in signed {
            var build: String?
            var expiration = row.certificateExpiration
            if let id = row.uuid, UUID(uuidString: id) != nil {
                let directory = FileManager.default.signed(id)
                if let appURL = appDirectory(in: directory) {
                    build = Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
                }
                if row.hasCertificate,
                   let data = try? Data(contentsOf: ZagCertificateProfileReceipt.location(in: directory)),
                   let receipt = try? JSONDecoder().decode(ZagCertificateProfileReceipt.self, from: data) {
                    expiration = receipt.effectiveExpiration
                }
            }
            result.signed[row.bundle, default: []].append(
                SignedValue(uuid: row.uuid, version: row.version, build: build, expiration: expiration)
            )
        }
        for row in imported where result.imported[row.uuid] == nil {
            guard UUID(uuidString: row.uuid) != nil,
                  appDirectory(in: FileManager.default.unsigned(row.uuid)) != nil else { continue }
            result.imported[row.uuid] = row.value
        }
        return result
    }

    private nonisolated static func appDirectory(in directory: URL) -> URL? {
        let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )
        return entries?.first { $0.pathExtension == "app" }
    }
}
