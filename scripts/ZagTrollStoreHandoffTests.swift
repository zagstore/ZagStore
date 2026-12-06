import Foundation

@main
struct ZagTrollStoreHandoffTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var count = 0
        func check(_ name: String, _ condition: Bool) {
            guard condition else { fatalError("FAIL: \(name)") }
            count += 1
            print("PASS: \(name)")
        }
        func reject(_ name: String, _ url: URL, _ expected: ZagTrollStoreArchive.Failure) {
            do { _ = try ZagTrollStoreArchive(url: url); check(name, false) }
            catch { check(name, (error as? ZagTrollStoreArchive.Failure) == expected) }
        }
        let ipa = root.appendingPathComponent("Demo app.IPA")
        let tipa = root.appendingPathComponent("Demo.tipa")
        let other = root.appendingPathComponent("Demo.zip")
        let empty = root.appendingPathComponent("Empty.ipa")
        let folder = root.appendingPathComponent("Folder.ipa")
        let symlink = root.appendingPathComponent("Link.ipa")
        // Dummy bytes, not a real IPA. These tests exercise the handoff model only.
        for path in [ipa, tipa, other] { try Data([1, 2, 3]).write(to: path) }
        try Data().write(to: empty)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: ipa)
        check("IPA document type, spaces and uppercase extension", try ZagTrollStoreArchive(url: ipa).typeIdentifier == "com.apple.itunes.ipa")
        check("TIPA document type", try ZagTrollStoreArchive(url: tipa).typeIdentifier == "com.opa334.trollstore.tipa")
        check("Preserve original archive URL", try ZagTrollStoreArchive(url: ipa).url == ipa)
        reject("Unsupported extension", other, .unsupportedType)
        reject("Empty file", empty, .empty)
        reject("Missing file", root.appendingPathComponent("Missing.ipa"), .unavailable)
        reject("Directory", folder, .unavailable)
        reject("Symbolic link", symlink, .unavailable)
        reject("Remote URL", URL(string: "https://example.invalid/demo.ipa")!, .notLocal)
        print("\(count)/9 handoff model tests passed")
    }
}
