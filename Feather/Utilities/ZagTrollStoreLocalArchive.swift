import Foundation

/// Copies an explicitly selected file to app-owned storage. The external
/// importer receives a stable file, not a security-scoped provider URL.
/// Each request has a separate directory; never replace an earlier handoff.
enum ZagTrollStoreLocalArchive {
    static func stage(_ source: URL, under root: URL, keep: [URL] = []) throws -> ZagTrollStoreArchive {
        let original = try ZagTrollStoreArchive(url: source)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        ZagTrollStoreArchive.purgeStale(under: root, keep: keep)
        try ZagTrollStoreArchive.ensureSpace(for: ZagTrollStoreArchive.size(of: original.url), in: root)
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            let target = folder.appendingPathComponent(original.url.lastPathComponent)
            try fm.copyItem(at: original.url, to: target)
            return try ZagTrollStoreArchive(url: target)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
}
