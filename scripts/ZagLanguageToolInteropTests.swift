import Foundation

// Interop: the app's verifier accepts a catalogue and pack produced by the Python publishers.
// Arguments: <static root containing <schema>/...> <hex public key>
@main struct LanguageToolInteropTests {
    static func main() async throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        var key = Data(); var hex = Substring(args[2])
        while !hex.isEmpty { key.append(UInt8(hex.prefix(2), radix: 16)!); hex = hex.dropFirst(2) }
        let keys = ["zag-v2-2026-b": key]
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("zag-interop-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: work) }
        ZagLanguageRegistry.shared = ZagLanguageRegistry(directory: work.appendingPathComponent("Languages"), keys: keys)
        ZagPersonalTranslations.shared = ZagPersonalTranslations(directory: work.appendingPathComponent("Translations"))
        let schema = ZagAppLanguage.translationSchema!
        let feed = ZagLanguageFeed { url, limit in
            let relative = url.absoluteString.replacingOccurrences(of: ZagLanguageFeed.endpoint.absoluteString, with: "")
            let data = try Data(contentsOf: root.appendingPathComponent(relative))
            guard data.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
            return data
        }
        let accepted = try await feed.refreshCatalogue(registry: .shared, schema: schema)
        precondition(accepted, "catalogue")
        let offered = ZagLanguageRegistry.shared.offered()
        precondition(offered.map(\.id) == ["pt-BR"] && offered[0].contributors.first?.name == "Ana Souza", "metadata")
        print("PASS: App accepts the Python-signed catalogue (\(offered[0].nativeName), \(offered[0].completeness ?? -1)% complete)")
        try await feed.install("pt-BR", registry: .shared, translations: .shared, schema: schema, keys: keys)
        let pt = ZagAppLanguage(rawValue: "pt-BR")!
        precondition(ZagAppLanguage.localized("Language", language: pt) == "Idioma", "wording")
        print("PASS: App installs and renders the Python-signed pack")
    }
}
