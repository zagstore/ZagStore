import Foundation

@main
struct ZagTrollStoreLocalArchiveTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let storage = root.appendingPathComponent("copies", isDirectory: true)
        let source = root.appendingPathComponent("Example app.tipa")
        let bytes = Data([42, 0, 128, 255])
        try bytes.write(to: source)
        var count = 0
        func check(_ label: String, _ condition: Bool) {
            precondition(condition, "FAIL: \(label)")
            count += 1
            print("PASS: \(label)")
        }
        let first = try ZagTrollStoreLocalArchive.stage(source, under: storage)
        let second = try ZagTrollStoreLocalArchive.stage(source, under: storage)
        check("App-owned copy", first.url != source && first.url.deletingLastPathComponent().deletingLastPathComponent() == storage)
        check("Preserved bytes", try Data(contentsOf: first.url) == bytes)
        check("Preserved filename", first.url.lastPathComponent == source.lastPathComponent)
        check("Preserved TIPA type", first.typeIdentifier == "com.opa334.trollstore.tipa")
        check("Independent requests", first.url != second.url)
        check("Source unchanged", try Data(contentsOf: source) == bytes)
        try fm.removeItem(at: source)
        check("Stable copy after source disappears", try Data(contentsOf: first.url) == bytes)
        do {
            _ = try ZagTrollStoreLocalArchive.stage(source, under: storage)
            check("Missing source rejected", false)
        } catch {
            check("Missing source rejected", (error as? ZagTrollStoreArchive.Failure) == .unavailable)
        }
        // Storage: refuse before copying; one stale folder is purged, current ones kept.
        do {
            try ZagTrollStoreArchive.ensureSpace(for: 1_000, in: root, available: 1_000 + ZagTrollStoreArchive.spaceMargin - 1)
            check("Insufficient space refused", false)
        } catch {
            check("Insufficient space refused", (error as? ZagTrollStoreArchive.Failure) == .insufficientSpace)
        }
        try ZagTrollStoreArchive.ensureSpace(for: 1_000, in: root, available: 1_000 + ZagTrollStoreArchive.spaceMargin)
        check("Exactly enough space accepted", true)
        let old = first.url.deletingLastPathComponent()
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-ZagTrollStoreArchive.staleAge - 60)], ofItemAtPath: old.path)
        ZagTrollStoreArchive.purgeStale(under: storage)
        check("Stale staging folder purged", !fm.fileExists(atPath: old.path))
        check("Recent staging folder kept", fm.fileExists(atPath: second.url.path))
        check("Size counts the staged copy", ZagTrollStoreArchive.size(of: storage) >= Int64(bytes.count))
        let tooSmall = root.appendingPathComponent("plain.zip")
        try bytes.write(to: tooSmall)
        do { _ = try ZagTrollStoreArchive(url: tooSmall); check("Other types refused", false) }
        catch { check("Other types refused", (error as? ZagTrollStoreArchive.Failure) == .unsupportedType) }
        let empty = root.appendingPathComponent("empty.ipa")
        try Data().write(to: empty)
        do { _ = try ZagTrollStoreArchive(url: empty); check("Empty archive refused", false) }
        catch { check("Empty archive refused", (error as? ZagTrollStoreArchive.Failure) == .empty) }
        let link = root.appendingPathComponent("link.ipa")
        try fm.createSymbolicLink(at: link, withDestinationURL: second.url)
        do { _ = try ZagTrollStoreArchive(url: link); check("Symbolic link refused", false) }
        catch { check("Symbolic link refused", (error as? ZagTrollStoreArchive.Failure) == .unavailable) }
        // Release, not deletion: a sent copy may still be read by the receiving app.
        let released = root.appendingPathComponent("released", isDirectory: true)
        func folder(_ name: String, staged: Date) throws -> URL {
            let url = released.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try bytes.write(to: url.appendingPathComponent("Example.ipa"))
            try fm.setAttributes([.modificationDate: staged], ofItemAtPath: url.path)
            return url
        }
        let now = Date()
        let day = ZagTrollStoreArchive.staleAge, grace = ZagTrollStoreArchive.releaseGrace
        let justSent = try folder("just-sent", staged: now.addingTimeInterval(-day - 60))
        ZagTrollStoreArchive.release(justSent, now: now.addingTimeInterval(-grace + 60))
        let sentLongAgo = try folder("sent-long-ago", staged: now.addingTimeInterval(-2 * grace))
        ZagTrollStoreArchive.release(sentLongAgo, now: now.addingTimeInterval(-grace - 60))
        let active = try folder("active", staged: now.addingTimeInterval(-grace - 60))
        let abandoned = try folder("abandoned", staged: now.addingTimeInterval(-day - 60))
        let held = try folder("held", staged: now.addingTimeInterval(-day - 60))
        ZagTrollStoreArchive.release(held, now: now.addingTimeInterval(-day))
        check("Releasing deletes nothing", fm.fileExists(atPath: justSent.appendingPathComponent("Example.ipa").path))
        ZagTrollStoreArchive.purgeStale(under: released, keep: [held], now: now)
        check("Released copy kept within the grace period, however old the copy", fm.fileExists(atPath: justSent.path))
        check("Released copy purged after the grace period", !fm.fileExists(atPath: sentLongAgo.path))
        check("Unreleased copy kept past the grace period", fm.fileExists(atPath: active.path))
        check("Unreleased copy purged after a day", !fm.fileExists(atPath: abandoned.path))
        check("Held copy never purged", fm.fileExists(atPath: held.path))
        ZagTrollStoreArchive.reclaim(held)
        ZagTrollStoreArchive.purgeStale(under: released, now: now.addingTimeInterval(-day + 120))
        check("Reclaimed copy is in use again", fm.fileExists(atPath: held.path))
        ZagTrollStoreArchive.release(root.appendingPathComponent("missing", isDirectory: true))
        check("Releasing a missing folder creates nothing", !fm.fileExists(atPath: root.appendingPathComponent("missing").path))
        print("\(count)/24 local archive tests passed")
    }
}
