import Foundation

// Verifies a feed produced by translation-feed.py with the app's own implementation.
// Usage: interop <envelope> <base64 public key> <key id> <artifact directory> <Localizations directory>
@main
struct TranslationFeedInterop {
    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data(("FAIL: " + message + "\n").utf8))
        exit(1)
    }

    static func englishKeys(_ directory: URL) -> Set<String> {
        guard let text = try? String(contentsOf: directory.appendingPathComponent("en.lproj/Localizable.strings"), encoding: .utf8),
              let entries = text.propertyListFromStringsFileFormat() as [String: String]? else { fail("cannot read English catalogue") }
        return Set(entries.keys)
    }

    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 6 else { fail("usage: interop <envelope> <public key> <key id> <artifacts> <Localizations>") }
        let feed = URL(string: "https://zagstore.app/translations/loader/v1.json")!
        let keyring = DesktopTranslationKeyring(base64: [arguments[3]: arguments[2]])
        guard keyring.isConfigured else { fail("invalid public key") }
        let keys = englishKeys(URL(fileURLWithPath: arguments[5]))
        let source = DesktopSourceCatalog.identifier(keys)
        do {
            let envelope = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
            let (bytes, keyID) = try DesktopTranslationFeed.verifyEnvelope(envelope, keyring: keyring)
            let manifest = try DesktopTranslationFeed.parseManifest(bytes, sourceKeyCount: keys.count)
            guard manifest.sourceCatalogs.contains(source) else { fail("manifest does not cover this interface revision") }
            for entry in manifest.entries {
                let url = try DesktopTranslationFeed.artifactURL(entry.path, feed: feed)
                let data = try Data(contentsOf: URL(fileURLWithPath: arguments[4]).appendingPathComponent(entry.path))
                let artifact = try DesktopTranslationFeed.verifyArtifact(data, entry: entry, sourceKeys: keys, sourceCatalog: source)
                if entry.kind == .update, DesktopBundledLanguages.metadata(entry.metadata.id) != entry.metadata {
                    fail("update metadata differs from the bundled table: " + entry.metadata.id)
                }
                print("OK \(entry.metadata.id) v\(artifact.package.catalogVersion ?? 0) \(url.path)")
            }
            print("PASS: Swift verified \(manifest.entries.count) artifacts, sequence \(manifest.sequence), key \(keyID)")
        } catch {
            fail("\(error)")
        }
    }
}
