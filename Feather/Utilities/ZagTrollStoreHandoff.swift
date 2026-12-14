import Foundation

/// A user-selected or previously downloaded local archive. This checks file
/// availability/type only; callers retain their existing IPA structural checks.
/// No signing credentials, bundle mutations or privileged operations are needed.
struct ZagTrollStoreArchive: Equatable, Sendable {
    enum Failure: Error, LocalizedError, Equatable {
        case notLocal, unsupportedType, unavailable, empty, insufficientSpace
        var errorDescription: String? {
            switch self {
            case .notLocal: return ZagAppLanguage.localized("Choose a local app archive first.")
            case .unsupportedType: return ZagAppLanguage.localized("Choose an IPA or TIPA file.")
            case .unavailable: return ZagAppLanguage.localized("The app archive is unavailable.")
            case .empty: return ZagAppLanguage.localized("The app archive is empty.")
            case .insufficientSpace: return ZagAppLanguage.localized("There isn’t enough free storage to prepare this app. Free some space and try again.")
            }
        }
    }

    /// Staged copies are single-use: a copy older than this is never needed again.
    static let staleAge: TimeInterval = 24 * 60 * 60
    /// A released copy may still be read by the app it was sent to; it is kept at
    /// least this long after release.
    static let releaseGrace: TimeInterval = 15 * 60
    static let releaseMarker = ".released"
    /// Room kept free beyond the copy itself.
    static let spaceMargin: Int64 = 64 * 1024 * 1024

    /// Refuses before copying when the volume can't hold `bytes` plus a margin.
    static func ensureSpace(for bytes: Int64, in directory: URL,
                            available: Int64? = nil) throws {
        let free = available ?? (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        // Unknown capacity is not a refusal; the copy itself still fails safely.
        if let free, free < bytes + spaceMargin { throw Failure.insufficientSpace }
    }

    /// Marks a staging folder as no longer needed by Zag Store. Nothing is deleted
    /// now: the receiving app may still be reading the archive. A later purge
    /// removes it once `releaseGrace` has passed.
    static func release(_ folder: URL, now: Date = Date()) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return }
        let marker = folder.appendingPathComponent(releaseMarker)
        guard fm.createFile(atPath: marker.path, contents: nil) else { return }
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: marker.path)
    }

    /// Takes a released folder back into use (the same copy is opened again).
    static func reclaim(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(releaseMarker))
    }

    /// Removes staging folders (one per request) under `root`, except those in
    /// `keep`: released ones once `releaseGrace` has passed since their release,
    /// any other (left by an interrupted handoff) after `staleAge`.
    static func purgeStale(under root: URL, keep: [URL] = [], now: Date = Date()) {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                         options: [.skipsHiddenFiles]) else { return }
        let kept = Set(keep.map(\.standardizedFileURL))
        func modified(_ url: URL) -> Date? {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
        for folder in folders where !kept.contains(folder.standardizedFileURL) {
            let marker = folder.appendingPathComponent(releaseMarker)
            let expired = fm.fileExists(atPath: marker.path)
                ? now.timeIntervalSince(modified(marker) ?? .distantPast) > releaseGrace
                : now.timeIntervalSince(modified(folder) ?? .distantPast) > staleAge
            if expired { try? fm.removeItem(at: folder) }
        }
    }

    /// Total size of a file or directory tree, without following links.
    static func size(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in walker {
            guard let v = try? item.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
        }
        return total
    }

    let url: URL
    let typeIdentifier: String

    init(url: URL) throws {
        guard url.isFileURL else { throw Failure.notLocal }
        let type: String
        switch url.pathExtension.lowercased() {
        case "ipa": type = "com.apple.itunes.ipa"
        case "tipa": type = "com.opa334.trollstore.tipa"
        default: throw Failure.unsupportedType
        }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard let values, values.isRegularFile == true,
              values.isSymbolicLink == false,
              FileManager.default.isReadableFile(atPath: url.path),
              let size = values.fileSize else { throw Failure.unavailable }
        guard size > 0 else { throw Failure.empty }
        self.url = url
        self.typeIdentifier = type
    }
}

#if canImport(UIKit) && os(iOS) && !targetEnvironment(macCatalyst)
import UIKit

/// Open In is an explicit user-controlled handoff. It does not prove that the
/// recipient is installed, jailbroken, or that an installation has completed.
/// Keep the source archive available until the external importer finishes.
@MainActor
final class ZagTrollStoreHandoff: NSObject, UIDocumentInteractionControllerDelegate {
    static let shared = ZagTrollStoreHandoff()

    enum Failure: Error, LocalizedError {
        case noImporter, presenterUnavailable, busy
        var errorDescription: String? {
            switch self {
            case .noImporter: return ZagAppLanguage.localized("No compatible app importer is available. Make sure TrollStore or TrollStore Lite is installed.")
            case .presenterUnavailable: return ZagAppLanguage.localized("Return to Zag Store and try again.")
            case .busy: return ZagAppLanguage.localized("Finish the current app handoff first.")
            }
        }
    }

    private var controller: UIDocumentInteractionController?
    private var sending = false
    private var presentedAt = Date.distantPast
    /// The staging folder this handoff owns, and whether it is kept when nothing was sent.
    private var owned: (folder: URL, keepIfUnsent: Bool)?
    /// Controllers of ended handoffs, kept for the release grace period: dropping
    /// the last reference must not cancel a send the system is still completing.
    private var retired: [(controller: UIDocumentInteractionController, ended: Date)] = []
    /// The staging folder of the handoff in progress, which a purge must keep.
    var heldFolder: URL? { owned?.folder }
    /// A receiving app that never reports the end of a send must not block later handoffs.
    private static let abandonAfter: TimeInterval = 120
    private override init() { super.init() }

    /// Presents the system document importer chooser. A true return from UIKit
    /// means only that the chooser was presented, never that an app installed.
    /// `folder` is the archive's staging folder, released when the handoff ends
    /// (unless nothing was sent and `keepIfUnsent`), and deleted only by a later purge.
    func present(_ archive: ZagTrollStoreArchive, from view: UIView,
                 folder: URL? = nil, keepIfUnsent: Bool = false) throws {
        if controller != nil, Date().timeIntervalSince(presentedAt) > Self.abandonAfter {
            // Frees the chooser for a new handoff only: the copy and the controller
            // stay, in case the earlier send is still in progress.
            end(sent: sending)
        }
        guard controller == nil else { throw Failure.busy }
        guard view.window != nil else { throw Failure.presenterUnavailable }
        let document = UIDocumentInteractionController(url: archive.url)
        document.uti = archive.typeIdentifier
        document.name = archive.url.lastPathComponent
        document.delegate = self
        controller = document
        sending = false
        presentedAt = Date()
        let anchor = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        guard document.presentOpenInMenu(from: anchor, in: view, animated: true) else {
            controller = nil
            throw Failure.noImporter
        }
        if let folder { ZagTrollStoreArchive.reclaim(folder) }
        owned = folder.map { ($0, keepIfUnsent) }
    }

    /// Never deletes: UIKit doesn't reliably order the menu's dismissal against
    /// the start of a send, and the receiving app may read the archive after
    /// the send ends. The copy is only released (see `purgeStale`).
    private func end(sent: Bool) {
        if let owned, sent || !owned.keepIfUnsent { ZagTrollStoreArchive.release(owned.folder) }
        let now = Date()
        retired.removeAll { now.timeIntervalSince($0.ended) > ZagTrollStoreArchive.releaseGrace }
        if let controller { retired.append((controller, now)) }
        owned = nil
        sending = false
        controller = nil
    }

    func documentInteractionController(_ controller: UIDocumentInteractionController,
                                       willBeginSendingToApplication application: String?) {
        guard self.controller === controller else { return }
        sending = true
    }

    func documentInteractionController(_ controller: UIDocumentInteractionController,
                                       didEndSendingToApplication application: String?) {
        guard self.controller === controller else { return }
        // The receiving app now holds its own copy (its Inbox).
        end(sent: true)
    }

    func documentInteractionControllerDidDismissOpenInMenu(_ controller: UIDocumentInteractionController) {
        guard self.controller === controller, !sending else { return }
        end(sent: false)
    }
}
#endif
