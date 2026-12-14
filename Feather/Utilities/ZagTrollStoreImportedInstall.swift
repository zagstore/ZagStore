import Foundation
import UIKit
import Zip

@MainActor
enum ZagTrollStoreImportedInstall {
    enum Failure: LocalizedError {
        case unavailable, protectedInstallation, missingApp, busy
        var errorDescription: String? {
            switch self {
            case .unavailable: return ZagAppLanguage.localized("Enable TrollStore in Signing Options first.")
            case .protectedInstallation: return ZagAppLanguage.localized("This route is for imported apps, not for replacing a managed Apple ID or certificate installation. Use the original signing method for that app.")
            case .missingApp: return ZagAppLanguage.localized("The original imported app is unavailable.")
            case .busy: return ZagAppLanguage.localized("Finish the current TrollStore handoff first.")
            }
        }
    }
    private static var preparing = false

    /// No signing or install receipt. The source app remains in Imports.
    /// The external installer controls the final confirmation and outcome.
    static func present(_ app: AppInfoPresentable, knownInstalled: Bool = false,
                        checkpoint: @escaping @MainActor () throws -> Void = {}) async throws {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard ZagTrollStorePreference.enabled else { throw Failure.unavailable }
        guard ZagTrollStorePreference.allowsHandoff(enabled: true, signed: app.isSigned, knownInstalled: knownInstalled) else {
            throw Failure.protectedInstallation
        }
        guard !preparing else { throw Failure.busy }
        guard let source = Storage.shared.getAppDirectory(for: app), source.pathExtension.lowercased() == "app" else { throw Failure.missingApp }
        preparing = true
        defer { preparing = false }
        try checkpoint()
        let held = ZagTrollStoreHandoff.shared.heldFolder.map { [$0] } ?? []
        // Work only with a URL snapshot off the main actor, not Core Data.
        let archive = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("ZagTrollStorePackages", isDirectory: true)
            ZagTrollStoreArchive.purgeStale(under: root, keep: held)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            // The copy and the archive made from it exist together until the copy is removed.
            try ZagTrollStoreArchive.ensureSpace(for: 2 * ZagTrollStoreArchive.size(of: source), in: root)
            let work = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let payload = work.appendingPathComponent("Payload", isDirectory: true)
            do {
                try fm.createDirectory(at: payload, withIntermediateDirectories: true)
                try fm.copyItem(at: source, to: payload.appendingPathComponent(source.lastPathComponent))
                let zip = work.appendingPathComponent("Archive.zip")
                let ipa = work.appendingPathComponent("Archive.ipa")
                try Zip.zipFiles(paths: [payload], zipFilePath: zip, password: nil, compression: .NoCompression, progress: nil)
                try fm.moveItem(at: zip, to: ipa)
                try fm.removeItem(at: payload)
                try ZagIPAArchiveSafety.validate(ipa)
                return try ZagTrollStoreArchive(url: ipa)
            } catch {
                try? fm.removeItem(at: work)
                throw error
            }
        }.value
        do {
            try checkpoint()
            try Task.checkCancellation()
            guard let presenter = UIApplication.topViewController(), let view = presenter.viewIfLoaded else {
                throw ZagTrollStoreHandoff.Failure.presenterUnavailable
            }
            // The single-use copy is released when the handoff ends; a later purge removes it.
            try ZagTrollStoreHandoff.shared.present(archive, from: view, folder: archive.url.deletingLastPathComponent())
        } catch {
            // Nothing was presented, so nothing can be reading the copy.
            try? FileManager.default.removeItem(at: archive.url.deletingLastPathComponent())
            throw error
        }
        #else
        throw Failure.unavailable
        #endif
    }
}
