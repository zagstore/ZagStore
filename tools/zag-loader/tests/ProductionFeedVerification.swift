import CryptoKit
import Foundation

// End-to-end check of a production publication with the app's own client and the
// embedded production keyring. Every scenario uses an isolated temporary store.
// Usage: production-feed-verification <publication directory> <Localizations directory>
@main
struct ProductionFeedVerification {
    static var passed = 0
    static var failures: [String] = []
    static func check(_ condition: Bool, _ name: String) {
        if condition { passed += 1; print("ok   " + name) } else { failures.append(name); print("FAIL " + name) }
    }

    static let feedURL = URL(string: "https://zagstore.app/translations/loader/v1.json")!
    static var publication = URL(fileURLWithPath: "/")
    static var catalogues: [String: [String: String]] = [:]

    static func strings(_ directory: URL, _ id: String) -> [String: String] {
        let text = try! String(contentsOf: directory.appendingPathComponent(id + ".lproj/Localizable.strings"), encoding: .utf8)
        return text.propertyListFromStringsFileFormat()
    }

    static func bundled(version: Int) -> DesktopTranslationLibrary.Bundled {
        DesktopTranslationLibrary.Bundled(languages: DesktopBundledLanguages.table, catalogVersion: version, contributors: [:],
                                          catalogue: { catalogues[$0] })
    }

    static func temporary() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zl-prod-verify-" + UUID().uuidString)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func library(_ root: URL, version: Int = 1) -> DesktopTranslationLibrary {
        DesktopTranslationLibrary(root: root.appendingPathComponent("Store"), folder: nil, bundled: bundled(version: version),
                                  sourceKeys: Set(catalogues["en"]!.keys))
    }

    // Serves the publication directory as the HTTPS host would.
    static func local(override: [String: Data] = [:], failAfter: Int? = nil) -> DesktopTranslationFeedClient.Fetch {
        var count = 0
        return { url, limit in
            count += 1
            if let failAfter, count > failAfter { throw URLError(.networkConnectionLost) }
            if let data = override[url.path] { return data }
            guard url.host == "zagstore.app", url.path.hasPrefix("/translations/") else { throw URLError(.badURL) }
            let data = try Data(contentsOf: publication.appendingPathComponent(String(url.path.dropFirst())))
            guard data.count <= limit else { throw DesktopTranslationError.tooLarge }
            return data
        }
    }

    // Built outside main() so the closure is not main-actor isolated.
    static func offline() -> DesktopTranslationFeedClient.Fetch { { _, _ in throw URLError(.notConnectedToInternet) } }

    static func run(_ client: DesktopTranslationFeedClient, _ library: DesktopTranslationLibrary, now: Date) -> Result<DesktopTranslationFeedClient.Result, Error> {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<DesktopTranslationFeedClient.Result, Error>!
        Task.detached { do { result = .success(try await client.check(library: library, now: now)) } catch { result = .failure(error) }; semaphore.signal() }
        semaphore.wait()
        return result
    }

    static func error(_ result: Result<DesktopTranslationFeedClient.Result, Error>) -> DesktopTranslationError? {
        if case .failure(let error) = result { return error as? DesktopTranslationError }
        return nil
    }

    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else { print("usage: production-feed-verification <publication> <Localizations>"); exit(64) }
        publication = URL(fileURLWithPath: arguments[1])
        let localizations = URL(fileURLWithPath: arguments[2])
        for language in DesktopBundledLanguages.table { catalogues[language.id] = strings(localizations, language.id) }
        let keys = Set(catalogues["en"]!.keys)
        let source = DesktopSourceCatalog.identifier(keys)
        let keyring = DesktopTranslationKeyring.production
        let envelope = try! Data(contentsOf: publication.appendingPathComponent("translations/loader/v1.json"))

        // Manifest and artifacts.
        let verified = try? DesktopTranslationFeed.verifyEnvelope(envelope, keyring: keyring)
        check(verified?.keyID == DesktopTranslationKeyring.productionKeyID, "envelope verifies with the embedded production key")
        guard let (bytes, keyID) = verified, let manifest = try? DesktopTranslationFeed.parseManifest(bytes, sourceKeyCount: keys.count) else {
            print("cannot continue"); exit(1)
        }
        let now = Date()
        let state = DesktopVerifiedManifest(manifest: manifest, keyID: keyID, digest: DesktopDigest.sha256(bytes))
        check((try? DesktopTranslationFeed.evaluate(state, appVersion: "1.2.0", now: now, highestSequence: 0, highestDigest: nil)) == .newer,
              "manifest current, compatible with 1.2.0, sequence \(manifest.sequence)")
        check((try? DesktopTranslationFeed.evaluate(state, appVersion: "1.3.0", now: now, highestSequence: 0, highestDigest: nil)) == nil,
              "manifest rejected by 1.3.0 (outside application range)")
        check(manifest.sourceCatalogs == [source], "source catalogue matches this interface revision")
        check(manifest.entries.count == 40 && Set(manifest.entries.map(\.metadata.id)) == Set(DesktopBundledLanguages.table.map(\.id)),
              "all 40 bundled language variants, no others")
        var identical = 0
        for entry in manifest.entries {
            let data = (try? Data(contentsOf: publication.appendingPathComponent("translations/loader/v1/" + entry.path))) ?? Data()
            guard let artifact = try? DesktopTranslationFeed.verifyArtifact(data, entry: entry, sourceKeys: keys, sourceCatalog: source) else {
                check(false, "artifact \(entry.metadata.id) verifies"); continue
            }
            if entry.kind == .update, entry.catalogVersion == 1, artifact.package.translations == catalogues[entry.metadata.id],
               entry.metadata == DesktopBundledLanguages.metadata(entry.metadata.id), (try? DesktopTranslationFeed.artifactURL(entry.path, feed: feedURL)) != nil {
                identical += 1
            } else { check(false, "artifact \(entry.metadata.id) matches the approved bundled catalogue") }
        }
        check(identical == 40, "40 artifacts: size, SHA-256, schema, metadata and content identical to approved catalogues")

        // Eligibility on a fresh installation: nothing to download, sequence recorded.
        do {
            let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
            let library = library(root)
            let client = DesktopTranslationFeedClient(feed: feedURL, keyring: keyring, appVersion: "1.2.0", fetch: local())
            if case .success(.available(let update)) = run(client, library, now: now) {
                check(update.artifacts.isEmpty, "fresh 1.2.0 install: baseline equals bundled, nothing downloaded")
                check((try? library.install(update))?.languages.isEmpty == true && library.feedState().highestSequence == 1, "baseline installs and records sequence 1")
                check(library.languages.count == 40 && library.languages.allSatisfy { $0.origin == .bundled }, "existing language registration unchanged")
            } else { check(false, "fresh install sees the feed") }
            if case .success(.upToDate(1)) = run(DesktopTranslationFeedClient(feed: feedURL, keyring: keyring, appVersion: "1.2.0", fetch: local()), library, now: now) {
                check(true, "second check is up to date")
            } else { check(false, "second check is up to date") }
        }

        // Rejections.
        do {
            let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
            let library = library(root)
            var object = try! JSONSerialization.jsonObject(with: envelope) as! [String: String]
            var signature = Data(base64Encoded: object["signature"]!)!; signature[10] ^= 0x01
            object["signature"] = signature.base64EncodedString()
            let tampered = try! JSONSerialization.data(withJSONObject: object)
            check(error(run(DesktopTranslationFeedClient(feed: feedURL, keyring: keyring, appVersion: "1.2.0", fetch: local(override: ["/translations/loader/v1.json": tampered])), library, now: now)) == .signature,
                  "invalid signature rejected")
            let development = Curve25519.Signing.PrivateKey()
            for id in ["zl-dev-rehearsal", DesktopTranslationKeyring.productionKeyID] {
                let forged = try! JSONSerialization.data(withJSONObject: ["format": "zag-loader-translation-feed", "keyId": id, "manifest": bytes.base64EncodedString(),
                    "signature": try! development.signature(for: DesktopTranslationFeed.signatureDomain + bytes).base64EncodedString()])
                let result = error(run(DesktopTranslationFeedClient(feed: feedURL, keyring: keyring, appVersion: "1.2.0", fetch: local(override: ["/translations/loader/v1.json": forged])), library, now: now))
                check(result == .untrustedKey || result == .signature, "development-key signature (key id \(id)) rejected")
            }
            check(library.feedState().highestSequence == 0, "rejected feeds change nothing")
            // Replay: a store that has accepted sequence 2 refuses sequence 1.
            UserDefaults.standard.set(2, forKey: DesktopTranslationLibrary.sequenceFloorKey(root.appendingPathComponent("Store")))
            check(error(run(DesktopTranslationFeedClient(feed: feedURL, keyring: keyring, appVersion: "1.2.0", fetch: local()), library, now: now)) == .replayed,
                  "replayed publication rejected")
            UserDefaults.standard.removeObject(forKey: DesktopTranslationLibrary.sequenceFloorKey(root.appendingPathComponent("Store")))
            let expired = Calendar(identifier: .gregorian).date(byAdding: .day, value: 1, to: manifest.expires)!
            check(error(run(DesktopTranslationFeedClient(feed: feedURL, keyring: keyring, appVersion: "1.2.0", fetch: local()), library, now: expired)) == .expired,
                  "expired manifest rejected")
        }

        // Downgrade: a build bundling newer catalogues ignores this older baseline.
        do {
            let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
            let library = library(root, version: 2)
            if case .success(.available(let update)) = run(DesktopTranslationFeedClient(feed: feedURL, keyring: keyring, appVersion: "1.2.0", fetch: local()), library, now: now) {
                check(update.artifacts.isEmpty && (try? library.install(update))?.languages.isEmpty == true && library.snapshot("de")?.usingOfficialUpdate == false,
                      "older catalogue versions never replace newer bundled catalogues")
            } else { check(false, "downgrade scenario evaluated") }
        }

        // Full download path (simulated older bundle): interruption, recovery, personal wording, merge.
        do {
            let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
            let library = library(root, version: 0)
            var personal = catalogues["bg"]!; personal["Refresh"] = "Опресни сега"
            _ = try? library.importPackage(try! JSONSerialization.data(withJSONObject: ["Refresh": "Опресни сега"]), selectedLanguage: "bg")
            let interrupted = run(DesktopTranslationFeedClient(feed: feedURL, keyring: keyring, appVersion: "1.2.0", fetch: local(failAfter: 6)), library, now: now)
            if case .failure = interrupted { check(library.feedState().highestSequence == 0 && library.snapshot("bg")?.usingOfficialUpdate == false, "interrupted download installs nothing") }
            else { check(false, "interrupted download reported as failure") }
            var truncated = try! Data(contentsOf: publication.appendingPathComponent("translations/loader/v1/catalogs/de-1.json")); truncated.removeLast(10)
            check(error(run(DesktopTranslationFeedClient(feed: feedURL, keyring: keyring, appVersion: "1.2.0", fetch: local(override: ["/translations/loader/v1/catalogs/de-1.json": truncated])), library, now: now)) == .artifactMismatch,
                  "truncated artifact rejected")
            check(error(run(DesktopTranslationFeedClient(feed: feedURL, keyring: keyring, appVersion: "1.2.0", fetch: offline()), library, now: now)) == nil
                  && library.value("Install", language: "de") == catalogues["de"]!["Install"], "offline: error reported, bundled wording served")
            if case .success(.available(let update)) = run(DesktopTranslationFeedClient(feed: feedURL, keyring: keyring, appVersion: "1.2.0", fetch: local()), library, now: now) {
                check(update.artifacts.count == 40, "older bundle downloads all 40 verified artifacts")
                library.faultInjection = { phase in if phase == .journaled { throw DesktopTranslationLibrary.SimulatedCrash() } }
                _ = try? library.install(update)
                library.faultInjection = nil
                let reopened = DesktopTranslationLibrary(root: root.appendingPathComponent("Store"), folder: nil, bundled: bundled(version: 0), sourceKeys: keys)
                check(reopened.feedState().highestSequence == 1 && reopened.snapshot("bg")?.usingOfficialUpdate == true,
                      "install interrupted after journalling completes on next launch")
                check(reopened.value("Refresh", language: "bg") == "Опресни сега" && reopened.snapshot("bg")?.conflicts.isEmpty == true,
                      "personal wording preserved through official install, no false conflict")
                check(reopened.value("Install", language: "fa") == catalogues["fa"]!["Install"], "official wording served")
            } else { check(false, "full download available") }
        }

        print(failures.isEmpty ? "PASS: \(passed) production feed checks" : "\(failures.count) failed, \(passed) passed")
        exit(failures.isEmpty ? 0 : 1)
    }
}
