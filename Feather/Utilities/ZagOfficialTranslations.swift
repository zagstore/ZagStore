#if os(iOS)
import Foundation
import CryptoKit
import SwiftUI

private final class ZagTranslationNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class ZagOfficialTranslations: ObservableObject {
    static let shared = ZagOfficialTranslations()
    nonisolated static let automaticKey = "ZagStore.automaticTranslationUpdates"
    private static let endpoint = URL(string: "https://zagstore.app/translations/v1/")!
    enum Status { case idle, checking, current, updated, unavailable }
    @Published private(set) var statuses: [String: Status] = [:]
    private var inFlight = Set<String>()
    private var lastAttempt: [String: Date] = [:]
    private var validators: [String: (etag: String?, modified: String?)] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config, delegate: ZagTranslationNoRedirect(), delegateQueue: nil)
    }()
    private func fetch(_ url: URL, limit: Int, validator: (etag: String?, modified: String?)? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let tag = validator?.etag { request.setValue(tag, forHTTPHeaderField: "If-None-Match") }
        if let date = validator?.modified { request.setValue(date, forHTTPHeaderField: "If-Modified-Since") }
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.url == url,
              http.statusCode == 200 || http.statusCode == 304,
              http.expectedContentLength <= Int64(limit) else { throw URLError(.badServerResponse) }
        if http.statusCode == 304 { return (Data(), http) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return (data, http)
    }
    func check(language: String, force: Bool) async {
        guard ZagPersonalTranslations.supported.contains(language), !inFlight.contains(language),
              let schema = ZagAppLanguage.translationSchema else { return }
        if !force, let last = lastAttempt[language], Date().timeIntervalSince(last) < 3600 { return }
        inFlight.insert(language)
        lastAttempt[language] = Date()
        statuses[language] = .checking
        defer { inFlight.remove(language) }
        do {
            let base = Self.endpoint.appendingPathComponent(schema, isDirectory: true).appendingPathComponent(language, isDirectory: true)
            let old = ZagPersonalTranslations.shared.officialInfo(language: language)
            let conditional = !force && old?.schema == schema ? validators[language] : nil
            let (data, response) = try await fetch(base.appendingPathComponent("manifest.json"), limit: 65536, validator: conditional)
            if response.statusCode == 304 {
                guard let conditional, conditional.etag != nil || conditional.modified != nil, old?.schema == schema else { throw URLError(.badServerResponse) }
                statuses[language] = .current
                return
            }
            let manifest = try ZagTranslationManifest.verify(data, language: language, schema: schema)
            if let old {
                guard manifest.revision >= old.revision else { throw URLError(.cannotDecodeContentData) }
                if manifest.revision == old.revision {
                    guard old.schema == schema, old.digest == manifest.sha256 else { throw URLError(.cannotDecodeContentData) }
                    validators[language] = (response.value(forHTTPHeaderField: "ETag"), response.value(forHTTPHeaderField: "Last-Modified"))
                    statuses[language] = .current
                    return
                }
            }
            let (pack, packResponse) = try await fetch(base.appendingPathComponent(manifest.sha256 + ".json"), limit: manifest.byteCount)
            guard packResponse.statusCode == 200, pack.count == manifest.byteCount,
                  SHA256.hash(data: pack).map({ String(format: "%02x", $0) }).joined() == manifest.sha256 else { throw URLError(.cannotDecodeContentData) }
            try Task.checkCancellation()
            let changed = try ZagPersonalTranslations.shared.installOfficial(pack, language: language, revision: manifest.revision,
                                                                             schema: schema, digest: manifest.sha256, updatedAt: manifest.updatedAt)
            validators[language] = (response.value(forHTTPHeaderField: "ETag"), response.value(forHTTPHeaderField: "Last-Modified"))
            if changed { Self.invalidateViews() }
            statuses[language] = changed ? .updated : .current
        } catch {
            if Task.isCancelled { lastAttempt.removeValue(forKey: language); statuses[language] = .idle }
            else { statuses[language] = .unavailable }
        }
    }
    static func invalidateViews() {
        let defaults = UserDefaults.standard
        let key = ZagPersonalTranslations.revisionKey
        let old = defaults.integer(forKey: key)
        defaults.set(old == Int.max ? 0 : old + 1, forKey: key)
    }
}

struct ZagOfficialTranslationsSection: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    let language: ZagAppLanguage
    @ObservedObject private var updates = ZagOfficialTranslations.shared
    @AppStorage(ZagOfficialTranslations.automaticKey) private var automatic = true
    @Environment(\.zagTranslationRevision) private var revision
    private var code: String { language.rawValue }
    private func text(_ key: String) -> String { ZagAppLanguage.localized(key, language: language) }
    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = revision
        let status = updates.statuses[code] ?? .idle
        let official = ZagPersonalTranslations.shared.officialInfo(language: code)
        Section {
            Toggle(text("Automatic Translation Updates"), isOn: $automatic)
            if let official, official.schema == ZagAppLanguage.translationSchema {
                LabeledContent(text("Translation Version"), value: official.revision.formatted(.number.locale(language.locale)))
                LabeledContent(text("Last Updated"), value: official.updatedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: language.locale)))
            } else {
                Text(verbatim: text("Bundled Translation")).foregroundStyle(.secondary)
            }
            switch status {
            case .checking: ProgressView(text("Checking Translation Updates…"))
            case .current: Label(text("Translations are up to date"), systemImage: "checkmark.circle")
            case .updated: Label(text("Official translations updated"), systemImage: "checkmark.circle")
            case .unavailable: Text(verbatim: text("Translation update unavailable. Your current translations are unchanged.")).foregroundStyle(.secondary)
            case .idle: EmptyView()
            }
            Button(text("Check for Translation Updates")) {
                Task { await updates.check(language: code, force: true) }
            }.disabled(status == .checking)
        } header: { Text(verbatim: text("Translation Updates")) }
        footer: { Text(verbatim: text("Official updates are verified before use. Your personal corrections are kept.")) }
    }
}

#if DEBUG || ZAG_LOCALISATION_AUDIT
struct ZagTranslationAuditToggle: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @AppStorage(ZagAppLanguage.auditKey) private var enabled = false
    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        Section("Localisation Audit") {
            Toggle("Mark localised text", isOn: $enabled)
                .onChange(of: enabled) { _ in ZagOfficialTranslations.invalidateViews() }
        }
    }
}
#endif
#endif
