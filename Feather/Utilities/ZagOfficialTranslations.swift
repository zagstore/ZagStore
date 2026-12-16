import Foundation

// Process-local cache: every cold start begins empty, independent of wall-clock adjustments.
struct ZagTranslationCheckCache {
    private var lastAttempt: [String: TimeInterval] = [:]
    static let interval: TimeInterval = 300
    mutating func begin(_ language: String, force: Bool, uptime: TimeInterval) -> Bool {
        if !force, let last = lastAttempt[language], uptime >= last,
           uptime - last < Self.interval { return false }
        lastAttempt[language] = uptime
        return true
    }
    mutating func cancel(_ language: String) { lastAttempt.removeValue(forKey: language) }
}

#if os(iOS)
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
    private static let endpoint = URL(string: "https://zagstore.app/translations/v1/")!
    enum Status { case idle, checking, available, downloading, current, updated, unavailable }
    @Published private(set) var statuses: [String: Status] = [:]
    private var inFlight = Set<String>()
    private var cache = ZagTranslationCheckCache()
    private struct Candidate {
        let manifest: ZagTranslationManifest
        let envelope: Data
    }
    @Published private var candidates: [String: Candidate] = [:]
    private var cachedEnvelopes: [String: Data] = [:]
    func hasAvailable(_ language: String) -> Bool {
        guard let candidate = candidates[language] else { return false }
        return candidate.manifest.expiresAt > Date()
    }
    var hasAnyAvailable: Bool { candidates.keys.contains { hasAvailable($0) } }
    func scheduleChecks(preferred: String, force: Bool = false) {
        let order = [preferred] + ZagAppLanguage.available.map(\.rawValue).filter { $0 != preferred }
        for language in order {
            Task { await check(language: language, force: force) }
        }
        Task { await refreshCatalogue(force: force) }
    }

    // MARK: Additional languages (signed catalogue)

    private static let catalogueKey = "#catalogue"
    /// Changes whenever the registry changes, so language lists refresh without a restart.
    @Published private(set) var catalogueRevision = 0
    private func registryChanged() {
        catalogueRevision = catalogueRevision == Int.max ? 0 : catalogueRevision + 1
    }
    private var feed: ZagLanguageFeed {
        ZagLanguageFeed(base: Self.endpoint) { [unowned self] url, limit in
            let (data, response) = try await self.fetch(url, limit: limit)
            guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
            return data
        }
    }

    /// Discovers newly published languages. A failed, older, expired or invalid
    /// catalogue changes nothing; installed languages keep working offline.
    func refreshCatalogue(force: Bool) async {
        guard let schema = ZagAppLanguage.translationSchema, !inFlight.contains(Self.catalogueKey),
              cache.begin(Self.catalogueKey, force: force, uptime: ProcessInfo.processInfo.systemUptime) else { return }
        inFlight.insert(Self.catalogueKey)
        defer { inFlight.remove(Self.catalogueKey) }
        do {
            if try await feed.refreshCatalogue(registry: .shared, schema: schema) { registryChanged() }
        } catch {
            if Task.isCancelled { cache.cancel(Self.catalogueKey) }
        }
    }

    /// Initial download of a catalogue language. Returns true when it is installed and selectable.
    func installLanguage(_ language: String) async -> Bool {
        guard !ZagLanguageRegistry.isBuiltIn(language), !inFlight.contains(language),
              let schema = ZagAppLanguage.translationSchema else { return false }
        inFlight.insert(language)
        statuses[language] = .downloading
        defer { inFlight.remove(language) }
        do {
            try await feed.install(language, registry: .shared, translations: .shared, schema: schema)
            candidates.removeValue(forKey: language)
            statuses[language] = .current
            registryChanged()
            Self.invalidateViews()
            return true
        } catch {
            statuses[language] = .unavailable
            return false
        }
    }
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
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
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
    private func baseURL(_ language: String, schema: String) -> URL {
        Self.endpoint.appendingPathComponent(schema, isDirectory: true).appendingPathComponent(language, isDirectory: true)
    }
    func check(language: String, force: Bool) async {
        // Bundled and installed languages only: a merely offered language is downloaded on request.
        guard ZagLanguageRegistry.isBuiltIn(language) || ZagLanguageRegistry.shared.isInstalled(language), !inFlight.contains(language),
              let schema = ZagAppLanguage.translationSchema else { return }
        guard cache.begin(language, force: force, uptime: ProcessInfo.processInfo.systemUptime) else { return }
        inFlight.insert(language)
        statuses[language] = .checking
        defer { inFlight.remove(language) }
        do {
            let base = baseURL(language, schema: schema)
            let old = ZagPersonalTranslations.shared.officialInfo(language: language)
            let url = base.appendingPathComponent("manifest.json")
            let conditional = !force && cachedEnvelopes[language] != nil ? validators[language] : nil
            var (data, response) = try await fetch(url, limit: 65536, validator: conditional)
            if response.statusCode == 304 {
                if let cached = cachedEnvelopes[language],
                   (try? ZagTranslationManifest.verify(cached, language: language, schema: schema)) != nil {
                    data = cached
                } else {
                    (data, response) = try await fetch(url, limit: 65536)
                    guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
                }
            }
            let manifest = try ZagTranslationManifest.verify(data, language: language, schema: schema)
            if let old {
                guard manifest.revision >= old.revision else { throw URLError(.cannotDecodeContentData) }
                if manifest.revision == old.revision {
                    guard old.schema == schema, old.digest == manifest.sha256 else { throw URLError(.cannotDecodeContentData) }
                }
            }
            if let known = candidates[language]?.manifest {
                guard manifest.revision >= known.revision,
                      manifest.revision != known.revision || manifest.sha256 == known.sha256 else { throw URLError(.cannotDecodeContentData) }
            }
            cachedEnvelopes[language] = data
            if response.statusCode == 200 {
                validators[language] = (response.value(forHTTPHeaderField: "ETag"), response.value(forHTTPHeaderField: "Last-Modified"))
            }
            if old?.revision == manifest.revision, old?.schema == schema, old?.digest == manifest.sha256 {
                candidates.removeValue(forKey: language)
                statuses[language] = .current
            } else {
                candidates[language] = Candidate(manifest: manifest, envelope: data)
                statuses[language] = .available
            }
        } catch {
            if Task.isCancelled { cache.cancel(language); statuses[language] = .idle }
            else { statuses[language] = .unavailable }
        }
    }
    func installAvailable(language: String) async {
        guard !inFlight.contains(language), let candidate = candidates[language],
              let schema = ZagAppLanguage.translationSchema else { return }
        inFlight.insert(language)
        statuses[language] = .downloading
        defer { inFlight.remove(language) }
        do {
            let manifest = try ZagTranslationManifest.verify(candidate.envelope, language: language, schema: schema)
            let base = baseURL(language, schema: schema)
            let (pack, response) = try await fetch(base.appendingPathComponent(manifest.sha256 + ".json"), limit: manifest.byteCount)
            guard response.statusCode == 200, pack.count == manifest.byteCount,
                  SHA256.hash(data: pack).map({ String(format: "%02x", $0) }).joined() == manifest.sha256 else { throw URLError(.cannotDecodeContentData) }
            try Task.checkCancellation()
            let changed = try ZagPersonalTranslations.shared.installOfficial(pack, language: language, revision: manifest.revision,
                schema: schema, digest: manifest.sha256, updatedAt: manifest.updatedAt)
            candidates.removeValue(forKey: language)
            try? ZagLanguageRegistry.shared.markInstalled(language)
            if changed { Self.invalidateViews() }
            statuses[language] = changed ? .updated : .current
        } catch { statuses[language] = .unavailable }
    }
    func installAllAvailable() async {
        for language in candidates.keys.sorted() where hasAvailable(language) {
            await installAvailable(language: language)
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
            if let official, official.schema == ZagAppLanguage.translationSchema {
                LabeledContent(text("Translation Version"), value: official.revision.formatted(.number.locale(language.locale)))
                LabeledContent(text("Last Updated"), value: official.updatedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: language.locale)))
            } else {
                Text(verbatim: text("Bundled Translation")).foregroundStyle(.secondary)
            }
            switch status {
            case .checking: ProgressView(text("Checking Translation Updates…"))
            case .available: Label(text("Translation updates available"), systemImage: "arrow.down.circle")
            case .downloading: ProgressView(text("Downloading Translation Updates…"))
            case .current: Label(text("Translations are up to date"), systemImage: "checkmark.circle")
            case .updated: Label(text("Official translations updated"), systemImage: "checkmark.circle")
            case .unavailable: Text(verbatim: text("Translation update unavailable. Your current translations are unchanged.")).foregroundStyle(.secondary)
            case .idle: EmptyView()
            }
            if updates.hasAvailable(code) {
                Button(text("Update Translation")) {
                    Task { await updates.installAvailable(language: code) }
                }.disabled(status == .checking || status == .downloading)
            }
            if updates.hasAnyAvailable {
                Button(text("Update All Translations")) {
                    Task { await updates.installAllAvailable() }
                }.disabled(status == .downloading)
            }
            Button(text("Check for Translation Updates")) {
                updates.scheduleChecks(preferred: code, force: true)
            }.disabled(status == .checking || status == .downloading)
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

        Section(ZagAppLanguage.localized("Localisation Audit")) {
            Toggle(ZagAppLanguage.localized("Mark localised text"), isOn: $enabled)
                .onChange(of: enabled) { _ in ZagOfficialTranslations.invalidateViews() }
        }
    }
}
#endif
#endif
