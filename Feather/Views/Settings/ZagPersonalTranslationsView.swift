#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct ZagPersonalTranslationRevisionKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var zagTranslationRevision: Int {
        get { self[ZagPersonalTranslationRevisionKey.self] }
        set { self[ZagPersonalTranslationRevisionKey.self] = newValue }
    }
}

private struct ZagTranslationDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              data.count <= ZagPersonalTranslations.maxBytes else { throw ZagPersonalTranslations.Failure.invalidJSON }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ZagPersonalTranslationsSection: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    let language: ZagAppLanguage
    @AppStorage(ZagPersonalTranslations.revisionKey) private var revision = 0
    @State private var importing = false
    @State private var exporting = false
    @State private var restoring = false
    @State private var document: ZagTranslationDocument?
    @State private var operationLanguage = ""
    @State private var message: String?

    private var code: String { language.rawValue }
    private func text(_ key: String) -> String { ZagAppLanguage.localized(key, language: language) }
    private func changed() { revision = revision == Int.max ? 0 : revision + 1 }
    private func perform(_ operation: () throws -> Void) {
        do { try operation() } catch { message = error.localizedDescription }
    }
    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        Section {
            Button {
                perform {
                    operationLanguage = code
                    document = ZagTranslationDocument(data: try ZagPersonalTranslations.shared.export(language: code, schema: ZagAppLanguage.translationSchema))
                    exporting = true
                }
            } label: {
                Label(text("Export Translation"), systemImage: "square.and.arrow.up")
            }
            Button {
                operationLanguage = code
                importing = true
            } label: {
                Label(text("Import Translation"), systemImage: "folder")
            }
            Button {
                perform {
                    try ZagPersonalTranslations.shared.reload(language: code)
                    changed()
                    message = text("Translations Reloaded")
                }
            } label: {
                Label(text("Reload Translations"), systemImage: "arrow.clockwise")
            }
            Button(role: .destructive) { restoring = true } label: {
                Label(text("Restore Official Translation"), systemImage: "arrow.uturn.backward")
            }
        } header: {
            Text(verbatim: text("Personal Translations"))
        } footer: {
            Text(verbatim: text("Edit ordinary wording in the exported JSON file. Keep keys, formatted strings and plural entries unchanged. Corrections are stored on this device. Some screens may need to be reopened."))
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            perform {
                let url = try result.get()
                guard url.lastPathComponent == operationLanguage + ".json" else {
                    message = text("Choose the JSON file for the selected language.")
                    return
                }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                _ = try ZagPersonalTranslations.shared.install(ZagPersonalTranslations.read(url), language: operationLanguage, schema: ZagAppLanguage.translationSchema)
                changed()
                message = text("Translations Imported")
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: operationLanguage + ".json") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
        .confirmationDialog(text("Restore Official Translation"), isPresented: $restoring, titleVisibility: .visible) {
            Button(text("Restore Official Translation"), role: .destructive) {
                perform {
                    try ZagPersonalTranslations.shared.restore(language: code)
                    changed()
                    message = text("Default Translation Restored")
                }
            }
            Button(text("Cancel"), role: .cancel) { }
        } message: {
            Text(verbatim: text("Remove your personal wording corrections for this language?"))
        }
        .alert(text("Personal Translations"), isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button(text("OK"), role: .cancel) { message = nil }
        } message: {
            Text(verbatim: message ?? "")
        }
    }
}
#endif
