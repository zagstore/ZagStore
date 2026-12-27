import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UserNotifications
import ServiceManagement
import Security
import LocalAuthentication
import CryptoKit
import Darwin

// Bundled UI localisation only. Never interpret translated text as commands or identifiers.
// Bundled languages keep their enum cases and approved vector flags; community and
// official additional languages are registered dynamically in DesktopTranslationLibrary.
enum DesktopLanguage: String, CaseIterable, Identifiable {
    case system, en, enUS = "en-US", de, fr, es, bg, it
    case ptPT = "pt-PT"
    case ptBR = "pt-BR"
    case nl
    case pl
    case uk
    case ru
    case ro
    case el
    case cs
    case sk
    case hu
    case sv
    case da
    case nb
    case fi
    case lv
    case lt
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ja
    case ko
    case vi
    case th
    case id
    case ms
    case tl
    case hi
    case bn
    case ur
    case ar
    case he
    case fa
    case tr
    // ZAG_EXPANSION_V1
    static var allCases: [Self] {
        let candidates: [Self] = [.system, .en, .enUS, .de, .fr, .es, .bg, .it, .ptPT, .ptBR, .nl, .pl, .uk, .ru, .ro, .el, .cs, .sk, .hu, .sv, .da, .nb, .fi, .lv, .lt, .zhHans, .zhHant, .ja, .ko, .vi, .th, .id, .ms, .tl, .hi, .bn, .ur, .ar, .he, .fa, .tr]
        return candidates.filter { $0 == .system || Bundle.main.url(forResource: $0.rawValue, withExtension: "json", subdirectory: "TranslationDefaults") != nil }
    }
    static let preferenceKey = "zLoader.language"
    static let previousKey = "zLoader.language.previous"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return Self.localized("System language", locale: Self.locale(for: rawValue))
        case .en: return "English (UK)"
        case .enUS: return "English (US)"
        case .de: return "Deutsch"
        case .fr: return "Français"
        case .es: return "Español"
        case .bg: return "Български"
        case .it: return "Italiano"
        case .ptPT: return "Português (PT)"
        case .ptBR: return "Português (BR)"
        case .nl: return "Nederlands"
        case .pl: return "Polski"
        case .uk: return "Українська"
        case .ru: return "Русский"
        case .ro: return "Română"
        case .el: return "Ελληνικά"
        case .cs: return "Čeština"
        case .sk: return "Slovenčina"
        case .hu: return "Magyar"
        case .sv: return "Svenska"
        case .da: return "Dansk"
        case .nb: return "Norsk bokmål"
        case .fi: return "Suomi"
        case .lv: return "Latviešu"
        case .lt: return "Lietuvių"
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .vi: return "Tiếng Việt"
        case .th: return "ไทย"
        case .id: return "Bahasa Indonesia"
        case .ms: return "Bahasa Melayu"
        case .tl: return "Filipino"
        case .hi: return "हिन्दी"
        case .bn: return "বাংলা"
        case .ur: return "اردو"
        case .ar: return "العربية"
        case .he: return "עברית"
        case .fa: return "فارسی"
        case .tr: return "Türkçe"
        }
    }
    // Native name for any registered language; bundled names are the approved titles.
    static func title(for id: String) -> String {
        if let bundled = Self(rawValue: id), bundled != .system { return bundled.title }
        return library.entry(id)?.metadata.nativeName ?? id
    }
    static func locale(for preference: String) -> Locale {
        switch resolvedID(preference) {
        case "en": return Locale(identifier: "en_GB")
        case "en-US": return Locale(identifier: "en_US")
        case let id: return Locale(identifier: id)
        }
    }
    static func catalogCode(for locale: Locale) -> String? {
        guard let code = locale.language.languageCode?.identifier else { return nil }
        if code == "en" { return locale.region?.identifier == "US" ? "en-US" : "en" }
        if code == "pt" { return locale.region?.identifier == "BR" ? "pt-BR" : "pt-PT" }
        if code == "zh" { return locale.language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans" }
        return code
    }
    static var overrideDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Zag Loader/Translations", isDirectory: true)
    }
    // Only known bundled keys are accepted. Values are inert display strings.
    static let revisionKey = "zLoader.translationRevision"
    private static let bundledLock = NSLock()
    private static var bundledCache: [String: [String: String]] = [:]
    // Reviewed catalogues exported into the signed bundle at build time.
    static func bundledCatalogue(_ id: String) -> [String: String]? {
        bundledLock.lock()
        defer { bundledLock.unlock() }
        if let cached = bundledCache[id] { return cached }
        guard let language = Self(rawValue: id), language != .system,
              let url = Bundle.main.url(forResource: id, withExtension: "json", subdirectory: "TranslationDefaults"),
              let data = try? DesktopTranslationLibrary.boundedRead(url, limit: 2_097_152),
              let entries = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        bundledCache[id] = entries
        return entries
    }
    static let library: DesktopTranslationLibrary = {
        let support = overrideDirectory.deletingLastPathComponent()
        var contributors: [String: [DesktopContributor]] = [:]
        var catalogVersion = 1
        if let url = Bundle.main.url(forResource: "ZagLoaderLanguages", withExtension: "json"),
           let data = try? DesktopTranslationLibrary.boundedRead(url, limit: 32768),
           let manifest = (try? DesktopJSON.parse(data))?.object, let languages = manifest["languages"]?.array {
            // Official updates apply only when newer than the reviewed catalogues bundled here.
            if let version = manifest["catalogVersion"]?.integer, version >= 1 { catalogVersion = version }
            for item in languages {
                guard let entry = item.object, let id = entry["id"]?.string, let names = entry["contributors"]?.array else { continue }
                contributors[id] = names.compactMap(\.string).map { DesktopContributor(name: $0, role: nil) }
            }
        }
        let ids = allCases.filter { $0 != .system }.map(\.rawValue)
        let bundled = DesktopTranslationLibrary.Bundled(languages: ids.compactMap(DesktopBundledLanguages.metadata), catalogVersion: catalogVersion,
                                                        contributors: contributors, catalogue: bundledCatalogue)
        let library = DesktopTranslationLibrary(root: support.appendingPathComponent("TranslationStore", isDirectory: true),
                                                folder: overrideDirectory, bundled: bundled,
                                                sourceKeys: Set((bundledCatalogue("en") ?? [:]).keys),
                                                legacyDirectory: support.appendingPathComponent("TranslationPacks", isDirectory: true))
        // Personal wording saved while Zag Loader was closed applies from launch, as before 1.2.
        _ = try? library.reloadFolder()
        return library
    }()
    // The stored preference is never rewritten here: an unavailable language
    // falls back to the previous choice or English for display only.
    static func resolvedID(_ preference: String?) -> String {
        DesktopLanguageSelection.resolve(preference, previous: UserDefaults.standard.string(forKey: previousKey),
                                         isAvailable: library.contains)
    }
    static var currentID: String { resolvedID(UserDefaults.standard.string(forKey: preferenceKey)) }
    static func isRightToLeft(_ id: String) -> Bool { library.entry(id)?.metadata.direction == .rtl }
    static func layoutDirection(for preference: String) -> LayoutDirection {
        isRightToLeft(resolvedID(preference)) ? .rightToLeft : .leftToRight
    }
    // Keeps e-mail addresses, identifiers, versions and paths in logical order inside RTL text.
    static func technical(_ value: String) -> String { isRightToLeft(currentID) ? DesktopBidi.isolate(value) : value }
    static func select(_ id: String) {
        let defaults = UserDefaults.standard
        let current = currentID
        if current != id { defaults.set(current, forKey: previousKey) }
        defaults.set(id, forKey: preferenceKey)
    }
    // Reload before publishing the revision. Personal files that fail validation keep the last valid wording.
    static func reloadTranslations() {
        _ = try? library.reloadFolder()
        library.invalidate()
        let defaults = UserDefaults.standard
        defaults.set(defaults.integer(forKey: revisionKey) &+ 1, forKey: revisionKey)
    }
    static func localized(_ key: String, locale: Locale) -> String {
        let identifier = locale.identifier.replacingOccurrences(of: "_", with: "-")
        let id = library.contains(identifier) ? identifier : (catalogCode(for: locale) ?? "en")
        return library.value(key, language: library.contains(id) ? id : "en") ?? key
    }
    // Display-only formatting. The engine's raw message and action are never changed.
    static func engineMessage(_ message: String) -> String {
        if let parts = DesktopStructuredText.shared.parts(for: message) {
            let id = currentID
            return DesktopTextParts.render(parts, lookup: { library.value($0, language: id) ?? $0 }, isolate: isRightToLeft(id))
        }
        let exact = copy(message)
        if exact != message { return exact }
        let patterns: [(String, String)] = [
            (#"^Apple reports ([0-9]+) registered App IDs, ([0-9]+) available slots\. This IPA requires ([0-9]+) new App IDs \(([0-9]+) reusable\)\. Insufficient App ID capacity\. No certificate or App ID provisioning was started in this attempt\. Wait for IDs to expire or select another eligible Apple ID\.$"#, "Apple reports {0} registered App IDs, {1} available slots. This IPA requires {2} new App IDs ({3} reusable). Insufficient App ID capacity. No certificate or App ID provisioning was started in this attempt. Wait for IDs to expire or select another eligible Apple ID."),
            (#"^Installer exited \((-?[0-9]+)\)$"#, "Installer exited ({0})")
        ]
        let original = message as NSString
        for (pattern, key) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: message, range: NSRange(location: 0, length: original.length)) else { continue }
            return copy(key, arguments: (1..<match.numberOfRanges).map { original.substring(with: match.range(at: $0)) })
        }
        // Preserve diagnostic suffixes and codes exactly, even if the guidance is translated.
        if let boundary = message.range(of: " Diagnostics: ") {
            return engineMessage(String(message[..<boundary.lowerBound])) + technical(String(message[boundary.lowerBound...]))
        }
        if let boundary = message.range(of: #" \(Apple code -?[0-9]+\)$"#, options: .regularExpression) {
            let code = String(message[boundary]).dropFirst(" (Apple code ".count).dropLast()
            return copy("{0} (Apple code {1})", arguments: [engineMessage(String(message[..<boundary.lowerBound])), String(code)])
        }
        // Translate known message lines independently, leaving dynamic content untouched.
        if message.contains("\n") {
            return message.components(separatedBy: "\n").map { engineMessage($0) }.joined(separator: "\n")
        }
        return message
    }
    static func copy(_ key: String, arguments: [String] = []) -> String {
        let id = currentID
        let template = library.value(key, language: id) ?? key
        return DesktopTemplate.substitute(template, arguments: arguments, isolate: isRightToLeft(id))
    }
}

// Independent signed translation updates. Never interrupts an operation: a
// verified update waits until signing, installation and pairing are idle.
@MainActor private final class DesktopTranslationUpdates: ObservableObject {
    static let shared = DesktopTranslationUpdates()
    static let endpoint = URL(string: "https://zagstore.app/translations/loader/v1.json")!
    static let automaticKey = "zLoader.automaticTranslationUpdates"
    static let automaticInterval: TimeInterval = 86_400
    @Published var busy = false
    @Published var status = ""
    @Published private(set) var waiting = false
    private var pending: DesktopVerifiedTranslationUpdate?
    private var launchChecked = false
    var operationActive: () -> Bool = { DesktopNotificationRouter.shared.operationActive?() == true }
    var configured: Bool { DesktopTranslationKeyring.production.isConfigured }

    func checkOnLaunch() async {
        guard !launchChecked else { return }
        launchChecked = true
        guard UserDefaults.standard.object(forKey: Self.automaticKey) as? Bool ?? true, configured else { return }
        // ZAG_TRANSLATION_COLD_START_121_20261215: exactly one silent check per process cold start.
        // A relaunch may receive a newly published catalogue; never block startup.
        await check(silent: true)
    }

    func check(silent: Bool = false) async {
        guard !busy else { return }
        guard configured else { if !silent { status = "Translation updates are not configured." }; return }
        busy = true
        defer { busy = false }
        let library = DesktopLanguage.library
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let client = DesktopTranslationFeedClient(feed: Self.endpoint, keyring: .production, appVersion: version)
        do {
            switch try await client.check(library: library) {
            case .notConfigured:
                if !silent { status = "Translation updates are not configured." }
            case .upToDate:
                library.recordFeedAttempt(success: true)
                if !silent { status = "Translations are up to date." }
            case .available(let update):
                pending = update
                applyPendingIfIdle(silent: silent)
            }
        } catch {
            library.recordFeedAttempt(success: false)
            if !silent { status = (error as? DesktopTranslationError)?.messageKey ?? "Translation update failed. Existing translations kept." }
        }
    }

    func applyPendingIfIdle(silent: Bool = true) {
        guard let update = pending else { return }
        guard !operationActive() else {
            waiting = true
            if !silent { status = "Translation update will be installed when the current operation finishes." }
            return
        }
        pending = nil
        waiting = false
        do {
            let report = try DesktopLanguage.library.install(update)
            DesktopLanguage.library.mirrorSequenceFloor()
            DesktopLanguage.reloadTranslations()
            status = report.languages.isEmpty ? (silent ? "" : "Translations are up to date.") : "Translations updated."
        } catch {
            status = (error as? DesktopTranslationError)?.messageKey ?? "Translation update failed. Existing translations kept."
        }
    }
}

// Translation management. Advanced actions appear only when they apply.
@MainActor private struct DesktopTranslationControls: View {
    private enum Confirmation: Identifiable {
        case removeCustom, restoreOfficial, restoreBundled, removeLanguage
        var id: Int { hashValue }
    }
    @ObservedObject private var updates = DesktopTranslationUpdates.shared
    @AppStorage(DesktopTranslationUpdates.automaticKey) private var automatic = true
    @AppStorage(DesktopLanguage.preferenceKey) private var preference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var revision = 0
    @State private var message = ""
    @State private var confirmation: Confirmation?
    @State private var showingConflicts = false
    private var code: String { DesktopLanguage.resolvedID(preference) }

    private func perform(_ success: String, _ action: () throws -> Void) {
        do {
            try action()
            DesktopLanguage.reloadTranslations()
            message = success
        } catch {
            message = (error as? DesktopTranslationError)?.messageKey ?? "Could not complete the translation change. Existing translations kept."
        }
    }

    private func importTranslation() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = DesktopLanguage.copy("Choose a Zag Loader translation file.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try DesktopTranslationLibrary.boundedRead(url, limit: DesktopTranslationExchange.fileLimit)
            switch try DesktopLanguage.library.importPackage(data, selectedLanguage: code) {
            case .customised: message = "Custom translation loaded."
            case .added(let metadata):
                // Never switch automatically; the language appears in the menu.
                message = DesktopLanguage.copy("{0} was added. Choose it from the language menu.", arguments: [metadata.nativeName])
            case .updated: message = "Translations updated."
            }
            DesktopLanguage.reloadTranslations()
        } catch {
            message = (error as? DesktopTranslationError)?.messageKey ?? "Invalid translation file. Existing translations kept."
        }
    }

    private func exportTranslation() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ZagLoader-" + code + ".json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DesktopLanguage.library.exportPackage(code).write(to: url, options: .atomic)
            message = "Translation exported."
        } catch { message = "Could not export translation." }
    }

    private func confirmationText(_ item: Confirmation, name: String) -> String {
        switch item {
        case .removeCustom: return DesktopLanguage.copy("Your personal wording for {0} will be removed and the current official wording used. A backup copy is kept.", arguments: [name])
        case .restoreOfficial: return DesktopLanguage.copy("The latest verified official translation of {0} will be used. Your personal wording is backed up and removed.", arguments: [name])
        case .restoreBundled: return DesktopLanguage.copy("The translation bundled with Zag Loader will be used for {0} until a newer official update is installed. Your personal wording is backed up and removed.", arguments: [name])
        case .removeLanguage: return DesktopLanguage.copy("{0} will be removed from Zag Loader. A backup copy is kept. If it is selected, Zag Loader returns to the previous language.", arguments: [name])
        }
    }

    private func confirmationTitle(_ item: Confirmation) -> String {
        switch item {
        case .removeCustom: return "Remove Custom Translation"
        case .restoreOfficial: return "Restore Latest Official Translation"
        case .restoreBundled: return "Restore Bundled Translation"
        case .removeLanguage: return "Remove Language"
        }
    }

    private func run(_ item: Confirmation) {
        let library = DesktopLanguage.library
        let id = code
        switch item {
        case .removeCustom: perform("Custom translation removed.") { try library.removeCustom(id) }
        case .restoreOfficial: perform("Official translation restored.") { try library.restoreLatestOfficial(id) }
        case .restoreBundled: perform("Bundled translation restored.") { try library.restoreBundled(id) }
        case .removeLanguage:
            perform("Language removed.") { try library.removeLanguage(id) }
            // Return to the previous valid language, or English, without a restart.
            if !library.contains(id) {
                let fallback = DesktopLanguage.resolvedID(nil)
                UserDefaults.standard.set(fallback, forKey: DesktopLanguage.preferenceKey)
            }
        }
    }

    var body: some View {
        let _ = revision
        let snapshot = DesktopLanguage.library.snapshot(code)
        let name = DesktopLanguage.title(for: code)
        if let snapshot {
            if snapshot.origin == .community {
                Text(verbatim: DesktopLanguage.copy("Community language · {0} of {1} phrases translated",
                                                    arguments: [String(snapshot.translated), String(snapshot.total)]))
                    .font(.caption).foregroundStyle(.secondary)
            } else if snapshot.customCount > 0 {
                Text(DesktopLanguage.copy("Includes your personal changes.")).font(.caption).foregroundStyle(.secondary)
            }
            if !snapshot.conflicts.isEmpty {
                HStack {
                    Label(DesktopLanguage.copy("{0} translation conflicts need review.", arguments: [String(snapshot.conflicts.count)]),
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button(DesktopLanguage.copy("Review Conflicts…")) { showingConflicts = true }
                }
            }
            if snapshot.folderInvalidEntries > 0 {
                Text(verbatim: DesktopLanguage.copy("{0} entries in your translation file are invalid and were ignored.",
                                                    arguments: [String(snapshot.folderInvalidEntries)]))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        Toggle(DesktopLanguage.copy("Automatically update translations"), isOn: $automatic)
        HStack {
            Button(DesktopLanguage.copy("Check for Translation Updates")) { Task { await updates.check() } }.disabled(updates.busy)
            if updates.busy { ProgressView().controlSize(.small) }
            Spacer()
            Text(verbatim: snapshot?.usingOfficialUpdate == true
                 ? DesktopLanguage.copy("Translation revision {0}", arguments: [String(snapshot?.catalogVersion ?? 1)])
                 : DesktopLanguage.copy("Bundled translations"))
                .font(.caption).foregroundStyle(.secondary)
        }
        if !updates.status.isEmpty { Text(verbatim: DesktopLanguage.copy(updates.status)).font(.caption) }
        HStack {
            Button(DesktopLanguage.copy("Import Translation…"), action: importTranslation)
            Button(DesktopLanguage.copy("Export Translation…"), action: exportTranslation)
            Spacer()
            Menu(DesktopLanguage.copy("Restore Translation")) {
                Button(DesktopLanguage.copy("Remove Custom Translation")) { confirmation = .removeCustom }
                    .disabled((snapshot?.customCount ?? 0) == 0)
                if snapshot?.origin != .community {
                    Button(DesktopLanguage.copy("Restore Latest Official Translation")) { confirmation = .restoreOfficial }
                        .disabled(snapshot?.provenance.release == nil || (snapshot?.usingOfficialUpdate == true && snapshot?.customCount == 0))
                }
                if snapshot?.origin == .bundled {
                    Button(DesktopLanguage.copy("Restore Bundled Translation")) { confirmation = .restoreBundled }
                        .disabled(snapshot?.usingOfficialUpdate != true && (snapshot?.customCount ?? 0) == 0)
                }
                if snapshot?.origin == .community {
                    Divider()
                    Button(DesktopLanguage.copy("Remove Language"), role: .destructive) { confirmation = .removeLanguage }
                }
            }
            .fixedSize()
        }
        if !message.isEmpty { Text(verbatim: DesktopLanguage.copy(message)).font(.caption) }
        if let snapshot {
            DisclosureGroup(DesktopLanguage.copy("Translation details")) {
                DesktopTranslationDetails(snapshot: snapshot)
            }
        }
        Link(DesktopLanguage.copy("Share translations on Discord"), destination: URL(string: "https://discord.zagstore.app")!)
            .confirmationDialog(confirmation.map { DesktopLanguage.copy(confirmationTitle($0)) } ?? "",
                                isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                                presenting: confirmation) { item in
                Button(DesktopLanguage.copy(item == .removeLanguage ? "Remove" : confirmationTitle(item)), role: .destructive) { run(item) }
                Button(DesktopLanguage.copy("Cancel"), role: .cancel) {}
            } message: { item in
                Text(verbatim: confirmationText(item, name: name))
            }
            .sheet(isPresented: $showingConflicts) {
                DesktopTranslationConflictsSheet(language: code) { showingConflicts = false }
                    .environment(\.layoutDirection, DesktopLanguage.layoutDirection(for: preference))
            }
    }
}

private struct DesktopTranslationDetails: View {
    let snapshot: DesktopTranslationLibrary.Snapshot
    private func date(_ value: Date?) -> String {
        value.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "—"
    }
    private var origin: String {
        switch snapshot.origin {
        case .community: return "Community language"
        case .official: return "Official language"
        case .bundled: return snapshot.usingOfficialUpdate ? "Official update" : "Bundled with Zag Loader"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(DesktopLanguage.copy("Origin"), value: DesktopLanguage.copy(origin))
            LabeledContent(DesktopLanguage.copy("Version")) { Text(verbatim: DesktopLanguage.technical(String(snapshot.catalogVersion))) }
            LabeledContent(DesktopLanguage.copy("Last updated"), value: date(snapshot.updated))
            LabeledContent(DesktopLanguage.copy("Translated"),
                           value: DesktopLanguage.copy("{0} of {1}", arguments: [String(snapshot.translated), String(snapshot.total)]))
            LabeledContent(DesktopLanguage.copy("Personal changes"), value: String(snapshot.customCount))
            if !snapshot.conflicts.isEmpty {
                LabeledContent(DesktopLanguage.copy("Unresolved conflicts"), value: String(snapshot.conflicts.count))
            }
            if snapshot.provenance.lastVerifiedOfficial != nil {
                LabeledContent(DesktopLanguage.copy("Last verified update"), value: date(snapshot.provenance.lastVerifiedOfficial))
            }
            LabeledContent(DesktopLanguage.copy("Contributors")) {
                Text(verbatim: snapshot.contributors.isEmpty ? DesktopLanguage.copy("No contributors listed yet.")
                     : snapshot.contributors.map(\.name).joined(separator: ", "))
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent(DesktopLanguage.copy("Source catalogue")) {
                Text(verbatim: String(DesktopLanguage.library.sourceCatalog.dropFirst("sha256:".count).prefix(12)))
                    .font(.caption.monospaced()).textSelection(.enabled)
                    .environment(\.layoutDirection, .leftToRight)
            }
            Button(DesktopLanguage.copy("Show Backups in Finder")) {
                let directory = DesktopLanguage.library.backupDirectory
                if FileManager.default.fileExists(atPath: directory.path) { NSWorkspace.shared.open(directory) } else { NSSound.beep() }
            }
        }
        .font(.caption)
        .padding(.top, 4)
    }
}

// Conflict review. Each phrase keeps the user's wording until a choice is made.
private struct DesktopTranslationConflictsSheet: View {
    let language: String
    let dismiss: () -> Void
    @State private var items: [DesktopTranslationLibrary.ConflictItem] = []
    @State private var failed = false

    private func reload() { items = DesktopLanguage.library.conflicts(language) }

    private func resolve(_ keys: [String], _ resolution: DesktopTranslationLibrary.Resolution) {
        do {
            try DesktopLanguage.library.resolve(language, keys: keys, resolution: resolution)
            DesktopLanguage.reloadTranslations()
            failed = false
        } catch { failed = true }
        reload()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(DesktopLanguage.copy("Translation Conflicts")).font(.title3.weight(.semibold))
            Text(DesktopLanguage.copy("An official update changed phrases you customised. Your wording is kept until you choose."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if failed {
                Text(DesktopLanguage.copy("Could not complete the translation change. Existing translations kept.")).font(.caption).foregroundStyle(.red)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: item.key).font(.caption).foregroundStyle(.secondary)
                                .environment(\.layoutDirection, .leftToRight)
                            LabeledContent(DesktopLanguage.copy("Your wording")) { Text(verbatim: item.mine).textSelection(.enabled) }
                            LabeledContent(DesktopLanguage.copy("Official wording")) { Text(verbatim: item.official).textSelection(.enabled) }
                            if let previous = item.previous {
                                LabeledContent(DesktopLanguage.copy("Previous official wording")) {
                                    Text(verbatim: previous).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                            HStack {
                                Spacer()
                                Button(DesktopLanguage.copy("Keep Mine")) { resolve([item.key], .keepMine) }
                                Button(DesktopLanguage.copy("Use Official")) { resolve([item.key], .useOfficial) }
                            }
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .frame(minHeight: 220)
            HStack {
                Button(DesktopLanguage.copy("Keep All Mine")) { resolve(items.map(\.key), .keepMine) }.disabled(items.isEmpty)
                Button(DesktopLanguage.copy("Use All Official")) { resolve(items.map(\.key), .useOfficial) }.disabled(items.isEmpty)
                Spacer()
                Button(DesktopLanguage.copy("Done"), action: dismiss).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 480)
        .onAppear(perform: reload)
    }
}

private struct DesktopLanguageCredits: View {
    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        DisclosureGroup(DesktopLanguage.copy("Language packs")) {
            ForEach(DesktopLanguage.library.languages) { option in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        DesktopLanguageFlag(metadata: option.metadata)
                        Text(verbatim: DesktopLanguage.title(for: option.id)).font(.subheadline.weight(.medium))
                    }
                    let names = DesktopLanguage.library.contributors(option.id).map(\.name)
                    if names.isEmpty {
                        Text(DesktopLanguage.copy("No contributors listed yet.")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: names.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// Small vector flags retain their colour and sharpness at every display scale.
private struct DesktopLanguageFlag: View {
    let language: DesktopLanguage?
    init(language: DesktopLanguage) { self.language = language }
    // Any registered language: its own or its declared region's bundled flag,
    // otherwise the native globe. Flag artwork is never downloaded.
    init(metadata: DesktopLanguageMetadata) {
        language = DesktopLanguageFlags.flagLanguage(for: metadata).flatMap(DesktopLanguage.init(rawValue:))
    }
    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Group {
            if language == .system {
                Image(systemName: "globe.europe.africa.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(ZagPalette.blue)
            } else if let language {
                Canvas { context, size in
                    let w = size.width, h = size.height
                    func color(_ rgb: UInt32) -> Color { RefractionPalette.rgb(rgb) }
                    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ rgb: UInt32) {
                        context.fill(Path(CGRect(x: x*w, y: y*h, width: width*w, height: height*h)), with: .color(color(rgb)))
                    }
                    func diagonal(_ points: [CGPoint], _ width: CGFloat, _ rgb: UInt32) {
                        var path = Path()
                        guard let first = points.first else { return }
                        path.move(to: CGPoint(x: first.x*w, y: first.y*h))
                        for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.x*w, y: point.y*h)) }
                        context.stroke(path, with: .color(color(rgb)), lineWidth: h*width)
                    }
                    func stripes(_ colors: [UInt32], vertical: Bool) {
                        let count = CGFloat(colors.count)
                        for (i, rgb) in colors.enumerated() {
                            let f = CGFloat(i)/count
                            if vertical { rect(f, 0, 1/count, 1, rgb) }
                            else { rect(0, f, 1, 1/count, rgb) }
                        }
                    }

                    func polygon(_ points: [CGPoint], _ rgb: UInt32) {
                        guard let first = points.first else { return }
                        var path = Path()
                        path.move(to: CGPoint(x: first.x*w, y: first.y*h))
                        for p in points.dropFirst() {
                            path.addLine(to: CGPoint(x: p.x*w, y: p.y*h))
                        }
                        path.closeSubpath()
                        context.fill(path, with: .color(color(rgb)))
                    }

                    func disk(_ x: CGFloat, _ y: CGFloat,
                              _ radius: CGFloat, _ rgb: UInt32) {
                        let r = radius*h
                        context.fill(
                            Path(ellipseIn: CGRect(
                                x: x*w-r, y: y*h-r,
                                width: 2*r, height: 2*r
                            )),
                            with: .color(color(rgb))
                        )
                    }

                    func star(_ x: CGFloat, _ y: CGFloat,
                              _ radius: CGFloat, _ rgb: UInt32,
                              points: Int = 5,
                              rotation: Double = 0) {
                        var path = Path()
                        for i in 0..<(points*2) {
                            let angle = Double(i) * Double.pi /
                                Double(points) - Double.pi/2 + rotation
                            let r = h*radius *
                                (i.isMultiple(of: 2) ? 1 : 0.42)
                            let p = CGPoint(
                                x: x*w + CGFloat(cos(angle))*r,
                                y: y*h + CGFloat(sin(angle))*r
                            )
                            if i == 0 { path.move(to: p) }
                            else { path.addLine(to: p) }
                        }
                        path.closeSubpath()
                        context.fill(path, with: .color(color(rgb)))
                    }

                    func crescent(_ x: CGFloat, _ y: CGFloat,
                                  _ radius: CGFloat, _ fg: UInt32,
                                  _ bg: UInt32) {
                        disk(x, y, radius, fg)
                        disk(x + radius*h/w*0.38,
                             y-radius*0.04, radius*0.80, bg)
                    }

                    func cross(_ bg: UInt32, _ fg: UInt32,
                               _ outer: UInt32? = nil) {
                        rect(0, 0, 1, 1, bg)
                        if let outer {
                            rect(0, 0.36, 1, 0.28, outer)
                            rect(0.28, 0, 0.18, 1, outer)
                        }
                        rect(0, 0.42, 1, 0.16, fg)
                        rect(0.32, 0, 0.10, 1, fg)
                    }

                    func shield(_ x: CGFloat, _ y: CGFloat,
                                _ width: CGFloat, _ height: CGFloat,
                                _ rgb: UInt32) {
                        polygon([
                            CGPoint(x: x, y: y),
                            CGPoint(x: x+width, y: y),
                            CGPoint(x: x+width, y: y+height*0.65),
                            CGPoint(x: x+width/2, y: y+height),
                            CGPoint(x: x, y: y+height*0.65)
                        ], rgb)
                    }

                    switch language {
                    case .en:
                        rect(0, 0, 1, 1, 0x012169)
                        diagonal([CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)], 0.20, 0xffffff)
                        diagonal([CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 0)], 0.20, 0xffffff)
                        // Offset the four red diagonal arms, as in the Union flag.
                        diagonal([CGPoint(x: 0, y: 0.04), CGPoint(x: 0.5, y: 0.54)], 0.067, 0xc8102e)
                        diagonal([CGPoint(x: 0.5, y: 0.46), CGPoint(x: 1, y: 0.96)], 0.067, 0xc8102e)
                        diagonal([CGPoint(x: 0, y: 0.96), CGPoint(x: 0.5, y: 0.46)], 0.067, 0xc8102e)
                        diagonal([CGPoint(x: 0.5, y: 0.54), CGPoint(x: 1, y: 0.04)], 0.067, 0xc8102e)
                        rect(0, 0.33, 1, 0.34, 0xffffff)
                        rect(0.39, 0, 0.22, 1, 0xffffff)
                        rect(0, 0.40, 1, 0.20, 0xc8102e)
                        rect(0.435, 0, 0.13, 1, 0xc8102e)
                    case .enUS:
                        stripes((0..<13).map { $0.isMultiple(of: 2) ? UInt32(0xb31942) : UInt32(0xffffff) }, vertical: false)
                        rect(0, 0, 0.40, 7.0/13.0, 0x0a3161)
                        // 50 small stars in alternating six- and five-star rows.
                        for row in 0..<9 {
                            let count = row.isMultiple(of: 2) ? 6 : 5
                            for column in 0..<count {
                                let x = (CGFloat(column) + (count == 6 ? 0.5 : 1.0)) * 0.40 / 6.0
                                let y = (CGFloat(row) + 0.5) * (7.0/13.0) / 9.0
                                let r = h * 0.014
                                var star = Path()
                                for point in 0..<10 {
                                    let angle = Double(point) * Double.pi / 5 - Double.pi / 2
                                    let radius = point.isMultiple(of: 2) ? r : r * 0.42
                                    let p = CGPoint(x: x*w + CGFloat(cos(angle))*radius, y: y*h + CGFloat(sin(angle))*radius)
                                    if point == 0 { star.move(to: p) } else { star.addLine(to: p) }
                                }
                                star.closeSubpath()
                                context.fill(star, with: .color(.white))
                            }
                        }
                    case .de: stripes([0x111111, 0xdd0000, 0xffce00], vertical: false)
                    case .fr: stripes([0x002395, 0xffffff, 0xed2939], vertical: true)
                    case .it: stripes([0x009246, 0xffffff, 0xce2b37], vertical: true)
                    case .bg: stripes([0xffffff, 0x00966e, 0xd62612], vertical: false)
                    case .es:
                        rect(0, 0, 1, 1, 0xaa151b)
                        rect(0, 0.25, 1, 0.5, 0xf1bf00)
                        // Stylised heraldic mark for the compact UI, not an official coat of arms.
                        rect(0.25, 0.40, 0.13, 0.23, 0xaa151b)
                        rect(0.265, 0.42, 0.10, 0.08, 0xffffff)
                        rect(0.265, 0.51, 0.10, 0.08, 0xf1bf00)
                        rect(0.24, 0.35, 0.15, 0.035, 0xaa151b)

                    case .ptPT:
                        rect(0, 0, 0.4, 1, 0x046a38)
                        rect(0.4, 0, 0.6, 1, 0xda291c)
                        disk(0.4, 0.5, 0.23, 0xffd700)
                        disk(0.4, 0.5, 0.17, 0xda291c)
                        shield(0.34, 0.34, 0.12, 0.32, 0xffffff)
                        for i in 0..<3 {
                            disk(0.4, 0.40+CGFloat(i)*0.075,
                                 0.025, 0x003399)
                        }

                    case .ptBR:
                        rect(0, 0, 1, 1, 0x009c3b)
                        polygon([
                            CGPoint(x: 0.5, y: 0.10),
                            CGPoint(x: 0.92, y: 0.5),
                            CGPoint(x: 0.5, y: 0.90),
                            CGPoint(x: 0.08, y: 0.5)
                        ], 0xffdf00)
                        disk(0.5, 0.5, 0.265, 0x002776)
                        var band = Path()
                        band.move(to: CGPoint(x: 0.34*w, y: 0.42*h))
                        band.addQuadCurve(
                            to: CGPoint(x: 0.65*w, y: 0.57*h),
                            control: CGPoint(x: 0.52*w, y: 0.39*h)
                        )
                        context.stroke(band, with: .color(.white),
                                       lineWidth: h*0.065)
                        disk(0.46, 0.59, 0.022, 0xffffff)
                        disk(0.55, 0.63, 0.018, 0xffffff)
                        disk(0.57, 0.36, 0.018, 0xffffff)

                    case .nl:
                        stripes([0xae1c28, 0xffffff, 0x21468b],
                                vertical: false)

                    case .pl:
                        stripes([0xffffff, 0xdc143c], vertical: false)

                    case .uk:
                        stripes([0x0057b7, 0xffd700], vertical: false)

                    case .ru:
                        stripes([0xffffff, 0x0039a6, 0xd52b1e],
                                vertical: false)

                    case .ro:
                        stripes([0x002b7f, 0xfcd116, 0xce1126],
                                vertical: true)

                    case .el:
                        stripes((0..<9).map {
                            $0.isMultiple(of: 2)
                                ? UInt32(0x0d5eaf) : UInt32(0xffffff)
                        }, vertical: false)
                        rect(0, 0, 0.37, 5.0/9.0, 0x0d5eaf)
                        rect(0, 2.0/9.0, 0.37, 1.0/9.0, 0xffffff)
                        rect(0.148, 0, 0.074, 5.0/9.0, 0xffffff)

                    case .cs:
                        stripes([0xffffff, 0xd7141a], vertical: false)
                        polygon([
                            CGPoint(x: 0, y: 0),
                            CGPoint(x: 0.5, y: 0.5),
                            CGPoint(x: 0, y: 1)
                        ], 0x11457e)

                    case .sk:
                        stripes([0xffffff, 0x0b4ea2, 0xee1c25],
                                vertical: false)
                        shield(0.22, 0.23, 0.24, 0.54, 0xffffff)
                        shield(0.24, 0.25, 0.20, 0.49, 0xee1c25)
                        rect(0.326, 0.30, 0.028, 0.35, 0xffffff)
                        rect(0.29, 0.37, 0.10, 0.045, 0xffffff)
                        rect(0.27, 0.47, 0.14, 0.045, 0xffffff)
                        disk(0.30, 0.62, 0.067, 0x0b4ea2)
                        disk(0.34, 0.59, 0.077, 0x0b4ea2)
                        disk(0.38, 0.62, 0.067, 0x0b4ea2)

                    case .hu:
                        stripes([0xce2939, 0xffffff, 0x477050],
                                vertical: false)

                    case .sv:
                        cross(0x006aa7, 0xfecc02)

                    case .da:
                        cross(0xc60c30, 0xffffff)

                    case .nb:
                        cross(0xba0c2f, 0x00205b, 0xffffff)

                    case .fi:
                        cross(0xffffff, 0x003580)

                    case .lv:
                        rect(0, 0, 1, 1, 0x9e3039)
                        rect(0, 0.4, 1, 0.2, 0xffffff)

                    case .lt:
                        stripes([0xfdb913, 0x006a44, 0xc1272d],
                                vertical: false)

                    case .zhHans:
                        rect(0, 0, 1, 1, 0xde2910)
                        star(0.167, 0.25, 0.15, 0xffde00)
                        star(0.33, 0.10, 0.052, 0xffde00,
                             rotation: -0.55)
                        star(0.40, 0.20, 0.052, 0xffde00,
                             rotation: -0.90)
                        star(0.40, 0.35, 0.052, 0xffde00,
                             rotation: -1.15)
                        star(0.33, 0.45, 0.052, 0xffde00,
                             rotation: -1.60)

                    case .zhHant:
                        rect(0, 0, 1, 1, 0xfe0000)
                        rect(0, 0, 0.5, 0.5, 0x000095)
                        star(0.25, 0.25, 0.185, 0xffffff,
                             points: 12)
                        disk(0.25, 0.25, 0.117, 0x000095)
                        disk(0.25, 0.25, 0.102, 0xffffff)

                    case .ja:
                        rect(0, 0, 1, 1, 0xffffff)
                        disk(0.5, 0.5, 0.3, 0xbc002d)

                    case .ko:
                        rect(0, 0, 1, 1, 0xffffff)
                        let r = h*0.25
                        let center = CGPoint(x: w*0.5, y: h*0.5)
                        let rotation = Angle.degrees(33.7)
                        var taegeuk = context
                        taegeuk.translateBy(x: center.x, y: center.y)
                        taegeuk.rotate(by: rotation)
                        taegeuk.fill(
                            Path(ellipseIn: CGRect(
                                x: -r, y: -r, width: 2*r, height: 2*r
                            )),
                            with: .color(color(0xcd2e3a))
                        )
                        var lower = Path()
                        lower.move(to: CGPoint(x: -r, y: 0))
                        lower.addArc(
                            center: .zero, radius: r,
                            startAngle: .degrees(180),
                            endAngle: .degrees(0),
                            clockwise: true
                        )
                        lower.closeSubpath()
                        taegeuk.fill(lower, with: .color(color(0x0047a0)))
                        taegeuk.fill(
                            Path(ellipseIn: CGRect(
                                x: 0, y: -r/2, width: r, height: r
                            )),
                            with: .color(color(0x0047a0))
                        )
                        taegeuk.fill(
                            Path(ellipseIn: CGRect(
                                x: -r, y: -r/2, width: r, height: r
                            )),
                            with: .color(color(0xcd2e3a))
                        )
                        // Four compact trigrams.
                        for (x, y, angle, broken) in [
                            (0.18, 0.22, -34.0, [false,false,false]),
                            (0.82, 0.78, -34.0, [true,true,true]),
                            (0.82, 0.22, 34.0, [true,false,true]),
                            (0.18, 0.78, 34.0, [false,true,false])
                        ] {
                            var trigram = context
                            trigram.translateBy(
                                x: CGFloat(x)*w, y: CGFloat(y)*h
                            )
                            trigram.rotate(by: .degrees(angle))
                            for i in 0..<3 {
                                let yy = CGFloat(i-1)*h*0.065
                                let ww = h*0.22
                                let hh = h*0.037
                                if broken[i] {
                                    trigram.fill(
                                        Path(CGRect(x: -ww/2, y: yy,
                                            width: ww*0.42, height: hh)),
                                        with: .color(.black))
                                    trigram.fill(
                                        Path(CGRect(x: ww*0.08, y: yy,
                                            width: ww*0.42, height: hh)),
                                        with: .color(.black))
                                } else {
                                    trigram.fill(
                                        Path(CGRect(x: -ww/2, y: yy,
                                            width: ww, height: hh)),
                                        with: .color(.black))
                                }
                            }
                        }

                    case .vi:
                        rect(0, 0, 1, 1, 0xda251d)
                        star(0.5, 0.5, 0.30, 0xffff00)

                    case .th:
                        rect(0, 0, 1, 1, 0xa51931)
                        rect(0, 1.0/6.0, 1, 4.0/6.0, 0xffffff)
                        rect(0, 2.0/6.0, 1, 2.0/6.0, 0x2d2a4a)

                    case .id:
                        stripes([0xce1126, 0xffffff], vertical: false)

                    case .ms:
                        stripes((0..<14).map {
                            $0.isMultiple(of: 2)
                                ? UInt32(0xcc0001) : UInt32(0xffffff)
                        }, vertical: false)
                        rect(0, 0, 0.52, 8.0/14.0, 0x010066)
                        crescent(0.20, 0.285, 0.19,
                                 0xffcc00, 0x010066)
                        star(0.365, 0.285, 0.13, 0xffcc00,
                             points: 14)

                    case .tl:
                        stripes([0x0038a8, 0xce1126], vertical: false)
                        polygon([
                            CGPoint(x: 0, y: 0),
                            CGPoint(x: 0.48, y: 0.5),
                            CGPoint(x: 0, y: 1)
                        ], 0xffffff)
                        star(0.16, 0.5, 0.12, 0xfcd116, points: 8)
                        disk(0.16, 0.5, 0.065, 0xfcd116)
                        star(0.055, 0.17, 0.042, 0xfcd116)
                        star(0.055, 0.83, 0.042, 0xfcd116)
                        star(0.36, 0.50, 0.042, 0xfcd116)

                    case .hi:
                        stripes([0xff9933, 0xffffff, 0x138808],
                                vertical: false)
                        disk(0.5, 0.5, 0.145, 0x000080)
                        disk(0.5, 0.5, 0.120, 0xffffff)
                        for i in 0..<24 {
                            let angle = Double(i)*Double.pi/12
                            var spoke = Path()
                            spoke.move(to: CGPoint(x: w*0.5, y: h*0.5))
                            spoke.addLine(to: CGPoint(
                                x: w*0.5+CGFloat(cos(angle))*h*0.125,
                                y: h*0.5+CGFloat(sin(angle))*h*0.125
                            ))
                            context.stroke(spoke,
                                with: .color(color(0x000080)),
                                lineWidth: h*0.007)
                        }

                    case .bn:
                        rect(0, 0, 1, 1, 0x006a4e)
                        disk(0.45, 0.5, 0.30, 0xf42a41)

                    case .ur:
                        rect(0, 0, 1, 1, 0x01411c)
                        rect(0, 0, 0.25, 1, 0xffffff)
                        disk(0.60, 0.53, 0.31, 0xffffff)
                        disk(0.66, 0.40, 0.275, 0x01411c)
                        star(0.75, 0.33, 0.12, 0xffffff,
                             rotation: 0.35)

                    case .ar:
                        rect(0, 0, 1, 1, 0x006c35)
                        // Miniature typographic representation.
                        context.draw(
                            Text(verbatim: "لا إله إلا الله")
                                .font(.system(size: h*0.25,
                                              weight: .semibold))
                                .foregroundColor(.white),
                            at: CGPoint(x: w*0.5, y: h*0.42)
                        )
                        rect(0.24, 0.71, 0.52, 0.045, 0xffffff)
                        rect(0.74, 0.69, 0.035, 0.09, 0xffffff)

                    case .he:
                        rect(0, 0, 1, 1, 0xffffff)
                        rect(0, 0.14, 1, 0.12, 0x0038b8)
                        rect(0, 0.74, 1, 0.12, 0x0038b8)
                        for rotation in [0.0, Double.pi] {
                            var triangle = Path()
                            for i in 0..<3 {
                                let angle = Double(i)*Double.pi*2/3
                                    - Double.pi/2 + rotation
                                let p = CGPoint(
                                    x: w*0.5+CGFloat(cos(angle))*h*0.22,
                                    y: h*0.5+CGFloat(sin(angle))*h*0.22
                                )
                                if i == 0 { triangle.move(to: p) }
                                else { triangle.addLine(to: p) }
                            }
                            triangle.closeSubpath()
                            context.stroke(triangle,
                                with: .color(color(0x0038b8)),
                                lineWidth: h*0.035)
                        }

                    case .fa:
                        stripes([0x239f40, 0xffffff, 0xda0000],
                                vertical: false)
                        // Compact representation of the central emblem.
                        context.draw(
                            Text(verbatim: "الله")
                                .font(.system(size: h*0.30,
                                              weight: .semibold))
                                .foregroundColor(color(0xda0000)),
                            at: CGPoint(x: w*0.5, y: h*0.50)
                        )

                    case .tr:
                        rect(0, 0, 1, 1, 0xe30a17)
                        crescent(0.39, 0.5, 0.26,
                                 0xffffff, 0xe30a17)
                        star(0.61, 0.5, 0.145, 0xffffff,
                             rotation: 0.3)

                    default: break
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 3.5, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5) }
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.white.opacity(0.15), .clear], startPoint: .top, endPoint: .bottom)
                        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        .allowsHitTesting(false)
                }
            } else {
                DesktopLanguageGlobe()
            }
        }
        .frame(width: 26, height: 17)
        .accessibilityHidden(true)
    }
}

// Fallback for languages without bundled artwork, with the flags' frame and finish.
private struct DesktopLanguageGlobe: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
            .fill(LinearGradient(colors: [ZagPalette.blue.opacity(0.78), ZagPalette.blue], startPoint: .top, endPoint: .bottom))
            .overlay {
                Image(systemName: "globe")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
            }
            .overlay { RoundedRectangle(cornerRadius: 3.5, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5) }
            .overlay(alignment: .top) {
                LinearGradient(colors: [.white.opacity(0.15), .clear], startPoint: .top, endPoint: .bottom)
                    .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                    .allowsHitTesting(false)
            }
    }
}

private struct DesktopLanguageMenuRow: View {
    let option: DesktopTranslationLibrary.Entry
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let palette = RefractionPalette(dark: scheme == .dark)
        Button(action: action) {
            HStack(spacing: 10) {
                DesktopLanguageFlag(metadata: option.metadata)
                Text(verbatim: DesktopLanguage.title(for: option.id)).font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(palette.primary)
                Spacer(minLength: 12)
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 34)
            .background(hovered || selected ? palette.subtle : Color.clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(RefractionHandCursor())
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct DesktopLanguageMenu: View {
    @AppStorage(DesktopLanguage.preferenceKey) private var language = DesktopLanguage.en.rawValue
    @Environment(\.colorScheme) private var scheme
    @State private var showing = false
    @State private var hovered = false
    var showsTitle = false
    private var selected: String { DesktopLanguage.resolvedID(language) }
    private var selectedMetadata: DesktopLanguageMetadata {
        DesktopLanguage.library.entry(selected)?.metadata ?? DesktopBundledLanguages.metadata("en")!
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let palette = RefractionPalette(dark: scheme == .dark)
        Button { showing.toggle() } label: {
            HStack(spacing: 5) {
                DesktopLanguageFlag(metadata: selectedMetadata)
                if showsTitle { Text(verbatim: DesktopLanguage.title(for: selected)).font(.system(size: 13, weight: .medium)) }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(palette.tertiary)
            }
            .padding(.horizontal, 7)
            .frame(height: 27)
            .fixedSize(horizontal: true, vertical: true)
            .background(hovered || showing ? palette.subtle : palette.ghost, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(palette.border, lineWidth: 0.7) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .modifier(RefractionHandCursor())
        .onHover { hovered = $0 }
        .accessibilityLabel(Text(DesktopLanguage.copy("Language")))
        .accessibilityValue(Text(verbatim: DesktopLanguage.title(for: selected)))
        .help(Text(DesktopLanguage.copy("Language")))
        .popover(isPresented: $showing, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 3) {
                Text(DesktopLanguage.copy("Language")).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.tertiary)
                    .padding(.horizontal, 9).padding(.top, 4).padding(.bottom, 3)
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            let options = DesktopLanguage.library.languages
                            ForEach(options) { option in
                                // Registered languages follow the bundled ones after a divider.
                                if option.origin != .bundled, option.id == options.first(where: { $0.origin != .bundled })?.id {
                                    Divider().padding(.horizontal, 8).padding(.vertical, 3)
                                }
                                DesktopLanguageMenuRow(option: option, selected: option.id == selected) {
                                    DesktopLanguage.reloadTranslations()
                                    DesktopLanguage.select(option.id)
                                    showing = false
                                }
                                .id(option.id)
                                if option.id == DesktopLanguage.enUS.rawValue { Divider().padding(.horizontal, 8).padding(.vertical, 3) }
                            }
                        }
                    }
                    .frame(height: min(360, CGFloat(DesktopLanguage.library.languages.count) * 37 + 8))
                    .onAppear { proxy.scrollTo(selected, anchor: .center) }
                }
            }
            .padding(8)
            .frame(width: 250)
            .background(palette.elevated)
        }
    }
}

private struct DesktopLanguageSettings: View {

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Section(DesktopLanguage.copy("Language")) {
            HStack {
                Text(DesktopLanguage.copy("Language"))
                Spacer()
                DesktopLanguageMenu(showsTitle: true)
            }
            HStack {
                Button(DesktopLanguage.copy("Open translation folder…")) {
                    // Missing files are created from the current wording; existing edits are never replaced.
                    do {
                        try DesktopLanguage.library.prepareFolder()
                        NSWorkspace.shared.open(DesktopLanguage.overrideDirectory)
                    } catch { NSSound.beep() }
                }
                Button(DesktopLanguage.copy("Reload Translations")) { DesktopLanguage.reloadTranslations() }
            }
            Text(verbatim: DesktopLanguage.copy("Save your JSON changes, then reload translations or select a language again."))
                .font(.caption).foregroundStyle(.secondary)
            DesktopTranslationControls()
            DesktopLanguageCredits()
        }
    }
}

// Compile-time guard: full-app update tests cannot operate on devices or credentials.
private let fullUpdateTest: Bool = {
    #if ZLOADER_FULL_UPDATE_TEST
    return true
    #else
    return false
    #endif
}()

// Ventura-compatible equivalents preserve the native Sonoma/Tahoe treatment
// where the newer API is available.
private func desktopAnimation(duration: Double) -> Animation {
    if #available(macOS 14, *) { return .smooth(duration: duration) }
    return .easeInOut(duration: duration)
}

private extension View {
    @ViewBuilder
    func desktopInitialChange<Value: Equatable>(of value: Value, perform: @escaping (Value) -> Void) -> some View {
        if #available(macOS 14, *) {
            self.onChange(of: value, initial: true) { _, next in perform(next) }
        } else {
            self.onAppear { perform(value) }.onChange(of: value, perform: perform)
        }
    }
}

@MainActor @ViewBuilder
private func desktopEmptyState(_ title: String, systemImage: String, description: Text? = nil) -> some View {
    if #available(macOS 14, *) {
        ContentUnavailableView(DesktopLanguage.copy(title), systemImage: systemImage, description: description)
    } else {
        VStack(spacing: 8) {
            Image(systemName: systemImage).font(.system(size: 32)).foregroundStyle(.secondary)
            Text(verbatim: DesktopLanguage.copy(title)).font(.headline)
            if let description { description.font(.caption).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
private func desktopIconButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Label(DesktopLanguage.copy(title), systemImage: systemImage) }
}

struct InstallerPrompt: Identifiable {
    let id = UUID()
    let message: String
    let secure: Bool
    let confirmation: String?
    let action: String?
}

// Native port of the production Refraction tokens.css, wp.css, pages.css
// and Digital Seal CSS (2026-11-28). No remote styles or credential WebView.
private struct RefractionPalette {
    let dark: Bool
    static let radius: CGFloat = 18
    static let tileSpacing: CGFloat = 8
    static let panelRadius: CGFloat = 28
    static let fieldHeight: CGFloat = 50
    static let sealHeight: CGFloat = 60
    static func rgb(_ value: UInt32) -> Color { ZagPalette.rgb(value) }
    var canvas: Color { Self.rgb(dark ? 0x05060c : 0xf7f9fd) }
    var elevated: Color { Self.rgb(dark ? 0x0d1020 : 0xffffff) }
    var sunken: Color { Self.rgb(dark ? 0x03040a : 0xeef2f9) }
    var primary: Color { Self.rgb(dark ? 0xf3f5fb : 0x0f1729) }
    var secondary: Color { Self.rgb(dark ? 0xa9b0c6 : 0x4a5670) }
    var tertiary: Color { Self.rgb(dark ? 0x8a92aa : 0x5d6782) }
    var accent: Color { Self.rgb(dark ? 0x8ea3ff : 0x2f4fd6) }
    var focus: Color { Self.rgb(dark ? 0x8ea3ff : 0x3a5ce8) }
    var live: Color { Self.rgb(dark ? 0x35cba5 : 0x0f9a7a) }
    /// Destructive actions; same values as the Windows "Danger" brush.
    var danger: Color { Self.rgb(dark ? 0xff6b6b : 0xc42b36) }
    var glass: Color { Self.rgb(dark ? 0x121628 : 0xffffff).opacity(dark ? 0.56 : 0.62) }
    var ghost: Color { Color.white.opacity(dark ? 0.03 : 0.55) }
    var subtle: Color { Self.rgb(dark ? 0xa0b4ff : 0x1e305a).opacity(0.10) }
    var border: Color { Self.rgb(dark ? 0xa0b4ff : 0x1e305a).opacity(dark ? 0.20 : 0.18) }
    var atmosphere: some View {
        ZStack {
            canvas
            RadialGradient(colors: [Self.rgb(0x13d5ed).opacity(dark ? 0.11 : 0.17), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 330)
            RadialGradient(colors: [Self.rgb(0xbc44e5).opacity(dark ? 0.14 : 0.13), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 300)
            RadialGradient(colors: [Self.rgb(dark ? 0x283cff : 0x4777f8).opacity(dark ? 0.17 : 0.10), .clear],
                           center: .bottomLeading, startRadius: 0, endRadius: 260)
        }
    }
}

private struct RefractionDialogChrome: ViewModifier {
    var width: CGFloat = 480
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let p = RefractionPalette(dark: scheme == .dark)
        content
            .foregroundStyle(p.primary)
            .font(.system(size: 16))
            .tint(p.focus)
            .padding(22)
            .frame(width: width)
            .background { p.atmosphere.ignoresSafeArea() }
    }
}

private struct RefractionFieldChrome: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let focused: Bool
    func body(content: Content) -> some View {
        let p = RefractionPalette(dark: scheme == .dark)
        content
            .font(.system(size: 16))
            .foregroundStyle(p.primary)
            .textFieldStyle(.plain)
            .padding(.horizontal, 16)
            .frame(minHeight: RefractionPalette.fieldHeight)
            .background(p.ghost, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous)
                .strokeBorder(focused ? p.focus : p.border, lineWidth: focused ? 2 : 1)
                .allowsHitTesting(false))
    }
}

private struct RefractionDialogHeader: View {
    let title: String
    let detail: String
    let symbol: String
    @Environment(\.colorScheme) private var scheme

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let p = RefractionPalette(dark: scheme == .dark)
        VStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(p.accent)
                .frame(height: 44)
                .accessibilityHidden(true)
            Text(verbatim: DesktopLanguage.copy(title)).font(.system(size: 28, weight: .bold)).tracking(-0.98)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: DesktopLanguage.engineMessage(detail)).font(.system(size: 14)).foregroundStyle(p.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

// Stationary spectrum, feathered progress mask, and independent green wave.
private struct RefractionSealSurface: View {
    let progress: Double
    let working: Bool
    let success: Bool
    var failed: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let radius = RefractionPalette.radius
    private var spectrum: LinearGradient {
        LinearGradient(stops: [
            .init(color: RefractionPalette.rgb(0x00c6ff), location: 0),
            .init(color: RefractionPalette.rgb(0x2f6bff), location: 0.36),
            .init(color: RefractionPalette.rgb(0x7b3cff), location: 0.68),
            .init(color: RefractionPalette.rgb(0xe23cf0), location: 1)
        ], startPoint: .leading, endPoint: .trailing)
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack {
                LinearGradient(colors: [RefractionPalette.rgb(0x151d42), RefractionPalette.rgb(0x0a0f26)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [RefractionPalette.rgb(0x748cff).opacity(0.30), .clear],
                               center: .top, startRadius: 0, endRadius: max(width * 0.65, 1))
                if working || failed || success {
                    ZStack {
                        spectrum
                        LinearGradient(colors: [RefractionPalette.rgb(0xd9577a), RefractionPalette.rgb(0xa8344f)],
                                       startPoint: .leading, endPoint: .trailing).opacity(failed ? 1 : 0)
                    }
                    .mask(alignment: .leading) {
                        feather(width: width, progress: success ? 1 : progress, edge: 30)
                    }
                    .animation(reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 1.1), value: progress)
                }
                LinearGradient(colors: [RefractionPalette.rgb(0x1fe27e), RefractionPalette.rgb(0x00c565), RefractionPalette.rgb(0x00a352)],
                               startPoint: .leading, endPoint: .trailing)
                    .mask(alignment: .leading) { feather(width: width, progress: success ? 1 : 0, edge: 80) }
                    .animation(reduceMotion ? nil : .timingCurve(0.5, 0, 0.3, 1, duration: 1.3), value: success)
                LinearGradient(stops: [
                    .init(color: .white.opacity(0.12), location: 0),
                    .init(color: .white.opacity(0.03), location: 0.44),
                    .init(color: .clear, location: 0.52),
                    .init(color: .black.opacity(0.06), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: [
                RefractionPalette.rgb(0x00c6ff).opacity(0.40),
                RefractionPalette.rgb(0xe23cf0).opacity(0.40)
            ], startPoint: .leading, endPoint: .trailing), lineWidth: 1))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.03), .white.opacity(0.16)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 1))
        }
        .shadow(color: RefractionPalette.rgb(0x4262f0).opacity(0.25), radius: 8, y: 5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    private func feather(width: CGFloat, progress: Double, edge: CGFloat) -> some View {
        let fraction = CGFloat(min(1, max(0, progress)))
        let leading = fraction * (width + edge)
        return HStack(spacing: 0) {
            Rectangle().fill(Color.white).frame(width: max(0, leading - edge))
            LinearGradient(colors: [.white, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: min(edge, leading))
            Spacer(minLength: 0)
        }.frame(width: width, alignment: .leading).clipped()
    }
}

private struct RefractionSelectedBorder: View {
    let selected: Bool
    let radius: CGFloat
    let fallback: Color
    var selectedWidth: CGFloat = 1.1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false

    // Exact spectrum, stroke and five-second rotation from ZagRepositoryFeaturedPill
    // (Feather/Views/Sources/Apps/SourceAppsView.swift).
    private let spectrum: [Color] = [
        Color(red: 0.00, green: 0.86, blue: 1.00),
        Color(red: 0.05, green: 0.37, blue: 1.00),
        Color(red: 0.42, green: 0.18, blue: 1.00),
        Color(red: 0.95, green: 0.16, blue: 0.89),
        Color(red: 0.00, green: 0.86, blue: 1.00)
    ]

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let shape = RoundedRectangle(cornerRadius: radius)
        Group {
            if selected {
                shape.strokeBorder(
                    AngularGradient(colors: spectrum, center: .center,
                                    angle: .degrees(rotating && !reduceMotion ? 360 : 0)),
                    lineWidth: selectedWidth
                )
                .onAppear {
                    guard !reduceMotion else { return }
                    withAnimation(.linear(duration: 5).repeatForever(autoreverses: false)) {
                        rotating = true
                    }
                }
                .onDisappear { rotating = false }
                .transition(reduceMotion ? .identity : .opacity)
            } else {
                shape.strokeBorder(fallback, lineWidth: 1)
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct RefractionSelectedDot: View {
    var diameter: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    // ZagAppleIDAccountLabel uses the platform's semantic Color.green.

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        ZStack {
            Circle().strokeBorder(Color.green.opacity(pulsing && !reduceMotion ? 0 : 0.45), lineWidth: 1)
                .frame(width: diameter + 2, height: diameter + 2)
                .scaleEffect(pulsing && !reduceMotion ? 1.8 : 1)
            Circle().fill(Color.green).frame(width: diameter, height: diameter)
        }
        .frame(width: (diameter + 2) * 1.8, height: (diameter + 2) * 1.8)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) {
                pulsing = true
            }
        }
        .onDisappear { pulsing = false }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Attach hover to the control itself, not to a decorative overlay.
private enum RefractionZagMenuBarMark {
    static func image() -> NSImage {
        // Canonical ZagSourcesTabIcon: 30pt canvas, 5.8pt rounded stroke.
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            let scale = min(rect.width, rect.height) / 30.0
            context.translateBy(x: rect.midX - 15 * scale, y: rect.midY - 15 * scale)
            context.scaleBy(x: scale, y: scale)
            context.setStrokeColor(CGColor(gray: 0, alpha: 1))
            context.setLineWidth(5.8)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 5.1, y: 6.6))
            path.addLine(to: CGPoint(x: 24.7, y: 6.6))
            path.addLine(to: CGPoint(x: 5.1, y: 23.4))
            path.addLine(to: CGPoint(x: 24.7, y: 23.4))
            context.addPath(path)
            context.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }
}

private struct RefractionZagDockMark: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 30
        let x = rect.midX - 15 * scale
        let y = rect.midY - 15 * scale
        func point(_ px: CGFloat, _ py: CGFloat) -> CGPoint {
            CGPoint(x: x + px * scale, y: y + py * scale)
        }
        var p = Path()
        p.move(to: point(5.1, 6.6))
        p.addLine(to: point(24.7, 6.6))
        p.addLine(to: point(5.1, 23.4))
        p.addLine(to: point(24.7, 23.4))
        return p
    }
}


private struct RefractionCursorRegion: NSViewRepresentable {
    let active: Bool

    func makeNSView(context: Context) -> CursorView {
        let view = CursorView(frame: .zero)
        view.active = active
        return view
    }

    func updateNSView(_ view: CursorView, context: Context) {
        view.active = active
        view.scheduleCursorRefresh()
    }

    final class CursorView: NSView {
        private var region: NSTrackingArea?
        private var refreshPending = false
        private var handApplied = false
        var active = false {
            didSet {
                guard active != oldValue else { return }
                window?.invalidateCursorRects(for: self)
                scheduleCursorRefresh()
            }
        }

        // The background never intercepts clicks, drags or keyboard focus.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self,
                name: NSWindow.didBecomeKeyNotification, object: nil)
            if let window {
                NotificationCenter.default.addObserver(self,
                    selector: #selector(windowBecameKey(_:)),
                    name: NSWindow.didBecomeKeyNotification, object: window)
                window.invalidateCursorRects(for: self)
            }
            scheduleCursorRefresh()
        }

        @objc private func windowBecameKey(_ notification: Notification) {
            scheduleCursorRefresh()
        }

        override func layout() {
            super.layout()
            scheduleCursorRefresh()
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            if active && !visibleRect.isEmpty {
                addCursorRect(visibleRect, cursor: .pointingHand)
            }
        }

        override func updateTrackingAreas() {
            if let region { removeTrackingArea(region) }
            let next = NSTrackingArea(rect: .zero,
                options: [.mouseEnteredAndExited, .cursorUpdate,
                          .activeInKeyWindow, .inVisibleRect],
                owner: self, userInfo: nil)
            addTrackingArea(next)
            region = next
            super.updateTrackingAreas()
            scheduleCursorRefresh()
        }

        private var pointerInside: Bool {
            guard let window, window.isKeyWindow || window.sheetParent?.isKeyWindow == true,
                  !isHiddenOrHasHiddenAncestor,
                  NSWindow.windowNumber(at: NSEvent.mouseLocation,
                                        belowWindowWithWindowNumber: 0) == window.windowNumber
            else { return false }
            return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }

        func scheduleCursorRefresh() {
            guard !refreshPending else { return }
            refreshPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshPending = false
                self.refreshCursor()
            }
        }

        private func refreshCursor() {
            guard pointerInside else { handApplied = false; return }
            if active {
                NSCursor.pointingHand.set()
                handApplied = true
            } else if handApplied {
                NSCursor.arrow.set()
                handApplied = false
            }
        }

        override func cursorUpdate(with event: NSEvent) { refreshCursor() }
        override func mouseEntered(with event: NSEvent) { refreshCursor() }
        override func mouseExited(with event: NSEvent) {
            handApplied = false
            // AppKit's cursor rectangles select the next region's cursor.
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }
}

private struct RefractionHandCursor: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    var actionable = true
    func body(content: Content) -> some View {
        content.onHover { inside in
            hovering = inside
            if inside && enabled && actionable { NSCursor.pointingHand.set() }
            else { NSCursor.arrow.set() }
        }
        .onChange(of: enabled && actionable) { active in
            if hovering {
                if active { NSCursor.pointingHand.set() }
                else { NSCursor.arrow.set() }
            }
        }
        .onDisappear {
            if hovering { NSCursor.arrow.set() }
        }
    }
}

// A secondary-click receiver belongs to the tile's own hit-test hierarchy.
// Never install an application-wide NSEvent monitor for each device: those
// monitors compete for the same events and can report the first device when
// the native backing view covers more than the SwiftUI row.
private struct RefractionDeviceContextTrigger: NSViewRepresentable {
    var enabled: Bool
    let action: () -> Void

    final class TriggerView: NSView {
        var enabled = false
        var action: (() -> Void)?

        private func isSecondaryClick(_ event: NSEvent) -> Bool {
            event.type == .rightMouseDown ||
                (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        }

        private func containsClick(_ event: NSEvent) -> Bool {
            guard enabled, let window, event.window === window,
                  !isHiddenOrHasHiddenAncestor else { return false }
            let point = convert(event.locationInWindow, from: nil)
            return bounds.contains(point) && visibleRect.contains(point)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Pass ordinary left clicks, hovering and scrolling through to
            // the existing SwiftUI device button.
            guard let event = NSApp.currentEvent, isSecondaryClick(event),
                  containsClick(event), super.hitTest(point) != nil else { return nil }
            return self
        }

        override func rightMouseDown(with event: NSEvent) {
            guard containsClick(event) else { return }
            action?()
        }

        override func mouseDown(with event: NSEvent) {
            guard isSecondaryClick(event), containsClick(event) else {
                super.mouseDown(with: event)
                return
            }
            action?()
        }
    }

    func makeNSView(context: Context) -> TriggerView { TriggerView(frame: .zero) }

    func updateNSView(_ view: TriggerView, context: Context) {
        view.enabled = enabled
        view.action = action
    }

    static func dismantleNSView(_ view: TriggerView, coordinator: ()) {
        view.enabled = false
        view.action = nil
    }
}

// Give every device its own concrete presentation host. A computed binding
// on a Button inside ForEach can resolve to the first native popover anchor
// when SwiftUI flattens the rows. The shared ID only arbitrates which menu
// may be open; the presentation state and anchor belong to the individual row.
private struct RefractionDeviceMenuAnchor<MenuContent: View>: ViewModifier {
    let deviceID: String
    let enabled: Bool
    @Binding var activeID: String?
    @State private var presented = false
    @ViewBuilder let menuContent: () -> MenuContent

    private func open() {
        guard enabled, !presented else { return }
        if activeID != deviceID { activeID = deviceID }
        presented = true
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                // Frontmost only for secondary clicks; the native hit-test
                // receiver returns nil for every ordinary pointer event.
                GeometryReader { geometry in
                    RefractionDeviceContextTrigger(enabled: enabled, action: open)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .accessibilityHidden(true)
                }
            }
            .background(alignment: .trailing) {
                // A stable, row-local anchor at the vertical centre of the
                // trailing edge, independent of the button's native host.
                Color.clear
                    .frame(width: 1, height: 1)
                    .popover(isPresented: $presented, attachmentAnchor: .rect(.bounds), arrowEdge: .trailing) {
                        menuContent()
                    }
            }
            .accessibilityAction(named: Text(DesktopLanguage.copy("Device options"))) { open() }
            .onChange(of: activeID) { id in
                if id != deviceID && presented { presented = false }
            }
            .onChange(of: presented) { visible in
                if !visible && activeID == deviceID { activeID = nil }
            }
            .onChange(of: enabled) { allowed in
                if !allowed && presented { presented = false }
            }
    }
}

private struct RefractionDeviceMenuLink: View {
    let title: String
    let systemImage: String
    var destructive = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let palette = RefractionPalette(dark: scheme == .dark)
        Button(action: action) {
            HStack(spacing: 9) {
                Group {
                    if systemImage == "zag.appletv.forget" {
                        Image(systemName: NSImage(systemSymbolName: "appletv", accessibilityDescription: nil) != nil ? "appletv" : "tv")
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "minus.circle.fill")
                                    .font(.system(size: 8, weight: .semibold))
                                    .offset(x: 3, y: 2)
                            }
                    } else if !systemImage.isEmpty {
                        Image(systemName: systemImage)
                    }
                }
                .frame(width: systemImage.isEmpty ? 0 : 18)
                .accessibilityHidden(true)
                Text(verbatim: DesktopLanguage.copy(title)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(enabled ? (destructive ? palette.danger : (hovered ? palette.accent : Color.primary)) : palette.secondary.opacity(0.55))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovered && enabled ? (destructive ? palette.danger : palette.accent).opacity(0.10) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(RefractionHandCursor())
        .onHover { hovered = $0 }
    }
}

private struct RefractionCommunityLink: View {
    let title: String
    let destination: URL
    let symbol: String
    var artwork: String? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var hovered = false

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let palette = RefractionPalette(dark: scheme == .dark)
        Button { openURL(destination) } label: {
            Group {
                if let artwork, let url = Bundle.main.url(forResource: artwork, withExtension: "svg"),
                   let image = NSImage(contentsOf: url) {
                    Image(nsImage: image).resizable().renderingMode(.template).scaledToFit()
                } else {
                    Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                }
            }
            .frame(width: 18, height: 18)
            .foregroundStyle(hovered ? palette.accent : palette.secondary)
            .frame(width: 30, height: 30)
            .background(hovered ? palette.accent.opacity(0.09) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(RefractionHandCursor())
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: hovered)
        .help(Text(verbatim: DesktopLanguage.copy(title)))
        .accessibilityLabel(DesktopLanguage.copy(title))
    }
}

private enum DesktopAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var nativeAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    @MainActor func apply() {
        // AppKit inherits the live system appearance when this override is nil.
        // Do not leave separate SwiftUI preferredColorScheme overrides on scenes.
        let desired = nativeAppearance
        guard NSApp.appearance?.name != desired?.name else { return }
        NSApp.appearance = desired
    }
}

@MainActor
private func notifyOperationCompletion(_ notice: RefractionNotice) {
    guard !fullUpdateTest, !NSApp.isActive,
          UserDefaults.standard.bool(forKey: "zLoader.completionNotifications"),
          notice.id == "operation-result" else { return }
    let content = UNMutableNotificationContent()
    content.title = DesktopLanguage.copy("Zag Loader")
    switch notice.kind {
    case .success: content.body = DesktopLanguage.copy("Your operation has completed.")
    case .warning: content.body = DesktopLanguage.copy("Your operation needs attention. Open Zag Loader for details.")
    case .error: content.body = DesktopLanguage.copy("Your operation did not complete. Open Zag Loader for details.")
    default: return
    }
    let request = UNNotificationRequest(identifier: "zloader-operation-" + notice.revision.uuidString,
                                        content: content, trigger: nil)
    Task { @MainActor in
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard UserDefaults.standard.bool(forKey: "zLoader.completionNotifications"),
              !NSApp.isActive,
              settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        try? await center.add(request)
    }
}

// ZAG_LOADER_HEADER_PARITY_121: same preference as Settings and the app delegate.
// ZAG_WEBSITE_THEME_PARITY_121: production .appearance, tokens.css/main.css.
// 30-point options, 3-point padding + 1-point border, 16-point SVG viewBox.
private struct RefractionHeaderAppearance: View {
    @AppStorage("zLoader.appearance") private var appearance = DesktopAppearance.system.rawValue
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: DesktopAppearance?
    @FocusState private var focused: DesktopAppearance?
    private let items: [DesktopAppearance] = [.system, .light, .dark]

    private var selectedIndex: Int { items.firstIndex { $0.rawValue == appearance } ?? 0 }

    private func selectedThumb(_ p: RefractionPalette) -> some View {
        let spectrum = LinearGradient(colors: [RefractionPalette.rgb(0x13d5ed),
            RefractionPalette.rgb(0x4777f8), RefractionPalette.rgb(0xbc44e5)],
            startPoint: .leading, endPoint: .trailing)
        return Capsule().fill(p.elevated)
            .shadow(color: p.dark ? .clear : RefractionPalette.rgb(0x162246).opacity(0.06), radius: 1, y: 1)
            .shadow(color: p.dark ? .clear : RefractionPalette.rgb(0x162246).opacity(0.05), radius: 7, y: 4)
            .overlay {
                if p.dark {
                    Capsule().stroke(RefractionPalette.rgb(0x96aaff).opacity(0.07), lineWidth: 1)
                        .padding(-0.5)
                    Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.06), .clear],
                        startPoint: .top, endPoint: .bottom), lineWidth: 1)
                }
            }
            .overlay { Capsule().strokeBorder(spectrum, lineWidth: 1).opacity(p.dark ? 0.8 : 0.3) }
            .frame(width: 30, height: 30)
    }

    private func option(_ item: DesktopAppearance, palette p: RefractionPalette) -> some View {
        let chosen = appearance == item.rawValue
        let title = item == .system ? "Automatic" : item.title
        let highlighted = chosen || hovered == item
        return Button {
            withAnimation(reduceMotion ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: 0.52)) {
                appearance = item.rawValue
            }
            item.apply()
        } label: {
            RefractionWebsiteAppearanceGlyph(item: item, ink: highlighted ? p.primary : p.tertiary)
                .frame(width: 16, height: 16)
                .animation(reduceMotion ? nil : .timingCurve(0.25, 1, 0.5, 1, duration: 0.38), value: highlighted)
                .frame(width: 30, height: 30)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focused($focused, equals: item)
        .modifier(RefractionHandCursor())
        .onHover { inside in
            if inside { hovered = item }
            else if hovered == item { hovered = nil }
        }
        .overlay {
            if focused == item {
                Capsule().strokeBorder(p.focus, lineWidth: 2).padding(-4)
                    .allowsHitTesting(false)
            }
        }
        .help(Text(verbatim: DesktopLanguage.copy(title)))
        .accessibilityLabel(Text(verbatim: DesktopLanguage.copy(title)))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    var body: some View {
        let p = RefractionPalette(dark: scheme == .dark)
        ZStack(alignment: .leading) {
            selectedThumb(p)
                .offset(x: CGFloat(selectedIndex) * 30)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                ForEach(items) { item in option(item, palette: p) }
            }
        }
        .frame(width: 90, height: 30)
        .padding(4)
        .background(p.glass, in: Capsule())
        .overlay { Capsule().strokeBorder(p.subtle, lineWidth: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("Appearance")))
    }
}

// Website SVG geometry (20x20 viewBox, 1.5 stroke), ported to native Canvas.
private struct RefractionWebsiteAppearanceGlyph: View {
    let item: DesktopAppearance
    let ink: Color
    var body: some View {
        Canvas { context, size in
            var ctx = context
            ctx.scaleBy(x: size.width / 20, y: size.height / 20)
            switch item {
            case .system:
                ctx.stroke(Path(ellipseIn: CGRect(x: 3.75, y: 3.75, width: 12.5, height: 12.5)),
                    with: .color(ink), lineWidth: 1.5)
                var path = Path()
                path.move(to: CGPoint(x: 10, y: 3.75))
                path.addRelativeArc(center: CGPoint(x: 10, y: 10), radius: 6.25,
                    startAngle: .degrees(-90), delta: .degrees(180))
                path.closeSubpath()
                ctx.fill(path, with: .color(ink))
            case .light:
                ctx.stroke(Path(ellipseIn: CGRect(x: 6.6, y: 6.6, width: 6.8, height: 6.8)),
                    with: .color(ink), lineWidth: 1.5)
                var rays = Path()
                let points: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                    (10,2.2,10,4.1),(10,15.9,10,17.8),(2.2,10,4.1,10),(15.9,10,17.8,10),
                    (4.5,4.5,5.8,5.8),(14.2,14.2,15.5,15.5),(4.5,15.5,5.8,14.2),(14.2,5.8,15.5,4.5)]
                for (x1,y1,x2,y2) in points {
                    rays.move(to: CGPoint(x: x1, y: y1)); rays.addLine(to: CGPoint(x: x2, y: y2))
                }
                ctx.stroke(rays, with: .color(ink), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            case .dark:
                var path = Path()
                path.move(to: CGPoint(x: 16.2, y: 12.4))
                // SVG A6.6 6.6 0 0 1 7.6 3.8 / a6.6 6.6 0 1 0 8.6 8.6.
                path.addRelativeArc(center: CGPoint(x: 13.713835714721704, y: 6.2861642852782955),
                    radius: 6.6, startAngle: .radians(1.1845741598653297), delta: .radians(2.343240660654031))
                path.addRelativeArc(center: CGPoint(x: 10.086164285278294, y: 9.913835714721703),
                    radius: 6.6, startAngle: .radians(-1.9570184937244635), delta: .radians(-3.9399446465255554))
                path.closeSubpath()
                ctx.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct RefractionVersionPill: View {
    @Environment(\.colorScheme) private var scheme

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let palette = RefractionPalette(dark: scheme == .dark)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        Text(DesktopLanguage.copy("Version {0} ({1})", arguments: [String(describing: version), String(describing: build)]))
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(palette.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(palette.ghost, in: Capsule())
            .overlay { Capsule().strokeBorder(palette.border, lineWidth: 1) }
            .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("Version {0}, build {1}", arguments: [String(describing: version), String(describing: build)])))
    }
}

private struct RefractionDonateButton: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var showingContribution = false
    @Environment(\.openURL) private var openURL

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let dark = scheme == .dark
        let palette = RefractionPalette(dark: dark)
        let rose = ZagPalette.rgb(dark ? 0xf4a4bf : 0xb43f71)
        let shape = Capsule()
        Button {
            showingContribution.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .accessibilityHidden(true)
                Text(DesktopLanguage.copy("Donate"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background {
                shape.fill(LinearGradient(
                    colors: [ZagPalette.rgb(hovered ? 0xb33b72 : 0xa92c65),
                             ZagPalette.rgb(hovered ? 0x784ac5 : 0x6540a8)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(hovered ? 0.32 : 0.16), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: rose.opacity(hovered ? 0.27 : 0.15), radius: hovered ? 7 : 4, y: 2)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .modifier(RefractionHandCursor())
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: hovered)
        .help(Text(verbatim: DesktopLanguage.copy("Support Zag Store and Zag Loader")))
        .popover(isPresented: $showingContribution, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Label(DesktopLanguage.copy("Support Zag Loader"), systemImage: "heart.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(rose)
                Text(DesktopLanguage.copy("Help support development, infrastructure and testing for Zag Store and Zag Loader. Contributions are entirely voluntary."))
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    guard let url = URL(string: "https://zagstore.app/contribute") else { return }
                    showingContribution = false
                    openURL(url)
                } label: {
                    HStack(spacing: 6) {
                        Text(DesktopLanguage.copy("Contribute"))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accent)
                }
                .buttonStyle(.plain)
                .modifier(RefractionHandCursor())
                .accessibilityHint(Text(verbatim: DesktopLanguage.copy("Opens the Zag Store contribution page in your browser")))
            }
            .padding(16)
            .frame(width: 260, alignment: .leading)
        }
    }
}

private struct RefractionDisclosureStyle: DisclosureGroupStyle {
    var prominent = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let palette = RefractionPalette(dark: scheme == .dark)
        VStack(alignment: .leading, spacing: 8) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    configuration.label
                        .font(.system(size: prominent ? 17 : 14, weight: .semibold))
                        .foregroundStyle(palette.primary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: prominent ? 13 : 11, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, prominent ? 10 : 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hovered ? palette.accent.opacity(0.07) : Color.clear,
                            in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(RefractionHandCursor())
            .onHover { hovered = $0 }
            .accessibilityValue(configuration.isExpanded ? DesktopLanguage.copy("Expanded") : DesktopLanguage.copy("Collapsed"))
            if configuration.isExpanded {
                configuration.content
                    .padding(.horizontal, 10)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -4)))
            }
        }
        .animation(reduceMotion ? nil : desktopAnimation(duration: 0.26), value: configuration.isExpanded)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: hovered)
    }
}

private struct RefractionSealButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white.opacity(enabled ? 1 : 0.55))
            .frame(maxWidth: .infinity, minHeight: RefractionPalette.sealHeight)
            .background { RefractionSealSurface(progress: 0, working: false, success: false) }
            .contentShape(RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
            .background {
                RefractionCursorRegion(active: enabled)
                    .accessibilityHidden(true)
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.982 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: configuration.isPressed)
    }
}

private struct RefractionCancelLink: View {
    let title: String
    var role: ButtonRole? = nil
    var danger: Bool = false
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Button(role: role, action: action) {
            Text(verbatim: DesktopLanguage.copy(title))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(danger ? RefractionPalette(dark: scheme == .dark).danger : RefractionPalette(dark: scheme == .dark).accent)
                .underline(hovering && enabled)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            RefractionCursorRegion(active: enabled)
                .accessibilityHidden(true)
        }
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
    }
}

private struct RefractionQuietButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let p = RefractionPalette(dark: scheme == .dark)
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(p.accent)
            .padding(.horizontal, 14)
            .frame(minHeight: 38)
            .background(p.ghost.opacity(configuration.isPressed ? 0.6 : 1),
                        in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous).strokeBorder(p.subtle).allowsHitTesting(false))
    }
}

// BEGIN REFRACTION STANDARD DIALOGS
private struct RefractionStandardDialog: View {
    let title: String
    let detail: String
    let symbol: String
    let primary: String
    var secondary: String? = nil
    var cancel: String? = "Cancel"
    var destructive = false
    var defaultPrimary = true
    var checksum = false
    let respond: (Int, String) -> Void
    @State private var input = ""
    @FocusState private var focused: Bool

    private var digest: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        !checksum || digest.range(of: #"^[0-9a-fA-F]{64}$"#, options: .regularExpression) != nil
    }
    private var primaryButton: some View {
        Button { if valid { respond(0, digest.lowercased()) } } label: {
            Text(verbatim: DesktopLanguage.copy(primary)).frame(maxWidth: .infinity)
        }
        .buttonStyle(RefractionSealButtonStyle())
        .modifier(RefractionHandCursor(actionable: valid))
        .disabled(!valid)
        .accessibilityLabel(Text(verbatim: DesktopLanguage.copy(primary)))
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        VStack(spacing: 16) {
            RefractionDialogHeader(title: title, detail: detail, symbol: symbol)
            if checksum {
                TextField(DesktopLanguage.copy("64-character SHA-256"), text: $input).environment(\.layoutDirection, .leftToRight)
                    .focused($focused)
                    .modifier(RefractionFieldChrome(focused: focused))
                    .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("SHA-256 checksum")))
                    .onSubmit { if valid { respond(0, digest.lowercased()) } }
                Text(DesktopLanguage.copy("Supply the complete 64-character checksum."))
                    .font(.caption).foregroundStyle(.red)
                    .opacity(input.isEmpty || valid ? 0 : 1)
                    .accessibilityHidden(input.isEmpty || valid)
            }
            if destructive {
                Button(role: .destructive) { respond(0, "") } label: {
                    Text(verbatim: DesktopLanguage.copy(primary)).font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.red).frame(maxWidth: .infinity, minHeight: RefractionPalette.sealHeight)
                        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: RefractionPalette.radius))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(RefractionHandCursor())
            } else if defaultPrimary {
                primaryButton.keyboardShortcut(.defaultAction)
            } else {
                primaryButton
            }
            if let secondary {
                RefractionCancelLink(title: secondary) { respond(1, "") }
            }
            if let cancel {
                RefractionCancelLink(title: cancel, role: .cancel) { respond(2, "") }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .modifier(RefractionDialogChrome())
        .onAppear {
            if checksum { DispatchQueue.main.async { focused = true } }
        }
        .onExitCommand { respond(cancel != nil ? 2 : (defaultPrimary && !checksum && !destructive ? 0 : 2), "") }
    }
}

/// Use the regular AppKit event loop. A SwiftUI-hosted sheet is attached
/// to a normal key window when possible; menu/startup and already-sheeted
/// contexts use an ordinary independently closable window instead.
@MainActor
private final class RefractionModal: NSObject, NSWindowDelegate {
    typealias Answer = (choice: Int, text: String)
    private static var current: RefractionModal?
    static var isPresenting: Bool { current != nil }

    private let window: NSWindow
    private weak var owner: NSWindow?
    private weak var sheetParent: NSWindow?
    private var completion: CheckedContinuation<Answer, Never>?

    private init(window: NSWindow, owner: NSWindow?, completion: CheckedContinuation<Answer, Never>) {
        self.window = window
        self.owner = owner
        self.completion = completion
        super.init()
        window.delegate = self
        if let owner {
            NotificationCenter.default.addObserver(self, selector: #selector(ownerWillClose(_:)),
                name: NSWindow.willCloseNotification, object: owner)
        }
    }

    static func ask(title: String, detail: String, symbol: String = "info.circle",
                    primary: String = "OK", secondary: String? = nil,
                    cancel: String? = "Cancel", destructive: Bool = false,
                    defaultPrimary: Bool = true, checksum: Bool = false) async -> Answer {
        guard current == nil, !Task.isCancelled else { return (2, "") }
        return await withCheckedContinuation { continuation in
            let owner = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
                .first(where: { $0.isVisible && !($0 is NSSavePanel) })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 240),
                                  styleMask: [.titled, .closable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = title
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            let session = RefractionModal(window: window, owner: owner, completion: continuation)
            current = session
            let content = RefractionStandardDialog(title: title, detail: detail, symbol: symbol,
                primary: primary, secondary: secondary, cancel: cancel, destructive: destructive,
                defaultPrimary: defaultPrimary, checksum: checksum) { [weak session] choice, text in
                    session?.finish(choice: choice, text: text)
                }
            let host = NSHostingController(rootView: content
                .environment(\.layoutDirection, DesktopLanguage.layoutDirection(for: DesktopLanguage.currentID)))
            window.contentViewController = host
            host.view.layoutSubtreeIfNeeded()
            let size = host.view.fittingSize
            window.setContentSize(NSSize(width: max(480, size.width), height: max(240, size.height + 24)))
            if let owner, owner.isVisible, owner.sheetParent == nil, owner.attachedSheet == nil {
                session.sheetParent = owner
                owner.beginSheet(window) { [weak session] _ in
                    session?.finish(choice: 2, text: "")
                }
            } else {
                window.center()
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    @objc private func ownerWillClose(_ notification: Notification) {
        finish(choice: 2, text: "")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        finish(choice: 2, text: "")
        return false
    }

    private func finish(choice: Int, text: String) {
        // Exactly one result, even when close and sheet completion coincide.
        guard let completion else { return }
        self.completion = nil
        NotificationCenter.default.removeObserver(self)
        window.delegate = nil
        if let parent = sheetParent, parent.attachedSheet === window {
            parent.endSheet(window)
        }
        window.orderOut(nil)
        if Self.current === self { Self.current = nil }
        completion.resume(returning: (choice, text))
    }
}
// END REFRACTION STANDARD DIALOGS

// BEGIN REFRACTION CODE EDIT MODEL
private enum RefractionCodeEdit {
    static func insert(_ raw: String, into digits: [String], at index: Int) -> (digits: [String], focus: Int)? {
        guard digits.count == 6, digits.indices.contains(index) else { return nil }
        let clean = raw.filter { !$0.isWhitespace && $0 != "-" }
        guard !clean.isEmpty, clean.count <= 6,
              clean.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let start = clean.count == 6 ? 0 : index
        guard start + clean.count <= 6 else { return nil }
        var values = digits
        for (offset, digit) in clean.enumerated() { values[start + offset] = String(digit) }
        return (values, min(5, start + clean.count))
    }
    static func erase(_ digits: [String], at index: Int, backward: Bool) -> (digits: [String], focus: Int)? {
        guard digits.count == 6, digits.indices.contains(index) else { return nil }
        var values = digits
        let target = backward && values[index].isEmpty ? max(0, index - 1) : index
        values[target] = ""
        return (values, target)
    }
    static func valid(_ digits: [String]) -> Bool {
        digits.count == 6 && digits.allSatisfy { $0.count == 1 && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }
}
// END REFRACTION CODE EDIT MODEL

// Each digit is a real native text editor, not a hidden field or a decorative box.
// Override AppKit insertion and paste so replacement never concatenates old digits.
private final class RefractionDigitView: NSTextView {
    var index = 0
    var receive: ((String, Int) -> Void)?
    var navigate: ((Int, Bool) -> Void)?
    var erase: ((Int, Bool) -> Void)?
    var verify: (() -> Void)?
    var borderColor = NSColor.separatorColor
    var activeColor = NSColor.controlAccentColor
    var complete = false

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        if let value = insertString as? String { receive?(value, index) }
        else if let value = insertString as? NSAttributedString { receive?(value.string, index) }
    }
    override func paste(_ sender: Any?) {
        if let value = NSPasteboard.general.string(forType: .string) { receive?(value, index) }
    }
    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }
    override func cut(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        super.copy(sender)
        erase?(index, false)
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51: erase?(index, true)
        case 117: erase?(index, false)
        case 123: navigate?(index - 1, false)
        case 124: navigate?(index + 1, false)
        case 48:
            let previous = event.modifierFlags.contains(.shift)
            navigate?(index + (previous ? -1 : 1), true)
        case 36, 76: verify?()
        default: super.keyDown(with: event)
        }
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { refreshBorder(focused: true) }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { refreshBorder(focused: false) }
        return accepted
    }
    func refreshBorder(focused: Bool) {
        layer?.borderColor = (focused ? activeColor : borderColor).cgColor
        layer?.borderWidth = focused || complete ? 2 : 1
    }
}

private final class RefractionDigitStack: NSStackView {
    var fields: [RefractionDigitView] = []
    private var didFocus = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !didFocus else { return }
        didFocus = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let first = self.fields.first else { return }
            self.window?.makeFirstResponder(first)
        }
    }
}

private struct RefractionCodeInput: NSViewRepresentable {
    @Binding var digits: [String]
    @Binding var invalidPaste: Bool
    let palette: RefractionPalette
    let onVerify: () -> Void

    @MainActor final class Coordinator {
        var parent: RefractionCodeInput
        weak var stack: RefractionDigitStack?
        private var completionTask: Task<Void, Never>?
        init(_ parent: RefractionCodeInput) { self.parent = parent }

        func cancelCompletion() {
            completionTask?.cancel()
            completionTask = nil
        }
        func scheduleCompletion() {
            cancelCompletion()
            guard RefractionCodeEdit.valid(parent.digits), !parent.invalidPaste else { return }
            let expected = parent.digits
            completionTask = Task { @MainActor [weak self] in
                // Leave the completed green cells visible before submitting.
                do { try await Task.sleep(nanoseconds: 300_000_000) }
                catch { return }
                guard !Task.isCancelled, let self,
                      self.stack?.window?.isVisible == true,
                      self.parent.digits == expected, !self.parent.invalidPaste else { return }
                self.completionTask = nil
                self.parent.onVerify()
            }
        }
        func verifyNow() {
            cancelCompletion()
            guard RefractionCodeEdit.valid(parent.digits), !parent.invalidPaste else { return }
            parent.onVerify()
        }
        func focus(_ index: Int, tab: Bool = false) {
            guard let stack else { return }
            if stack.fields.indices.contains(index) {
                stack.window?.makeFirstResponder(stack.fields[index])
            } else if tab {
                if index < 0 { stack.window?.selectPreviousKeyView(stack) }
                else { stack.window?.selectNextKeyView(stack) }
            }
        }
        func apply(_ values: [String]) {
            parent.digits = values
            if let stack { parent.render(stack, values: values) }
        }
        func receive(_ raw: String, at index: Int) {
            cancelCompletion()
            guard let edit = RefractionCodeEdit.insert(raw, into: parent.digits, at: index) else {
                parent.invalidPaste = true
                if let stack { parent.render(stack, values: parent.digits) }
                return
            }
            parent.invalidPaste = false
            apply(edit.digits)
            focus(edit.focus)
            scheduleCompletion()
        }
        func erase(_ index: Int, backward: Bool) {
            cancelCompletion()
            guard let edit = RefractionCodeEdit.erase(parent.digits, at: index, backward: backward) else { return }
            parent.invalidPaste = false
            apply(edit.digits)
            focus(edit.focus)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> RefractionDigitStack {
        let stack = RefractionDigitStack()
        // Code digits keep left-to-right order in every interface language.
        stack.userInterfaceLayoutDirection = .leftToRight
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fillEqually
        stack.spacing = 8
        context.coordinator.stack = stack
        for index in 0..<6 {
            let field = RefractionDigitView(frame: .zero)
            field.index = index
            field.isRichText = false
            field.importsGraphics = false
            field.isAutomaticLinkDetectionEnabled = false
            field.isAutomaticDataDetectionEnabled = false
            field.allowsUndo = false
            field.isAutomaticTextCompletionEnabled = false
            field.isAutomaticSpellingCorrectionEnabled = false
            field.isAutomaticQuoteSubstitutionEnabled = false
            field.isAutomaticDashSubstitutionEnabled = false
            field.isVerticallyResizable = false
            field.isHorizontallyResizable = false
            field.textContainer?.widthTracksTextView = true
            field.textContainer?.heightTracksTextView = true
            field.textContainer?.lineFragmentPadding = 0
            field.textContainerInset = NSSize(width: 0, height: 11)
            field.font = .monospacedSystemFont(ofSize: 22, weight: .medium)
            field.alignment = .center
            field.drawsBackground = false
            field.wantsLayer = true
            field.layer?.cornerRadius = RefractionPalette.radius
            field.focusRingType = .none
            field.setAccessibilityLabel(DesktopLanguage.copy("Verification digit {0} of 6", arguments: [String(describing: index + 1)]))
            field.receive = { [weak coordinator = context.coordinator] value, index in coordinator?.receive(value, at: index) }
            field.navigate = { [weak coordinator = context.coordinator] index, tab in coordinator?.focus(index, tab: tab) }
            field.erase = { [weak coordinator = context.coordinator] index, backward in coordinator?.erase(index, backward: backward) }
            field.verify = { [weak coordinator = context.coordinator] in coordinator?.verifyNow() }
            stack.addArrangedSubview(field)
            field.translatesAutoresizingMaskIntoConstraints = false
            field.heightAnchor.constraint(equalToConstant: RefractionPalette.fieldHeight).isActive = true
            stack.fields.append(field)
        }
        return stack
    }
    static func dismantleNSView(_ stack: RefractionDigitStack, coordinator: Coordinator) {
        coordinator.cancelCompletion()
        for field in stack.fields {
            field.receive = nil; field.navigate = nil; field.erase = nil; field.verify = nil
            field.string = ""
        }
        coordinator.stack = nil
    }
    func updateNSView(_ stack: RefractionDigitStack, context: Context) {
        context.coordinator.parent = self
        if !RefractionCodeEdit.valid(digits) || invalidPaste {
            context.coordinator.cancelCompletion()
        }
        render(stack, values: digits)
    }

    func render(_ stack: RefractionDigitStack, values: [String]) {
        let complete = RefractionCodeEdit.valid(values) && !invalidPaste
        for (index, field) in stack.fields.enumerated() {
            if field.string != values[index] { field.string = values[index] }
            field.complete = complete
            field.textColor = NSColor(complete ? palette.live : palette.primary)
            field.insertionPointColor = NSColor(complete ? palette.live : palette.focus)
            field.layer?.backgroundColor = NSColor(complete ? palette.live.opacity(0.12) : palette.ghost).cgColor
            field.borderColor = NSColor(complete ? palette.live : palette.border)
            field.activeColor = NSColor(complete ? palette.live : palette.focus)
            field.refreshBorder(focused: field.window?.firstResponder === field)
        }
    }
}

private struct CertificateReplacementSheet: View {
    struct Candidate: Identifiable {
        let id: Int
        let name: String
        let expires: String
        let serial: String
    }
    let prompt: InstallerPrompt
    let answer: (String) -> Void
    let cancel: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var selection: Int?
    private var candidates: [Candidate] {
        prompt.message.components(separatedBy: "\n").dropFirst().compactMap { line in
            let fields = line.components(separatedBy: "\t")
            guard fields.count == 4, let id = Int(fields[0]), (0..<16).contains(id) else { return nil }
            return Candidate(id: id, name: fields[1], expires: fields[2], serial: fields[3])
        }
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let palette = RefractionPalette(dark: scheme == .dark)
        VStack(spacing: 16) {
            RefractionDialogHeader(title: "Replace development certificate",
                                   detail: "No matching signing key was found for this Apple ID’s existing development certificates. Choose a certificate to replace.",
                                   symbol: "exclamationmark.shield")
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(candidates) { candidate in
                        Button {
                            selection = candidate.id
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "person.crop.rectangle").font(.title2)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(candidate.name).font(.system(size: 15, weight: .semibold))
                                    Text(DesktopLanguage.copy("Expires {0}", arguments: [String(describing: candidate.expires)])).font(.caption)
                                    Text(DesktopLanguage.copy("Serial ending {0}", arguments: [String(describing: candidate.serial)])).font(.system(.caption, design: .monospaced))
                                }
                                Spacer(minLength: 8)
                                Image(systemName: selection == candidate.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selection == candidate.id ? palette.accent : Color.secondary)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.ghost, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous)
                                    .strokeBorder(selection == candidate.id ? palette.accent : palette.subtle)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .modifier(RefractionHandCursor())
                        .accessibilityAddTraits(selection == candidate.id ? .isSelected : [])
                    }
                }
            }
            .frame(height: min(CGFloat(candidates.count) * 88, 240))
            Label(DesktopLanguage.copy("Apps signed with the selected certificate may stop working on all devices. Only that certificate will be revoked; a replacement will be requested automatically."), systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            Button(DesktopLanguage.copy("Revoke & Continue")) {
                if let selection, candidates.contains(where: { $0.id == selection }) {
                    answer("revoke:\(selection)")
                }
            }
            .buttonStyle(RefractionSealButtonStyle())
            .modifier(RefractionHandCursor())
            .disabled(selection == nil)
            RefractionCancelLink(title: "Cancel") { cancel() }
                .keyboardShortcut(.cancelAction)
        }
        .modifier(RefractionDialogChrome())
        .interactiveDismissDisabled()
    }
}

private struct CertificateRecoverySheet: View {
    let prompt: InstallerPrompt
    let answer: (String) -> Void
    let cancel: () -> Void
    @State private var selectedFile: URL?
    private var filePrompt: Bool { prompt.message == "Existing development certificate (.p12): " }
    private var recovery: Bool { prompt.message.hasPrefix("Apple development certificate recovery: ") }
    private var pending: Bool { prompt.message.hasPrefix("Apple pending certificate ") }
    private var canImport: Bool { !prompt.message.hasPrefix("Apple pending certificate retry: ") }
    private var localNotFound: Bool { prompt.message.hasSuffix("No matching exportable key on this Mac.") }
    private var protectedLegacyKey: Bool { prompt.message == "Apple development certificate recovery: protected legacy key" }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        VStack(spacing: 16) {
            RefractionDialogHeader(title: filePrompt ? "Import signing identity" : "Development certificate",
                                   detail: filePrompt ? "Choose a password-protected certificate exported from Keychain or your signing tool." :
                                   (pending ? "An earlier request is unconfirmed. You can retry with the original key or reuse an existing certificate if available." :
                                    (recovery ? "No matching signing key was found. Reuse an existing signing identity to continue." :
                                    "Apple already lists certificates for this team. Reuse an existing identity or request a new certificate.")),
                                   symbol: "lock.shield")
            if filePrompt {
                Button {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = ["p12", "pfx"].compactMap { UTType(filenameExtension: $0) }
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK { selectedFile = panel.url }
                } label: {
                    Label(selectedFile?.lastPathComponent ?? DesktopLanguage.copy("Choose certificate…"), systemImage: "doc.badge.plus")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(RefractionQuietButtonStyle())
                .modifier(RefractionHandCursor())
                Button(DesktopLanguage.copy("Continue")) {
                    if let selectedFile { answer(selectedFile.path) }
                }
                .buttonStyle(RefractionSealButtonStyle())
                .modifier(RefractionHandCursor())
                .keyboardShortcut(.defaultAction)
                .disabled(selectedFile == nil)
            } else {
                if canImport {
                    if protectedLegacyKey {
                        Button(DesktopLanguage.copy("Restore original saved signing key")) { answer("legacy") }
                            .buttonStyle(RefractionSealButtonStyle())
                            .modifier(RefractionHandCursor())
                        Text(DesktopLanguage.copy("This one-time restore may require your Mac password. Only the original signing key will be accessed."))
                            .font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    } else if !localNotFound {
                        Button(DesktopLanguage.copy("Find certificate on this Mac")) { answer("mac") }
                            .buttonStyle(RefractionSealButtonStyle())
                            .modifier(RefractionHandCursor())
                            .keyboardShortcut(.defaultAction)
                        Text(DesktopLanguage.copy("Zag Loader will check for a matching certificate and private key in your Keychain. macOS may ask permission to access the key."))
                            .font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    } else {
                        Text(DesktopLanguage.copy("No matching exportable signing identity was found in your Mac’s Keychain."))
                            .font(.callout).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    Button(DesktopLanguage.copy("Import certificate (.p12)")) { answer("import") }
                        .buttonStyle(RefractionQuietButtonStyle())
                        .modifier(RefractionHandCursor())
                }
                if pending {
                    Button(DesktopLanguage.copy("Retry certificate request")) { answer("retry") }
                        .buttonStyle(RefractionSealButtonStyle())
                .modifier(RefractionHandCursor())
                } else if !recovery {
                    Button(DesktopLanguage.copy("Request new certificate")) { answer("create") }
                        .buttonStyle(RefractionQuietButtonStyle())
                .modifier(RefractionHandCursor())
                }
                Text(pending ? DesktopLanguage.copy("A retry may issue another certificate if the previous request succeeded. No certificates will be revoked.") :
                     "No existing certificates will be revoked. Your imported key is stored in this Mac’s Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            RefractionCancelLink(title: "Cancel") { if recovery || pending { answer("stop") } else { cancel() } }
                .keyboardShortcut(.cancelAction)
        }
        .modifier(RefractionDialogChrome())
        .interactiveDismissDisabled()
    }
}

private struct AppleVerificationSheet: View {
    let prompt: InstallerPrompt
    let answer: (String) -> Void
    let cancel: () -> Void
    @State private var digits = Array(repeating: "", count: 6)
    @State private var invalidPaste = false
    @State private var answered = false
    @Environment(\.colorScheme) private var scheme
    private var palette: RefractionPalette { .init(dark: scheme == .dark) }

    private var lines: [String] { prompt.message.components(separatedBy: "\n") }
    private var options: Bool { prompt.message.hasPrefix("Apple verification options:") }
    private var active: Bool { !options || lines.contains { $0.hasPrefix("c — ") } }
    private var sms: [(String, String)] {
        lines.compactMap { line in
            let parts = line.components(separatedBy: " — SMS to number ending in ")
            guard parts.count == 2, let index = Int(parts[0]), (1...20).contains(index),
                  parts[1].count == 2, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return (String(index), parts[1])
        }
    }
    private var guidance: String {
        lines.dropFirst().filter {
            !$0.contains(" — ") && !$0.hasPrefix("Paste your") &&
            !$0.hasPrefix("Enter your choice") && !$0.hasPrefix("Choose a delivery method")
        }.joined(separator: "\n")
    }
    private var code: String { digits.joined() }
    private var valid: Bool { RefractionCodeEdit.valid(digits) && !invalidPaste && !answered }
    private func submit(_ value: String) {
        guard !answered else { return }
        if value.count == 6 { guard valid, value == code else { return } }
        answered = true
        digits = Array(repeating: "", count: 6)
        answer(value)
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        VStack(spacing: 16) {
            RefractionDialogHeader(title: "Apple ID verification",
                                   detail: active ? "Enter the six-digit verification code." : "Choose how to receive your verification code.",
                                   symbol: "lock.shield")
            if options && !guidance.isEmpty && guidance.trimmingCharacters(in: .whitespacesAndNewlines) != "A verification challenge is active." {
                Text(verbatim: DesktopLanguage.copy(guidance)).font(.system(size: 14)).foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(palette.ghost, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous).strokeBorder(palette.subtle))
            }
            if active {
                VStack(spacing: 10) {
                    RefractionCodeInput(digits: $digits, invalidPaste: $invalidPaste, palette: palette,
                                        onVerify: { if valid { submit(code) } })
                        .frame(height: RefractionPalette.fieldHeight)
                    if invalidPaste {
                        Text(DesktopLanguage.copy("Enter exactly six digits.")).font(.caption).foregroundStyle(.red)
                    }
                }
                Button { if valid { submit(code) } } label: {
                    Text(DesktopLanguage.copy("Verify")).frame(maxWidth: .infinity)
                }
                .buttonStyle(RefractionSealButtonStyle())
                .modifier(RefractionHandCursor())
                .keyboardShortcut(.defaultAction).disabled(!valid)
            }
            if options {
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    Text(DesktopLanguage.copy("Didn't receive a code?")).font(.headline)
                    if active {
                        Button { submit("r") } label: {
                            Label(DesktopLanguage.copy("Resend verification code"), systemImage: "arrow.clockwise")
                        }.buttonStyle(RefractionQuietButtonStyle())
                    .modifier(RefractionHandCursor())
                    }
                    Button { submit("d") } label: {
                        Label(DesktopLanguage.copy("Send to trusted Apple devices"), systemImage: "iphone")
                    }.buttonStyle(RefractionQuietButtonStyle())
                    .modifier(RefractionHandCursor())
                    ForEach(sms.map { $0.0 }, id: \.self) { index in
                        if let number = sms.first(where: { $0.0 == index }) {
                            Button { submit(index) } label: {
                                Label(DesktopLanguage.copy("Send SMS to ••") + DesktopLanguage.technical(number.1), systemImage: "message")
                            }.buttonStyle(RefractionQuietButtonStyle())
                        .modifier(RefractionHandCursor())
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            RefractionCancelLink(title: "Cancel", role: .cancel) {
                guard !answered else { return }
                answered = true
                digits = Array(repeating: "", count: 6)
                cancel()
            }
                .keyboardShortcut(.cancelAction)
        }
        .modifier(RefractionDialogChrome())
        .onDisappear { digits = Array(repeating: "", count: 6) }
        .interactiveDismissDisabled()
    }
}

private struct InstallerProgressControl: View {
    let title: String
    let milestone: String
    let progress: Double
    let measuredPercent: Int?
    let busy: Bool
    let enabled: Bool
    let success: Bool
    let failed: Bool
    /// Catalogue key of the cancel link (DesktopOperationScope), or nil.
    var cancelTitle: String? = "Cancel installation"
    var copyDiagnostics: (() -> Void)? = nil
    let action: () -> Void
    let cancel: () -> Void

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        VStack(spacing: 8) {
            ZStack {
                RefractionSealSurface(progress: busy ? progress : 0, working: busy, success: success && !failed, failed: false)
                if busy {
                    HStack(spacing: 7) {
                        Text(verbatim: DesktopLanguage.copy(milestone)).lineLimit(1).minimumScaleFactor(0.7)
                        if let measuredPercent {
                            Text("\(measuredPercent)%").monospacedDigit()
                        }
                    }
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.28), radius: 1, y: 1)
                    .padding(.horizontal, 12)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(DesktopLanguage.copy(milestone))
                    .accessibilityValue(measuredPercent.map { DesktopLanguage.copy("{0} percent of current operation", arguments: [String(describing: $0)]) } ?? DesktopLanguage.copy("In progress"))
                } else {
                    Button(action: action) {
                        Text(verbatim: DesktopLanguage.copy(title))
                            .font(.system(size: 20, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(.white.opacity(enabled ? 1 : 0.55))
                            .shadow(color: .black.opacity(0.28), radius: 1, y: 1)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .modifier(RefractionHandCursor(actionable: enabled))
                    .disabled(!enabled)
                }
            }
            .frame(height: RefractionPalette.sealHeight)
            if busy, let cancelTitle {
                RefractionCancelLink(title: cancelTitle, action: cancel)
            } else if failed, let copyDiagnostics {
                RefractionCancelLink(title: "Copy Diagnostics", danger: true, action: copyDiagnostics)
            }
        }
    }
}

struct DesktopAppIDRow: Identifiable {
    let identifier: String
    let name: String
    let expires: Date?
    var id: String { identifier }
}

// BEGIN DESKTOP APP ID INVENTORY MODEL
struct DesktopAppIDGroup: Identifiable {
    let parent: DesktopAppIDRow
    let children: [DesktopAppIDRow]
    var id: String { parent.identifier }

    static func group(_ rows: [DesktopAppIDRow]) -> [Self] {
        // Only a real, present, non-wildcard parent establishes a group.
        // Never infer ownership from a similar label or opaque hash.
        let ordered = rows.sorted { $0.identifier < $1.identifier }
        var roots: [DesktopAppIDRow] = []
        var children: [String: [DesktopAppIDRow]] = [:]
        for row in ordered {
            if let parent = roots.first(where: {
                !$0.identifier.contains("*") && row.identifier.hasPrefix($0.identifier + ".")
            }) {
                children[parent.identifier, default: []].append(row)
            } else {
                roots.append(row)
            }
        }
        return roots.map { Self(parent: $0, children: children[$0.identifier] ?? []) }
            .sorted {
                let left = ([$0.parent] + $0.children).compactMap(\.expires).min() ?? .distantFuture
                let right = ([$1.parent] + $1.children).compactMap(\.expires).min() ?? .distantFuture
                return left == right ? $0.id < $1.id : left < right
            }
    }
}

struct DesktopAppIDSnapshot {
    let account: String
    let team: String
    let rows: [DesktopAppIDRow]
    let maximum: Int?
    let available: Int?
    let checkedAt: Date

    func nextExpiry(now: Date = .now) -> Date? {
        rows.compactMap(\.expires).filter { $0 > now }.min()
    }
}
// END DESKTOP APP ID INVENTORY MODEL

// BEGIN REFRACTION NOTICE MODEL
enum RefractionNoticeKind: String, Equatable {
    case success, information, warning, error
}

enum RefractionNoticeScope: String, Equatable {
    case accounts, devices, application, operation
}

struct RefractionNotice: Identifiable, Equatable {
    let id: String
    let scope: RefractionNoticeScope
    let kind: RefractionNoticeKind
    let title: String
    var detail: String? = nil
    var dismissible: Bool = true
    var actionTitle: String? = nil
    // Nil means the notice stays until dismissed or its condition is resolved.
    var lifetime: TimeInterval? = nil
    let revision = UUID()

    func matches(_ other: Self) -> Bool {
        id == other.id && scope == other.scope && kind == other.kind &&
        title == other.title && detail == other.detail &&
        dismissible == other.dismissible && actionTitle == other.actionTitle &&
        lifetime == other.lifetime
    }
}

struct RefractionNoticeLedger: Equatable {
    private(set) var notices: [RefractionNotice] = []

    mutating func post(_ notice: RefractionNotice) {
        if let index = notices.firstIndex(where: { $0.id == notice.id }) {
            guard !notices[index].matches(notice) else { return }
            notices[index] = notice
        } else {
            notices.append(notice)
        }
    }

    mutating func clear(_ id: String, revision: UUID? = nil) {
        notices.removeAll { $0.id == id && (revision == nil || $0.revision == revision) }
    }

    mutating func clear(scope: RefractionNoticeScope) {
        notices.removeAll { $0.scope == scope }
    }

    func inScope(_ scope: RefractionNoticeScope) -> [RefractionNotice] {
        notices.filter { $0.scope == scope }
    }
}
// END REFRACTION NOTICE MODEL

private struct RefractionNoticeCard: View {
    let notice: RefractionNotice
    let dismiss: () -> Void
    var action: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    private var accent: Color {
        let dark = scheme == .dark
        switch notice.kind {
        case .success: return ZagPalette.rgb(dark ? 0x46d987 : 0x157a40)
        case .information: return RefractionPalette(dark: dark).accent
        case .warning: return ZagPalette.rgb(dark ? 0xf0b85c : 0x946000)
        case .error: return ZagPalette.rgb(dark ? 0xff8490 : 0xb92e47)
        }
    }

    private var symbol: String {
        switch notice.kind {
        case .success: return "checkmark.circle.fill"
        case .information: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let palette = RefractionPalette(dark: scheme == .dark)
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(accent)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: DesktopLanguage.copy(notice.title))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = notice.detail, !detail.isEmpty {
                    Text(verbatim: DesktopLanguage.engineMessage(detail))
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let title = notice.actionTitle, let action {
                    Button(action: action) {
                        HStack(spacing: 5) {
                            Text(verbatim: DesktopLanguage.copy(title))
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .modifier(RefractionHandCursor())
                    .padding(.top, 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if notice.dismissible {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.tertiary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(RefractionHandCursor())
                .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("Dismiss notice")))
                .help(Text(verbatim: DesktopLanguage.copy("Dismiss notice")))
            }
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous)
                .fill(palette.elevated)
                .overlay {
                    RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous)
                        .fill(LinearGradient(colors: [accent.opacity(0.12), accent.opacity(0.035)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous)
                .strokeBorder(accent.opacity(scheme == .dark ? 0.28 : 0.20), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DesktopLanguage.copy(notice.kind.rawValue.capitalized))
        .onHover { hovered = $0 }
        // A replacement has its own revision; its predecessor cannot dismiss it.
        // Hovering pauses the optional timeout. Errors and required actions persist.
        .task(id: hovered ? nil : notice.revision) {
            guard !hovered, notice.dismissible,
                  let lifetime = notice.lifetime, lifetime > 0, lifetime <= 60,
                  notice.kind == .success || notice.kind == .information else { return }
            do {
                try await Task.sleep(nanoseconds: UInt64(lifetime * 1_000_000_000))
                guard !Task.isCancelled else { return }
                dismiss()
            } catch {}
        }
    }
}

private struct RefractionNoticeStack: View {
    let notices: [RefractionNotice]
    let dismiss: (RefractionNotice) -> Void
    var action: ((RefractionNotice) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        VStack(spacing: 8) {
            ForEach(notices) { notice in
                RefractionNoticeCard(notice: notice, dismiss: { dismiss(notice) },
                                     action: action.map { handler in { handler(notice) } })
                    .id(notice.revision)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -5)))
            }
        }
        .animation(reduceMotion ? nil : desktopAnimation(duration: 0.28), value: notices)
    }
}

@MainActor
final class InstallerController: ObservableObject {
    @Published fileprivate var noticeLedger = RefractionNoticeLedger()
    fileprivate var updateOperationBlocked: (() -> Bool)?

    fileprivate func postNotice(_ notice: RefractionNotice) {
        var next = noticeLedger
        next.post(notice)
        if next != noticeLedger {
            noticeLedger = next
            notifyOperationCompletion(notice)
            if notice.id == "operation-result", !fullUpdateTest {
                // Only the fixed UI title and result category, never raw detail or diagnostics.
                DesktopActivityLog.record(title: notice.title, detail: notice.kind.rawValue)
            }
        }
    }

    fileprivate func clearNotice(_ id: String, revision: UUID? = nil) {
        var next = noticeLedger
        next.clear(id, revision: revision)
        if next != noticeLedger { noticeLedger = next }
    }

    fileprivate func clearNotices(scope: RefractionNoticeScope) {
        var next = noticeLedger
        next.clear(scope: scope)
        if next != noticeLedger { noticeLedger = next }
    }

    private func reportOperationFailure(scope: RefractionNoticeScope, title: String, detail: String? = nil) {
        postNotice(.init(id: "operation-result", scope: scope, kind: .error,
                         title: title, detail: detail))
    }

    @Published private(set) var appIDRows: [DesktopAppIDRow] = []
    @Published private(set) var appIDSnapshots: [String: DesktopAppIDSnapshot] = [:]
    private(set) var currentAppIDSnapshot: DesktopAppIDSnapshot?
    private var pendingInventoryAccount: String?
    private var pendingInventoryTeam: String?

    func appIDSnapshot(for account: String) -> DesktopAppIDSnapshot? { appIDSnapshots[account.lowercased()] }
    func forgetAppIDSnapshot(for account: String) { appIDSnapshots.removeValue(forKey: account.lowercased()) }
    @Published private(set) var appIDMaximum: Int?
    @Published private(set) var appIDAvailable: Int?
    @Published private(set) var appIDInventoryReady = false
    @Published fileprivate var portalCertificateSnapshot: PortalCertificateSnapshot?
    @Published private(set) var certificateInventoryReady = false
    private var checkingCertificates = false
    private var pendingCertificateRows: [PortalCertificateRow] = []
    @Published private(set) var checkingAppIDs = false
    @Published private(set) var signingInAppleID = false
    @Published private(set) var appleSignInOutcome: String?
    @Published private(set) var appleSessionDiagnostics: [String] = []
    /// The engine is waiting before its one post-verification continuation.
    @Published private(set) var continuationWaiting = false
    @Published private(set) var developerRetryWaiting = false
    /// macOS is showing its own Keychain dialog (explained first by the engine).
    /// It has its own Cancel; Zag Loader never ends the helper while it is open.
    @Published private(set) var keychainDialogOpen = false
    /// Installation, Apple ID or device operation (DesktopOperationScope).
    @Published private(set) var operationScope: DesktopOperationScope = .installation
    /// The running operation, for prompt titles (installation wording only while installing).
    var promptScope: DesktopOperationScope { externalDeviceOperation ? .device : operationScope }

    /// The link under the main pill for the running operation, or nil.
    var cancelTitle: String? {
        DesktopOperationScope.cancelTitle(externalDeviceOperation ? .device : operationScope,
                                          waiting: continuationWaiting || developerRetryWaiting,
                                          keychainDialog: keychainDialogOpen)
    }
    /// This operation's validated timeline lines (DesktopAuthHistory), for Copy Diagnostics.
    private(set) var authTimelineText = ""
    @Published private(set) var signedInAccount: String?
    @Published fileprivate var savedAppleSession: LocalAppleSessionStatus?
    @Published fileprivate var confirmedAppleSessions: [String: LocalAppleSessionStatus] = [:]
    @Published private(set) var signedOutAccount: String?
    private var signOutAccount: String?
    private var signOutConfirmed = false
    private var inventoryResponseComplete = false
    @Published var busy = false
    @Published fileprivate var externalDeviceOperation = false
    @Published var prompt: InstallerPrompt?
    private var automaticSessionAccount: String?
    @Published private(set) var installationTargetID: String?
    private var recoveryBundle: String?
    @Published var log = "Connect and unlock your device, trust this Mac and enable Developer Mode.\n"
    @Published fileprivate var diagnosticErrors: [String] = []
    @Published var status = "Ready"
    @Published fileprivate var diagnosticDeviceCounts = "Not yet checked"
    @Published fileprivate var diagnosticConnectionSummary = "Selected device status: not yet checked"
    @Published fileprivate var diagnosticSessionSummary = "Session status readback: not yet checked"

    fileprivate var safeDiagnosticSummary: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown"
        let allowedStages = ["preflight", "authentication", "provisioning", "signing", "installation", "handoff"]
        let safeStage = stage.flatMap { allowedStages.contains($0) ? $0 : nil } ?? "none"
        return ([
            "Zag Loader \(version) (\(build))",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Operation active: \(busy)",
            "Stage: \(safeStage)",
            "Failure: \(safeFailure.isEmpty ? "none" : safeFailure)",
            "Installation reported: \(!installedBundle.isEmpty)",
            "Signing identity ready: \(identityImported)",
            "Signing Setup verified: \(setupVerified)",
            "Desktop pairing: \(pairingTransferStatus ?? "not requested")",
            "Independent renewal verified: \(independentRenewalVerified)",
            "IPA Signing Setup supported: \(setupSupported.map { String($0) } ?? "unknown")",
            "IPA Apple ID transfer supported: \(accountTransferSupported.map { String($0) } ?? "unknown")",
            "Discovered devices: \(diagnosticDeviceCounts)",
            diagnosticConnectionSummary,
            "Apple ID sign-in result: \(appleSignInOutcome ?? "not completed")",
            "Apple ID session stages: \(appleSessionDiagnostics.isEmpty ? "none" : appleSessionDiagnostics.joined(separator: " → "))",
            "Verified local sessions: \(confirmedAppleSessions.values.filter { $0.isSigned }.count)",
            diagnosticSessionSummary
        ] + certificateDiagnostics).joined(separator: "\n")
    }
    /// The summary plus this operation's authentication timeline and the bounded
    /// history from earlier launches. Read only when copying or exporting.
    fileprivate var safeDiagnosticReport: String {
        let history = DesktopAuthHistory.historyText()
        return safeDiagnosticSummary
            + "\n\nAuthentication timeline:\n" + (authTimelineText.isEmpty ? "none\n" : authTimelineText)
            + "\nEarlier sign-in history (this Mac, newest last):\n" + (history.isEmpty ? "none" : history)
    }
    @Published private(set) var safeFailure = ""
    @Published private(set) var certificateDiagnostics: [String] = []
    @Published private(set) var setupSupported: Bool?
    @Published private(set) var accountTransferSupported: Bool?
    @Published var installedBundle = ""
    @Published var identityImported = false
    @Published private(set) var importedInstallation = false
    private var installingImported = false
    private var pendingImportedArtwork: String?
    @Published var setupVerified = false
    @Published private(set) var pairingTransferStatus: String?
    @Published private(set) var independentRenewalVerified = false
    @Published var stage: String?
    @Published private(set) var progressFraction: Double = 0
    @Published private(set) var measuredPercent: Int?
    @Published private(set) var milestone = "Checking release and device"
    private static let milestones = ["preflight", "authentication", "provisioning", "signing", "installation", "handoff"]
    private static let milestoneLabels = ["Checking release and device", "Authenticating Apple ID",
        "Preparing signing credentials", "Signing application", "Installing on device", "Transferring signing identity"]

    private func updateProgress(_ object: [String: Any]) -> Bool {
        guard let next = object["stage"] as? String,
              let index = Self.milestones.firstIndex(of: next) else { return false }
        if let stage, let previous = Self.milestones.firstIndex(of: stage), index < previous { return false }
        var label = installingImported && next == "preflight" ? "Checking IPA and device" : Self.milestoneLabels[index]
        var fraction = 0.0
        var measured: Int?
        if object["phase"] != nil || object["percent"] != nil {
            guard next == "installation",
                  let phase = object["phase"] as? String,
                  let percent = object["percent"] as? Int, (0...100).contains(percent) else { return false }
            let phases = ["transfer", "verification", "installing", "readback"]
            let labels = ["Transferring IPA to device", "Verifying transferred IPA", "Installing on device", "Verifying installation"]
            guard let phaseIndex = phases.firstIndex(of: phase) else { return false }
            label = labels[phaseIndex]
            measured = phase == "readback" ? nil : percent
            fraction = min(0.99, (Double(phaseIndex) + Double(percent) / 100) / Double(phases.count))
        }
        observedStages.insert(next)
        stage = next
        progressFraction = max(progressFraction, (Double(index) + fraction) / Double(installingImported ? 5 : Self.milestones.count))
        milestone = label
        measuredPercent = measured
        status = label
        return true
    }
    @Published private(set) var observedStages: Set<String> = []

    private var task: Process?
    private var input: FileHandle?
    private var stdout: Pipe?
    private var stderr: Pipe?
    private var events = Data()
    /// The private relay to the credential broker for the current engine run.
    private var credentialRelay: DesktopCredentialRelay?
    private let credentialQueue = DispatchQueue(label: "app.zagstore.installer.credentials")
    private var sessionID = UUID()
    private var eventStreamEnded = false
    private var exitCode: Int32?
    private var receivedError = false
    private var cancellationRequested = false

    fileprivate func begin(upgrade: Bool, team: String, resumeSetup: Bool = false, channel: String = "beta", edition: String = "standard", targetID: String? = nil, targetTransport: String? = nil, localCandidate: (URL, ImportedApplication, String)? = nil, importedURL: URL? = nil, importedMetadata: ImportedApplication? = nil, customization: ImportedCustomization? = nil, appIDsOnly: Bool = false, signOut: String? = nil, signInOnly: Bool = false, certificatesOnly: Bool = false, certificateImport: PortalCertificateSnapshot? = nil, certificateExport: (String, URL)? = nil, certificateRevoke: String? = nil, reuseSession: LocalAppleSessionStatus? = nil, tvRecord: String? = nil, tvOS: String? = nil, repairProfile: Bool = false) {
        guard !busy, !externalDeviceOperation, !fullUpdateTest else { return }
        guard updateOperationBlocked?() != true else {
            postNotice(.init(id: "update-in-progress", scope: .operation, kind: .information,
                             title: "Zag Loader update in progress",
                             detail: "Finish the Zag Loader update before starting another operation."))
            return
        }
        // Reuse the read-only developer authentication path for account setup.
        // No release, provisioning, certificate or connected-device work.
        let appIDsOnly = appIDsOnly || signInOnly || certificatesOnly
        let inventoryCommand = signInOnly ? "sign-in" : certificatesOnly ? "certificates" : "app-ids"
        let noticeScope: RefractionNoticeScope = appIDsOnly || signOut != nil ? .accounts : .operation
        clearNotice("operation-result")
        let environment = ProcessInfo.processInfo.environment
        let bundled = Bundle.main.object(forInfoDictionaryKey: "ZagEngineBundled") as? Bool == true
        let nativeDev = bundled && Bundle.main.object(forInfoDictionaryKey: "ZagNativeInstallDevelopment") as? Bool == true
        if let tvRecord {
            guard nativeDev, Bundle.main.object(forInfoDictionaryKey: "ZagTVOSDevelopment") as? Bool == true,
                  tvRecord.range(of: #"^[a-f0-9]{16}$"#, options: .regularExpression) != nil,
                  tvOS != nil, targetTransport == "network", importedURL != nil,
                  importedMetadata?.platforms == ["AppleTVOS"], importedMetadata?.deviceFamilies == [3],
                  !upgrade, !resumeSetup, !appIDsOnly, signOut == nil, localCandidate == nil else { return }
        }
        guard !resumeSetup || nativeDev else { return }
        if localCandidate != nil {
            guard nativeDev, targetTransport == "usb", !resumeSetup,
                  !upgrade, importedURL == nil, !appIDsOnly, signOut == nil,
                  Bundle.main.object(forInfoDictionaryKey: "ZagLocalCandidateDevelopment") as? Bool == true
            else { return }
        }
        guard importedURL == nil || (nativeDev && !resumeSetup && !upgrade && importedMetadata != nil) else { return }
        if nativeDev && !appIDsOnly && signOut == nil {
            guard let targetID, targetID.range(of: #"^(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})$"#, options: .regularExpression) != nil,
                  let targetTransport, ["usb", "network"].contains(targetTransport) else {
                status = "Select a trusted device first"
                reportOperationFailure(scope: noticeScope, title: status)
                return
            }
        }
        let resource = Bundle.main.resourceURL?.appendingPathComponent("DesktopEngine", isDirectory: true)
        let fileManager = FileManager.default
        let root: String
        if bundled {
            guard let resource,
                  fileManager.fileExists(atPath: resource.appendingPathComponent("tools/zag-loader/zag_loader.py").path),
                  fileManager.fileExists(atPath: resource.appendingPathComponent("helpers/release").path),
                  fileManager.fileExists(atPath: resource.appendingPathComponent("helpers/zag_desktop").path) else {
                status = "Bundled installer engine is unavailable"
                reportOperationFailure(scope: noticeScope, title: status)
                append("The signed installer bundle is incomplete. Reinstall Zag Loader from the official source.")
                return
            }
            root = resource.path
        } else {
            // Development-only fallback. A distributed app sets ZagEngineBundled=true.
            let roots = [
                environment["ZAG_INSTALLER_ROOT"],
                fileManager.currentDirectoryPath,
                NSHomeDirectory() + "/Documents/ZagStore-claude"
            ].compactMap { $0 }
            guard let checkout = roots.first(where: {
                fileManager.fileExists(atPath: $0 + "/tools/zag-loader/zag_loader.py")
            }) else {
                status = "Development checkout not found"
                reportOperationFailure(scope: noticeScope, title: status)
                append("Set ZAG_INSTALLER_ROOT to the verified Zag Store checkout, or launch from that checkout.")
                return
            }
            root = checkout
        }
        let selectedTeam = team.trimmingCharacters(in: .whitespacesAndNewlines)
        if (upgrade || resumeSetup) && selectedTeam.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) == nil {
            status = "Enter the original 10-character Personal Team ID"
                reportOperationFailure(scope: noticeScope, title: status)
            return
        }
        let script = root + "/tools/zag-loader/zag_loader.py"
        let process = Process()
        if bundled {
            let privatePython = root + "/python/bin/python3"
            let localOpenSSL = root + "/helpers/openssl"
            guard fileManager.isExecutableFile(atPath: privatePython),
                  fileManager.isExecutableFile(atPath: localOpenSSL) else {
                status = "Private installer runtime is missing"
                reportOperationFailure(scope: noticeScope, title: status)
                append("The installer package is incomplete. Reinstall Zag Loader from the official source.")
                return
            }
            process.executableURL = URL(fileURLWithPath: privatePython)
            process.arguments = [script, "--ui-pipe", "--precompiled-helpers",
                                 root + "/helpers", "--usb-transport", "standalone"]
                + (nativeDev && !appIDsOnly && signOut == nil ? ["--native-gui-dev", "--target-udid", targetID ?? "", "--target-transport", targetTransport ?? ""] : [])
            if nativeDev && !appIDsOnly && signOut == nil && tvRecord == nil && importedURL == nil && targetTransport == "usb" {
                process.arguments = (process.arguments ?? []) + ["--automatic-setup-consent"]
            }
            if let tvRecord, let tvOS, let importedURL, let importedMetadata, let targetID {
                process.arguments = [root + "/tools/zag-loader/tvos_gui.py", "--helpers", root + "/helpers",
                    "--record", tvRecord, "--udid", targetID, "--os", tvOS, "--ipa", importedURL.path,
                    "--bundle", importedMetadata.bundle, "--version", importedMetadata.version, "--build", importedMetadata.build]
                    + (customization?.removeExtensions == true ? ["--remove-extensions"] : [])
            } else if let signOut {
                process.arguments = (process.arguments ?? []) + ["sign-out", "--account", signOut]
            } else if appIDsOnly {
                process.arguments = (process.arguments ?? []) + [inventoryCommand]
            } else if let (url, metadata, digest) = localCandidate {
                process.arguments = (process.arguments ?? []) + [
                    "install-local-candidate", url.path,
                    "--sha256", digest, "--version", metadata.version,
                    "--build", metadata.build, "--edition", edition]
            } else if let importedURL, let importedMetadata {
                process.arguments = (process.arguments ?? []) + ["install-imported", importedURL.path,
                    "--bundle", importedMetadata.bundle, "--version", importedMetadata.version, "--build", importedMetadata.build]
                if let customization {
                    process.arguments = (process.arguments ?? []) + customization.arguments(for: importedMetadata)
                }
            } else {
                process.arguments = (process.arguments ?? []) + (resumeSetup ? ["setup", "--team", selectedTeam] :
                    ["install", "--channel", channel, "--edition", edition] + (upgrade ? ["--upgrade", selectedTeam] : []))
            }
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            if let signOut {
                process.arguments = ["python3", script, "--ui-pipe", "sign-out", "--account", signOut]
            } else {
                process.arguments = appIDsOnly ? ["python3", script, "--ui-pipe", inventoryCommand] :
                    ["python3", script, "--ui-pipe", "install", "--channel", channel, "--edition", edition]
                    + (upgrade ? ["--upgrade", selectedTeam] : [])
            }
        }
        if repairProfile {
            guard signInOnly, bundled, signOut == nil else { return }
            process.arguments = (process.arguments ?? []) + ["--repair-profile"]
        }
        if let certificateImport {
            guard certificatesOnly, !signInOnly, signOut == nil else { return }
            process.arguments = (process.arguments ?? []) + ["--import-account", certificateImport.account, "--import-team", certificateImport.team]
            if let (fingerprint, destination) = certificateExport {
                process.arguments = (process.arguments ?? []) + ["--export-fingerprint", fingerprint, "--export-path", destination.path]
            }
            if let certificateRevoke {
                process.arguments = (process.arguments ?? []) + ["--revoke-fingerprint", certificateRevoke]
            }
        }
        process.currentDirectoryURL = URL(fileURLWithPath: root, isDirectory: true)
        var env = environment
        let home = NSHomeDirectory()
        let extras = [
            "/opt/homebrew/opt/openssl@3/bin",
            "/usr/local/opt/openssl@3/bin",
            home + "/.cargo/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin"
        ]
        env["PATH"] = bundled ? [root + "/helpers", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            .joined(separator: ":")
            : (extras + [environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"])
                .joined(separator: ":")
        if bundled {
            env.removeValue(forKey: "PYTHONHOME")
            env.removeValue(forKey: "PYTHONPATH")
            env.removeValue(forKey: "DYLD_LIBRARY_PATH")
            env.removeValue(forKey: "DYLD_INSERT_LIBRARIES")
        }
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["ZAG_ANISETTE_URL"] = "" // Native provider, never silently select a remote service
        // Saved credentials only through this app's private relay to the broker.
        if let relay = credentialRelay { credentialQueue.async { relay.stop() } }
        credentialRelay = DesktopCredentialRelay(bundled: bundled)
        if credentialRelay != nil {
            env["ZAG_CREDENTIAL_RELAY"] = "channel"
        } else {
            env.removeValue(forKey: "ZAG_CREDENTIAL_RELAY")
        }
        // Bounded, sanitised authentication history (auth_history.py), kept across launches.
        env["ZAG_AUTH_HISTORY"] = DesktopAuthHistory.fileURL.path
        // A signed candidate capability controls the optional protocol. Do not
        // inherit an accidental opt-in from the launching environment.
        env.removeValue(forKey: "ZAG_PAIRING_HANDOFF_DEV")
        if nativeDev && targetTransport == "usb" && importedURL == nil &&
            !appIDsOnly && signOut == nil &&
            Bundle.main.object(forInfoDictionaryKey: "ZagPairingHandoffDevelopment") as? Bool == true {
            env["ZAG_PAIRING_HANDOFF_DEV"] = "1"
        }
        env = env.filter {
            !$0.key.hasPrefix("ZAG_LOADER_ANALYTICS_")
        }
        env.merge(ZagLoaderAnalytics.engineEnvironment) { _, new in new }
        process.environment = env

        let stdin = Pipe()
        let eventsPipe = Pipe()
        let logsPipe = Pipe()
        process.standardInput = stdin
        process.standardOutput = eventsPipe
        process.standardError = logsPipe
        input = stdin.fileHandleForWriting
        stdout = eventsPipe
        stderr = logsPipe
        events.removeAll()
        sessionID = UUID()
        let session = sessionID
        eventStreamEnded = false
        exitCode = nil
        receivedError = false
        safeFailure = ""
        certificateDiagnostics.removeAll()
        setupSupported = nil
        accountTransferSupported = nil
        cancellationRequested = false
        checkingAppIDs = appIDsOnly
        checkingCertificates = certificatesOnly
        pendingCertificateRows.removeAll()
        certificateInventoryReady = false
        portalCertificateSnapshot = nil
        signingInAppleID = signInOnly
        if signInOnly {
            appleSignInOutcome = nil
            appleSessionDiagnostics = []
        }
        continuationWaiting = false
        developerRetryWaiting = false
        keychainDialogOpen = false
        operationScope = DesktopOperationScope.of(
            signOut: signOut != nil, signIn: signInOnly,
            certificates: certificatesOnly || certificateImport != nil || certificateExport != nil || certificateRevoke != nil,
            appIDs: appIDsOnly)
        authTimelineText = ""
        signedInAccount = nil
        savedAppleSession = nil
        signOutAccount = signOut
        signOutConfirmed = false
        signedOutAccount = nil
        inventoryResponseComplete = false
        pendingInventoryAccount = nil
        pendingInventoryTeam = nil
        currentAppIDSnapshot = nil
        appIDInventoryReady = false
        appIDRows.removeAll()
        appIDMaximum = nil
        appIDAvailable = nil
        installingImported = importedURL != nil
        pendingImportedArtwork = installingImported ? importedMetadata?.icon : nil
        // Every account operation except an explicit Sign In reuses the same
        // locally verified session; the engine still validates it with Apple.
        automaticSessionAccount = !signInOnly && signOut == nil && !resumeSetup && reuseSession?.isSigned == true
            ? reuseSession?.account : nil
        // Keep a verified installation bound to its original physical device.
        // A failed recovery attempt must not erase the existing install result.
        recoveryBundle = resumeSetup && installationTargetID == targetID?.lowercased()
            && installedBundle == "app.zagstore.ios." + selectedTeam ? installedBundle : nil
        installationTargetID = !appIDsOnly && signOut == nil ? targetID?.lowercased() : nil
        importedInstallation = false
        installedBundle = ""
        identityImported = false
        setupVerified = false
        pairingTransferStatus = nil
        independentRenewalVerified = false
        stage = nil
        observedStages.removeAll()
        prompt = nil
        log = ""
        diagnosticErrors.removeAll()
        progressFraction = resumeSetup ? 5.0 / 6.0 : 0
        measuredPercent = nil
        milestone = resumeSetup ? "Checking signing receipt" : (installingImported ? "Checking IPA and device" : "Checking release and device")
        status = resumeSetup ? "Checking the existing installation and signing receipt" : (installingImported ? "Verifying selected IPA and connected device" : "Verifying the signed release and connected device")
        if signOut != nil {
            milestone = "Signing out locally"
            status = milestone
        } else if signInOnly {
            milestone = "Signing in"
            status = "Sign in to your Apple ID"
        } else if certificatesOnly {
            milestone = "Checking development certificates"
            status = "Sign in to manage your Personal Team certificates"
        } else if appIDsOnly {
            milestone = "Checking Apple ID inventory"
            status = "Sign in to view your registered App IDs"
        }
        busy = true
        task = process

        // A single reader enqueues data and EOF in order on the main queue.
        // Process exit alone does not imply the final event has been consumed.
        // Drain unstructured child output without displaying or retaining it.
        // Only structured protocol guidance and local diagnostic messages reach the UI.
        logsPipe.fileHandleForReading.readabilityHandler = { handle in
            if handle.availableData.isEmpty {
                handle.readabilityHandler = nil
            }
        }
        process.terminationHandler = { [weak self] completed in
            let code = completed.terminationStatus
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionID == session, self.busy else { return }
                self.exitCode = code
                self.finishIfReady()
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, self.sessionID == session, self.busy, !self.eventStreamEnded else { return }
                    self.status = "The Zag Loader engine did not finish responding. Check the device before retrying."
                    let scope: RefractionNoticeScope = self.checkingAppIDs || self.signOutAccount != nil ? .accounts : .operation
                    self.reportOperationFailure(scope: scope, title: "Zag Loader engine response interrupted", detail: self.status)
                    self.receivedError = true
                    self.close()
                }
            }
        }
        do {
            try process.run()
            let reader = eventsPipe.fileHandleForReading
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                while true {
                    let data = reader.availableData
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.sessionID == session, self.busy else { return }
                        if data.isEmpty {
                            self.eventStreamEnded = true
                            self.finishIfReady()
                        } else {
                            self.consume(data)
                        }
                    }
                    if data.isEmpty { break }
                }
            }
        } catch {
            status = "Unable to start the Zag Loader engine"
            reportOperationFailure(scope: noticeScope, title: status,
                                   detail: "Check the local runtime and try again.")
            append(bundled ? "Check the local Python runtime and USB support." :
                   "Check Python 3, Xcode, Cargo and the development checkout.")
            close()
        }
    }

    private func consume(_ data: Data) {
        events.append(data)
        while let newline = events.firstIndex(of: 10) {
            let line = Data(events.prefix(upTo: newline))
            events.removeSubrange(...newline)
            let credentialEvent = line.starts(with: Data(#"{"type":"credential","#.utf8))
            guard line.count <= 8192 || (credentialEvent && line.count <= DesktopCredentialRelay.requestLimit),
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let kind = object["type"] as? String else {
                protocolFailure("Invalid installer response")
                task?.terminate()
                return
            }
            switch kind {
            case "credential":
                // Relayed to the broker off the main thread; the reply goes only to
                // the engine's private input. Never displayed or logged.
                guard let request = object["request"] as? [String: Any] else {
                    protocolFailure("Invalid installer response")
                    task?.terminate()
                    return
                }
                let relay = credentialRelay
                let session = sessionID
                credentialQueue.async { [weak self] in
                    let reply = relay?.answer(request) ?? Data(#"{"credential":{"status":1}}"#.utf8 + [10])
                    DispatchQueue.main.async {
                        guard let self, self.sessionID == session else { return }
                        self.input?.write(reply)
                    }
                }
            case "prompt":
                guard prompt == nil,
                      let message = object["message"] as? String,
                      let secure = object["secure"] as? Bool else {
                    protocolFailure("Unexpected installer prompt")
                    task?.terminate()
                    return
                }
                DesktopStructuredText.shared.register(message, parts: object["parts"])
                let confirmation = object["confirmation"] as? String
                let action = object["action"] as? String
                guard (confirmation == nil && action == nil) || (!secure && confirmation?.isEmpty == false && (["Install", "Upgrade", "Replace", "Continue", "Resume Setup", "Create Certificate", "Update", "Reinstall", "Request"].contains(action ?? "") || (action == "Remove extensions" && confirmation == "REMOVE EXTENSIONS") || (checkingCertificates && action == "Revoke Certificate" && confirmation == "REVOKE-CERTIFICATE"))) else {
                    protocolFailure("Invalid installer confirmation")
                    task?.terminate()
                    return
                }
                // An explicitly selected, locally verified session is consent
                // to reuse that account. Send only the account identifier and
                // empty password through the existing private pipe. The engine
                // independently checks Keychain and Apple; rejected sessions
                // still produce the normal password / 2FA prompts.
                if secure, message == "Apple ID session credentials: ",
                   let account = automaticSessionAccount, let input,
                   let data = try? JSONSerialization.data(withJSONObject: ["email": account, "password": "", "keep": true]),
                   let encoded = String(data: data, encoding: .utf8),
                   let wire = try? JSONSerialization.data(withJSONObject: ["value": encoded]),
                   wire.count < 4096 {
                    automaticSessionAccount = nil
                    input.write(wire + Data([10]))
                    status = milestone
                    continue
                }
                prompt = InstallerPrompt(message: message, secure: secure, confirmation: confirmation, action: action)
                status = "Your confirmation is required"
            case "setup_capabilities":
                guard let setup = object["signing_setup"] as? Bool,
                      let transfer = object["account_transfer"] as? Bool, !transfer || setup else {
                    status = "Invalid signing setup capabilities"
                    task?.terminate()
                    return
                }
                setupSupported = setup
                accountTransferSupported = transfer
            case "certificate_revoked":
                let detail = "Selected certificate revoked. Requesting replacement."
                certificateDiagnostics.append(detail)
                if certificateDiagnostics.count > 8 { certificateDiagnostics.removeFirst() }
                append(detail + "\n")
                milestone = "Requesting replacement certificate"
                status = milestone
            case "certificate_diagnostic":
                guard let phase = object["phase"] as? String,
                      ["initial inventory", "after Apple refusal", "after accepted request"].contains(phase),
                      let count = object["count"] as? Int, (0...64).contains(count),
                      let primary = object["primary"] as? Bool,
                      let pending = object["pending"] as? Bool else {
                    status = "Invalid certificate diagnostic"
                    task?.terminate()
                    return
                }
                let detail = "Certificate check (\(phase)): \(count) listed; original local key \(primary ? "present" : "absent"); pending request \(pending ? "present" : "absent")."
                certificateDiagnostics.append(detail)
                if certificateDiagnostics.count > 8 { certificateDiagnostics.removeFirst() }
                append(detail + "\n")
            case "handoff_phase":
                let labels = ["delivering": "Preparing Signing Setup",
                              "awaiting_app": "Open Zag Store on your device",
                              "transferring_account": "Transferring Apple ID",
                              "transferring_identity": "Transferring signing identity",
                              "awaiting_confirmation": "Verifying signing identity on your device",
                              "awaiting_replacement_approval": "Approve signing identity replacement on your device",
                              "replacing_identity": "Replacing signing identity",
                              "awaiting_pairing": "Checking installation pairing",
                              "preparing_pairing": "Preparing dedicated pairing",
                              "awaiting_pairing_validation": "Pairing confirmation pending",
                              "pairing_staged": "Enable LocalDevVPN on your device"]
                guard stage == "handoff", let phase = object["phase"] as? String,
                      let label = labels[phase] else {
                    receivedError = true
                    status = "Invalid Signing Setup progress"
                    task?.terminate()
                    return
                }
                milestone = label
                status = label
                measuredPercent = nil
            case "progress":
                guard updateProgress(object) else {
                    protocolFailure("Invalid installer progress")
                    task?.terminate()
                    return
                }
            case "certificate_inventory_row":
                guard checkingCertificates, !inventoryResponseComplete, pendingCertificateRows.count < 16,
                      let row = object["row"] as? [String: Any],
                      let parsed = PortalCertificateRow.parse([row])?.first,
                      !pendingCertificateRows.contains(where: { $0.id == parsed.id }) else {
                    receivedError = true
                    status = "Invalid certificate inventory row"
                    task?.terminate()
                    return
                }
                pendingCertificateRows.append(parsed)
            case "app_id_row":
                guard checkingAppIDs, !checkingCertificates, !inventoryResponseComplete, appIDRows.count < 1000,
                      let row = object["row"] as? [String: Any],
                      let identifier = row["identifier"] as? String,
                      !identifier.isEmpty, identifier.utf8.count <= 255,
                      !appIDRows.contains(where: { $0.identifier == identifier }),
                      let name = row["name"] as? String, name.count <= 120 else {
                    receivedError = true
                    status = "Invalid App ID inventory row"
                    task?.terminate()
                    return
                }
                let expiry = (row["expires"] as? Double).map { Date(timeIntervalSince1970: $0) }
                appIDRows.append(DesktopAppIDRow(identifier: identifier, name: name, expires: expiry))
            case "auth_continuation":
                // Apple accepted the code; the engine waits once, then finishes sign-in.
                guard let phase = object["phase"] as? String,
                      ["scheduled", "declined", "resuming", "outcome"].contains(phase) else {
                    receivedError = true
                    status = "Invalid Apple ID diagnostic response"
                    task?.terminate()
                    return
                }
                var line = "continuation_" + phase
                if let code = object["status"] as? Int, (500...599).contains(code) { line += " status=\(code)" }
                if let delay = object["delay"] as? Int, (1...120).contains(delay) { line += " delay=\(delay)s" }
                if let given = object["retry_after"] as? String, ["absent", "invalid", "seconds", "date"].contains(given) { line += " retry_after=\(given)" }
                if let outcome = object["outcome"] as? String,
                   ["signed_in", "verification_requested", "service_unavailable", "failed"].contains(outcome) { line += " outcome=\(outcome)" }
                appleSessionDiagnostics.append(line)
                if appleSessionDiagnostics.count > 20 { appleSessionDiagnostics.removeFirst() }
                continuationWaiting = phase == "scheduled" || phase == "resuming"
                if continuationWaiting {
                    milestone = "Verification accepted. Finishing sign-in…"
                    status = milestone
                }
            case "auth_timeline":
                // Diagnostics only: a malformed event is dropped, never shown.
                if let line = DesktopAuthHistory.line(object),
                   authTimelineText.count + line.count + 1 <= DesktopAuthHistory.limit {
                    authTimelineText += line + "\n"
                }
            case "service_retry":
                // Apple's developer service answered 502/503/504: the engine waits once, then repeats
                // only the failed read-only request (the developer token or the team list).
                guard let phase = object["phase"] as? String,
                      ["scheduled", "declined", "resuming", "outcome"].contains(phase),
                      let operation = object["operation"] as? String, ["apptokens", "list-teams"].contains(operation) else {
                    receivedError = true
                    status = "Invalid Apple ID diagnostic response"
                    task?.terminate()
                    return
                }
                var line = "developer_retry_" + phase + " operation=" + operation
                if let code = object["status"] as? Int, [502, 503, 504].contains(code) { line += " status=\(code)" }
                if let delay = object["delay"] as? Int, (1...120).contains(delay) { line += " delay=\(delay)s" }
                if let given = object["retry_after"] as? String, ["absent", "invalid", "seconds", "date"].contains(given) { line += " retry_after=\(given)" }
                if let outcome = object["outcome"] as? String,
                   ["succeeded", "service_unavailable", "failed"].contains(outcome) { line += " outcome=\(outcome)" }
                appleSessionDiagnostics.append(line)
                if appleSessionDiagnostics.count > 20 { appleSessionDiagnostics.removeFirst() }
                developerRetryWaiting = phase == "scheduled" || phase == "resuming"
                if developerRetryWaiting {
                    milestone = "Apple's developer service is temporarily unavailable. Zag Loader is retrying automatically…"
                    status = milestone
                }
            case "keychain":
                // The engine explained (and the user continued) before macOS asks.
                guard let phase = object["phase"] as? String, ["waiting", "finished"].contains(phase) else {
                    receivedError = true
                    status = "Invalid Keychain status"
                    task?.terminate()
                    return
                }
                keychainDialogOpen = phase == "waiting"
                appleSessionDiagnostics.append("keychain_dialog_" + phase)
                if appleSessionDiagnostics.count > 20 { appleSessionDiagnostics.removeFirst() }
                if keychainDialogOpen {
                    milestone = "Waiting for your answer in the macOS Keychain dialog…"
                    status = milestone
                }
            case "session_diagnostic":
                let allowed = ["credentials_keep", "credentials_no_keep", "keychain_found",
                               "keychain_missing", "keychain_invalid", "developer_authenticated",
                               "keychain_write", "keychain_readback", "session_saved", "session_not_saved"]
                guard let phase = object["phase"] as? String, allowed.contains(phase) else {
                    receivedError = true
                    status = "Invalid Apple ID diagnostic response"
                    task?.terminate()
                    return
                }
                appleSessionDiagnostics.append(phase)
                if appleSessionDiagnostics.count > 20 { appleSessionDiagnostics.removeFirst() }
            case "session_saved":
                guard let row = object["session"] as? [String: Any],
                      Set(row.keys) == Set(["account", "expires", "name"]),
                      let account = row["account"] as? String, !account.isEmpty, account.utf8.count <= 320,
                      let expires = row["expires"] as? Double,
                      expires > Date().timeIntervalSince1970, expires <= 253402300799,
                      let name = row["name"] as? String, name.count <= 120 else {
                    receivedError = true
                    status = "Invalid saved Apple ID session response"
                    task?.terminate()
                    return
                }
                let session = LocalAppleSessionStatus(account: account, expires: expires, name: name)
                confirmedAppleSessions[account.lowercased()] = session
                savedAppleSession = session
                append("Apple ID session saved and verified in Keychain.\n")
            case "session_cleared":
                guard let account = object["account"] as? String, !account.isEmpty, account.utf8.count <= 320 else {
                    receivedError = true
                    status = "Invalid cleared Apple ID session response"
                    task?.terminate()
                    return
                }
                confirmedAppleSessions[account.lowercased()] = LocalAppleSessionStatus(account: account, expires: nil, name: "")
                append("Saved Apple ID session cleared.\n")
            case "finished":
                if let account = signOutAccount {
                    guard let result = object["result"] as? [String: Any], result["signed_out"] as? String == account else {
                        receivedError = true
                        status = "Invalid sign-out confirmation"
                        task?.terminate()
                        return
                    }
                    signOutConfirmed = true
                    continue
                }
                if signingInAppleID {
                    guard let result = object["result"] as? [String: Any],
                          result["account_sign_in"] as? Bool == true,
                          let row = result["session"] as? [String: Any],
                          let account = row["account"] as? String, !account.isEmpty, account.utf8.count <= 320,
                          let name = row["name"] as? String, name.count <= 120 else {
                        receivedError = true
                        status = "Invalid Apple ID sign-in result"
                        task?.terminate()
                        return
                    }
                    let expires = row["expires"] as? Double
                    if let expires {
                        guard expires > Date().timeIntervalSince1970, expires <= 253402300799 else {
                            receivedError = true
                            status = "Invalid Apple ID session expiry"
                            task?.terminate()
                            return
                        }
                    }
                    let session = LocalAppleSessionStatus(account: account, expires: expires, name: name)
                    confirmedAppleSessions[account.lowercased()] = session
                    if session.isSigned { savedAppleSession = session }
                    pendingInventoryAccount = account
                    inventoryResponseComplete = true
                    continue
                }
                if checkingCertificates {
                    guard let result = object["result"] as? [String: Any],
                          result["certificate_inventory"] as? Bool == true, !inventoryResponseComplete,
                          let account = result["account"] as? String, !account.isEmpty, account.utf8.count <= 320,
                          let team = result["team"] as? String, team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil,
                          result["registered"] as? Int == pendingCertificateRows.count else {
                        receivedError = true
                        status = "Invalid certificate inventory"
                        task?.terminate()
                        return
                    }
                    portalCertificateSnapshot = .init(account: account, team: team, rows: pendingCertificateRows)
                    pendingInventoryAccount = account
                    pendingInventoryTeam = team
                    inventoryResponseComplete = true
                    continue
                }
                if checkingAppIDs {
                    guard let result = object["result"] as? [String: Any],
                          result["app_id_inventory"] as? Bool == true,
                          !inventoryResponseComplete,
                          result["registered"] as? Int == appIDRows.count,
                          let account = result["account"] as? String, !account.isEmpty, account.utf8.count <= 320,
                          let team = result["team"] as? String, team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else {
                        receivedError = true
                        status = "Invalid App ID inventory summary"
                        task?.terminate()
                        return
                    }
                    pendingInventoryAccount = account
                    pendingInventoryTeam = team
                    appIDMaximum = result["maximum"] as? Int
                    appIDAvailable = result["available"] as? Int
                    inventoryResponseComplete = true
                    status = signingInAppleID ? "Apple ID authenticated" : "App ID inventory received"
                    continue
                }
                if let result = object["result"] as? [String: Any] {
                    installedBundle = result["installed_bundle"] as? String ?? ""
                    if !installedBundle.isEmpty { progressFraction = 1 }
                    importedInstallation = installingImported && (result["imported_application"] as? Bool == true) && !installedBundle.isEmpty
                    if importedInstallation, let artwork = pendingImportedArtwork,
                       let deviceID = installationTargetID,
                       let version = result["version"] as? String, let build = result["build"] as? String {
                        DesktopImportedArtwork.store(artwork, deviceID: deviceID, bundle: installedBundle,
                                                     version: version, build: build)
                    }
                    pendingImportedArtwork = nil
                    setupVerified = result["signing_setup"] as? String == "verified"
                    identityImported = setupVerified || result["signing_identity"] as? String == "imported"
                    let pairing = result["pairing_transfer"] as? String
                    if let pairing, ["activated", "staged", "unchanged", "kept", "retained", "declined", "failed", "rejected", "unsupported", "unconfirmed"].contains(pairing) {
                        pairingTransferStatus = pairing
                        independentRenewalVerified = ["activated", "unchanged"].contains(pairing) &&
                            result["installation_verified"] as? Bool == true
                    }
                    if setupVerified {
                        status = "Installed and Signing Setup verified"
                    } else if result["signing_identity"] as? String == "imported" {
                        status = "Installed · Signing identity ready · Pairing optional"
                    } else if result["signing_setup"] as? String == "unsupported" {
                        status = "Installed. This iOS build does not support desktop Signing Setup or Apple ID transfer."
                    } else if result["signing_setup"] as? String == "incomplete" {
                        status = "Installed. Signing Setup can be resumed separately."
                    } else {
                        status = "Installation complete"
                    }
                    if let pairing = pairingOutcomeTitle {
                        status = pairing
                    }
                }
            case "error":
                receivedError = true
                status = (object["message"] as? String) ?? DesktopConfirmation.engineFailure
                DesktopStructuredText.shared.register(status, parts: object["parts"])
                // Engine error events contain fixed local guidance, not raw child output.
                safeFailure = String(status.prefix(512))
                diagnosticErrors.append(safeFailure)
                if diagnosticErrors.count > 40 { diagnosticErrors.removeFirst() }
                append("Error: " + safeFailure + "\n")
            default:
                protocolFailure("Unknown installer response")
                task?.terminate()
            }
        }
        if events.count > 8192 {
            receivedError = true
            protocolFailure("Invalid installer protocol")
            task?.terminate()
        }
    }

    private var pairingOutcomeTitle: String? {
        switch pairingTransferStatus {
        case "activated": "Automatic pairing completed"
        case "unchanged", "kept", "retained": "Existing pairing retained"
        case "declined", "unsupported": "Pairing setup skipped"
        case "failed", "rejected": "Pairing setup unsuccessful"
        case "staged": "Pairing confirmation pending"
        case "unconfirmed": "Pairing outcome unconfirmed"
        default: nil
        }
    }

    func answer(_ value: String) {
        guard prompt != nil, let input else { return }
        guard let wire = try? JSONSerialization.data(withJSONObject: ["value": value]),
              wire.count < 4096 else {
            status = "Invalid confirmation"
            return
        }
        if prompt?.message.hasPrefix("Apple certificate replacement:\n") == true && value.hasPrefix("revoke:") {
            milestone = "Preparing certificate replacement"
        }
        input.write(wire + Data([10]))
        prompt = nil
        status = milestone
    }

    // Reset presentation only when changing the selected installation.
    // Never modify signing identities, receipts, or an active session.
    func resetIdleAttempt() {
        guard !busy, installedBundle.isEmpty else { return }
        safeFailure = ""
        receivedError = false
        progressFraction = 0
        measuredPercent = nil
        stage = nil
        observedStages.removeAll()
        milestone = "Checking release and device"
        status = "Ready"
    }

    func dismissCompletion() {
        guard !busy, !installedBundle.isEmpty else { return }
        clearNotice("operation-result")
        importedInstallation = false
        installedBundle = ""
        installationTargetID = nil
        recoveryBundle = nil
        identityImported = false
        setupVerified = false
        pairingTransferStatus = nil
        independentRenewalVerified = false
        safeFailure = ""
        stage = nil
        observedStages.removeAll()
        progressFraction = 0
        measuredPercent = nil
        status = "Ready"
    }

    func cancel() {
        // While macOS shows its Keychain dialog, its own Cancel ends the request.
        guard busy, !externalDeviceOperation, !keychainDialogOpen, !cancellationRequested else { return }
        cancellationRequested = true
        if continuationWaiting {
            // Ending the engine before it resumes: no further Apple request.
            appleSessionDiagnostics.append("continuation_cancelled")
            continuationWaiting = false
        }
        if developerRetryWaiting {
            // Ending the engine during its wait: the request is not repeated.
            appleSessionDiagnostics.append("developer_retry_cancelled")
            developerRetryWaiting = false
        }
        let session = sessionID
        if prompt != nil, let input,
           let wire = try? JSONSerialization.data(withJSONObject: ["cancel": true]) {
            input.write(wire + Data([10]))
            prompt = nil
        } else {
            task?.terminate()
        }
        // Sign Out (cancellable only at the Keychain explanation) is no certificate request.
        status = signingInAppleID ? "Cancelling sign-in." : checkingCertificates ? "Cancelling certificate check." : (checkingAppIDs ? "Cancelling App ID inventory check." : (operationScope == .account ? "Cancelling…" : "Cancelling. Certificate requests may require reconciliation."))
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.sessionID == session, self.busy, let process = self.task, process.isRunning else { return }
            process.terminate()
            self.status = "Cancellation requested. Check the device and signing state before retrying."
        }
    }

    /// An engine protocol violation: one neutral message in every operation;
    /// the failed check is kept for Copy Diagnostics.
    private func protocolFailure(_ check: String) {
        status = DesktopConfirmation.engineFailure
        // l10n-exempt-begin English diagnostics for Copy Diagnostics
        append("Engine protocol: " + check + "\n")
        // l10n-exempt-end
    }

    private func append(_ value: String) {
        // Diagnostic output is never written to disk or sent to the website.
        let filtered = value.unicodeScalars.filter { $0.value == 10 || $0.value == 9 || $0.value >= 32 }
        log += String(String.UnicodeScalarView(filtered))
        if log.count > 14_000 { log = String(log.suffix(14_000)) }
    }

    private func finishIfReady() {
        guard eventStreamEnded, let code = exitCode else { return }
        if !events.isEmpty {
            receivedError = true
            protocolFailure("Incomplete installer response")
        }
        if let account = signOutAccount {
            let ready = code == 0 && signOutConfirmed && !receivedError && !cancellationRequested
            signOutAccount = nil
            if ready {
                forgetAppIDSnapshot(for: account)
                confirmedAppleSessions[account.lowercased()] = LocalAppleSessionStatus(account: account, expires: nil, name: "")
                status = "Signed out locally"
            } else if !receivedError { status = "Sign-out not confirmed" }
            if ready {
                postNotice(.init(id: "operation-result", scope: .accounts, kind: .success,
                                 title: "Apple ID signed out", detail: "The saved session has been removed from this Mac."))
            } else if cancellationRequested {
                postNotice(.init(id: "operation-result", scope: .accounts, kind: .information,
                                 title: "Sign-out cancelled", lifetime: 8))
            } else {
                reportOperationFailure(scope: .accounts, title: "Sign-out not confirmed",
                                       detail: safeFailure.isEmpty ? status : safeFailure)
            }
            close()
            if ready { signedOutAccount = account }
            return
        }
        if checkingCertificates {
            let ready = code == 0 && inventoryResponseComplete && !receivedError && !cancellationRequested
                && portalCertificateSnapshot != nil
            if !ready {
                portalCertificateSnapshot = nil
                if cancellationRequested {
                    postNotice(.init(id: "operation-result", scope: .accounts, kind: .information,
                                     title: "Certificate check cancelled", lifetime: 8))
                } else {
                    reportOperationFailure(scope: .accounts, title: "Could not check certificates",
                                           detail: safeFailure.isEmpty ? "Apple certificate inventory did not complete." : safeFailure)
                }
            } else {
                status = "Certificate inventory loaded"
            }
            close()
            certificateInventoryReady = ready
            return
        }
        if checkingAppIDs {
            let signInOnly = signingInAppleID
            let ready = code == 0 && inventoryResponseComplete && !receivedError && !cancellationRequested
                && pendingInventoryAccount != nil && (signInOnly || pendingInventoryTeam != nil)
            if ready && signInOnly, let account = pendingInventoryAccount {
                status = confirmedAppleSessions[account.lowercased()]?.isSigned == true
                    ? "Apple ID signed in and saved" : "Apple ID authenticated without a saved session"
            }
            if !ready {
                appIDRows.removeAll()
                appIDMaximum = nil
                appIDAvailable = nil
                if !receivedError && !cancellationRequested { status = signInOnly ? "Apple ID sign-in did not complete" : "App ID inventory did not complete" }
            } else if let account = pendingInventoryAccount, let team = pendingInventoryTeam {
                let snapshot = DesktopAppIDSnapshot(account: account, team: team, rows: appIDRows,
                    maximum: appIDMaximum, available: appIDAvailable, checkedAt: .now)
                currentAppIDSnapshot = snapshot
                appIDSnapshots[account.lowercased()] = snapshot
                status = signInOnly ? "Apple ID authenticated" : "App ID inventory loaded"
            }
            let authenticatedAccount = ready && signInOnly ? pendingInventoryAccount : nil
            if signInOnly {
                if ready {
                    appleSignInOutcome = status
                } else if cancellationRequested {
                    appleSignInOutcome = "Apple ID sign-in cancelled."
                } else {
                    appleSignInOutcome = safeFailure.isEmpty ? status : safeFailure
                }
            }
            if ready && signInOnly, let account = pendingInventoryAccount {
                let saved = confirmedAppleSessions[account.lowercased()]?.isSigned == true
                postNotice(.init(id: "operation-result", scope: .accounts, kind: saved ? .success : .information,
                                 title: saved ? "Apple ID signed in and saved" : "Apple ID authenticated",
                                 detail: saved ? "Your session is securely stored on this Mac. You can switch accounts without signing in again while it remains valid." : "This session was not saved. Sign in again when needed."))
            } else if ready {
                postNotice(.init(id: "operation-result", scope: .accounts, kind: .success,
                                 title: "App IDs refreshed", detail: "The Personal Team inventory has been updated.", lifetime: 8))
            } else if cancellationRequested {
                postNotice(.init(id: "operation-result", scope: .accounts, kind: .information,
                                 title: signInOnly ? "Sign-in cancelled" : "App ID check cancelled", lifetime: 8))
            } else {
                reportOperationFailure(scope: .accounts,
                                       title: signInOnly ? "Apple ID sign-in failed" : "Could not check App IDs",
                                       detail: safeFailure.isEmpty ? status : safeFailure)
            }
            checkingAppIDs = false
            close()
            appIDInventoryReady = ready && !signInOnly
            if let authenticatedAccount { signedInAccount = authenticatedAccount }
            return
        }
        if installedBundle.isEmpty, let recoveryBundle {
            installedBundle = recoveryBundle
            status = "Zag Store remains installed. Signing Setup can be resumed separately."
        }
        if installedBundle.isEmpty && !receivedError && !status.lowercased().contains("cancel") {
            status = code == 0 ? "Finished without an installation confirmation" : "Installer exited (\(code))"
        }
        if code != 0 && installedBundle.isEmpty { append("\nInstaller exited with status \(code).\n") }
        // The engine reports verified installation independently of setup.
        // A nonzero exit for deferred handoff is not an installation failure.
        if !installedBundle.isEmpty {
            if let pairing = pairingTransferStatus, let title = pairingOutcomeTitle {
                let needsAttention = ["staged", "failed", "rejected", "unconfirmed"].contains(pairing)
                let detail: String
                switch pairing {
                case "staged":
                    detail = "Turn on LocalDevVPN on your device to complete pairing confirmation."
                case "failed", "rejected", "unconfirmed":
                    detail = "Resume Signing Setup or import a pairing file in Zag Store."
                case "declined", "unsupported":
                    detail = "Manual pairing remains available in Zag Store."
                default:
                    detail = independentRenewalVerified
                        ? "Independent renewal verified."
                        : "Independent renewal has yet to be verified."
                }
                postNotice(.init(id: "operation-result", scope: .operation,
                                 kind: needsAttention ? .warning : (["declined", "unsupported", "kept"].contains(pairing) ? .information : .success),
                                 title: title, detail: detail, dismissible: !needsAttention,
                                 actionTitle: needsAttention ? "Resume Signing Setup" : nil))
            } else if importedInstallation || identityImported {
                postNotice(.init(id: "operation-result", scope: .operation, kind: .success,
                                 title: importedInstallation ? "Application installed" : "Zag Store installed",
                                 detail: importedInstallation ? "Installation verified on your selected device." : status))
            } else if setupSupported == false {
                postNotice(.init(id: "operation-result", scope: .operation, kind: .success,
                                 title: "Zag Store installed",
                                 detail: "Installation verified. This build does not support desktop Signing Setup. Configure signing in Zag Store."))
            } else {
                postNotice(.init(id: "operation-result", scope: .operation, kind: .warning,
                                 title: "Zag Store installed · Signing Setup pending",
                                 detail: safeFailure.isEmpty
                                     ? "Installation verified. Open Zag Store on your device before resuming Signing Setup. No reinstall is required."
                                     : safeFailure + " No reinstall is required.",
                                 dismissible: false, actionTitle: "Resume Signing Setup"))
            }
        } else if cancellationRequested {
            postNotice(.init(id: "operation-result", scope: .operation, kind: .information,
                             title: "Operation cancelled", detail: status))
        } else {
            reportOperationFailure(scope: .operation, title: "Installation did not complete",
                                   detail: safeFailure.isEmpty ? status : safeFailure)
        }
        close()
    }

    private func close() {
        stdout?.fileHandleForReading.readabilityHandler = nil
        stderr?.fileHandleForReading.readabilityHandler = nil
        if let relay = credentialRelay {
            credentialQueue.async { relay.stop() }
            credentialRelay = nil
        }
        input?.closeFile()
        task = nil
        input = nil
        stdout = nil
        stderr = nil
        signingInAppleID = false
        checkingAppIDs = false
        checkingCertificates = false
        automaticSessionAccount = nil
        pendingImportedArtwork = nil
        recoveryBundle = nil
        // Every outcome (success, failure, cancellation) returns to the idle pill.
        continuationWaiting = false
        developerRetryWaiting = false
        keychainDialogOpen = false
        busy = false
        prompt = nil
    }
}

private struct DeviceIllustration: View {
    let identifier: String?
    private var isPad: Bool { identifier?.hasPrefix("iPad") == true }
    private var isTV: Bool { identifier?.hasPrefix("AppleTV") == true }
    private var model: DesktopDeviceModels.Model { DesktopDeviceModels.model(identifier) }
    private var homeButton: Bool { model.face == .homeButton }
    private var island: Bool { model.face == .island || model.face == .compactIsland }
    private var notch: Bool { model.face == .notch }
    private var tablet: some View {
        let legacy = model.face == .tabletHome
        let landscapeCamera = model.face == .tabletLandscape
        let radius: CGFloat = legacy ? 4 : 6
        return ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(ZagPalette.spectrum, lineWidth: 1.6)
            RoundedRectangle(cornerRadius: legacy ? 1.5 : 3, style: .continuous)
                .fill(ZagPalette.spectrum).opacity(0.12)
                .overlay {
                    RoundedRectangle(cornerRadius: legacy ? 1.5 : 3, style: .continuous)
                        .strokeBorder(ZagPalette.spectrum, lineWidth: legacy ? 0.85 : 0.5)
                        .opacity(0.55)
                }
                .padding(.horizontal, legacy ? 3 : 2.7)
                .padding(.vertical, legacy ? 8 : 2.7)
            if legacy {
                VStack(spacing: 0) {
                    Circle().fill(ZagPalette.spectrum).frame(width: 2, height: 2).padding(.top, 3)
                    Spacer(minLength: 0)
                    Circle().strokeBorder(ZagPalette.spectrum, lineWidth: 0.9)
                        .frame(width: 4.5, height: 4.5).padding(.bottom, 2.1)
                }
            } else if model.face == .tabletPortrait {
                VStack {
                    Circle().fill(ZagPalette.spectrum).frame(width: 1.9, height: 1.9).padding(.top, 1.8)
                    Spacer(minLength: 0)
                }
            } else if landscapeCamera {
                HStack {
                    Spacer(minLength: 0)
                    Circle().fill(ZagPalette.spectrum).frame(width: 1.9, height: 1.9).padding(.trailing, 1.8)
                }
            }
        }
        .frame(width: model.width, height: model.height)
    }

    private var phone: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(ZagPalette.spectrum).opacity(0.12)
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(ZagPalette.spectrum, lineWidth: 2)
            VStack(spacing: 0) {
                if island {
                    Capsule().fill(ZagPalette.spectrum)
                        .frame(width: model.face == .compactIsland ? 8 : 11, height: 4).padding(.top, 5)
                } else if notch {
                    if #available(macOS 14, *) {
                        UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3)
                            .fill(ZagPalette.spectrum).frame(width: 14, height: 5).padding(.top, 2)
                    } else {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(ZagPalette.spectrum).frame(width: 14, height: 5).padding(.top, 2)
                    }
                } else if homeButton {
                    Capsule().fill(ZagPalette.spectrum).frame(width: 8, height: 2).padding(.top, 5)
                }
                Spacer(minLength: 0)
                if homeButton {
                    Circle().strokeBorder(ZagPalette.spectrum, lineWidth: 1.3).frame(width: 6, height: 6).padding(.bottom, 4)
                } else if island || notch {
                    Capsule().fill(ZagPalette.spectrum).frame(width: 12, height: 2).padding(.bottom, 4)
                }
            }
        }.frame(width: model.width, height: model.height)
    }

    private var foldedPhone: some View {
        // Represent the open chassis without implying live hinge state.
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(ZagPalette.spectrum).opacity(0.12)
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(ZagPalette.spectrum, lineWidth: 1.6)
            Rectangle().fill(ZagPalette.spectrum).opacity(0.35)
                .frame(width: 0.7).padding(.vertical, 2)
            HStack {
                Spacer(minLength: 0)
                Capsule().fill(ZagPalette.spectrum)
                    .frame(width: 3, height: 8).padding(.trailing, 3)
            }
        }
        .frame(width: model.width, height: model.height)
    }

    // Original vector hardware illustration. The remote is intentionally omitted
    // so the chassis and top mark remain legible at device-tile size.
    private var appleTV: some View {
        Canvas { context, _ in
            let silver = model.face == .tvLegacySilver
            let early = model.face == .tvLegacyBlack
            let tall = model.face == .tv4KFirst || model.face == .tv4KSecond
            let compact = model.face == .tv4KThird || model.face == .tv4KFourth
            let unknown = model.face == .tvUnknown
            let w: CGFloat = early ? 33 : (compact ? 36 : 39)
            let topHeight: CGFloat = silver ? 24 : (early ? 26 : 29)
            let depth: CGFloat = silver ? 4 : (tall ? 6 : 4.5)
            let x = (42 - w) / 2
            let top = (54 - topHeight - depth) / 2
            let faceY = top + topHeight
            let bottom = faceY + depth
            let r: CGFloat = silver ? 3.5 : 6
            let inset: CGFloat = 2.2
            let lineWidth: CGFloat = 1.6 // Same outer stroke as tablet artwork.
            let spectrum = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [ZagPalette.blue, ZagPalette.magenta]),
                startPoint: CGPoint(x: 1, y: 6), endPoint: CGPoint(x: 41, y: 49))

            // A gently tapered, rounded top plane viewed from higher above.
            let topPlane = Path { p in
                p.move(to: CGPoint(x: x+inset+r, y: top))
                p.addLine(to: CGPoint(x: x+w-inset-r, y: top))
                p.addQuadCurve(to: CGPoint(x: x+w-inset, y: top+r), control: CGPoint(x: x+w-inset, y: top))
                p.addLine(to: CGPoint(x: x+w, y: faceY-r))
                p.addQuadCurve(to: CGPoint(x: x+w-r, y: faceY), control: CGPoint(x: x+w, y: faceY))
                p.addLine(to: CGPoint(x: x+r, y: faceY))
                p.addQuadCurve(to: CGPoint(x: x, y: faceY-r), control: CGPoint(x: x, y: faceY))
                p.addLine(to: CGPoint(x: x+inset, y: top+r))
                p.addQuadCurve(to: CGPoint(x: x+inset+r, y: top), control: CGPoint(x: x+inset, y: top))
                p.closeSubpath()
            }
            let front = Path { p in
                p.move(to: CGPoint(x: x, y: faceY-r))
                p.addQuadCurve(to: CGPoint(x: x+r, y: faceY), control: CGPoint(x: x, y: faceY))
                p.addLine(to: CGPoint(x: x+w-r, y: faceY))
                p.addQuadCurve(to: CGPoint(x: x+w, y: faceY-r), control: CGPoint(x: x+w, y: faceY))
                p.addLine(to: CGPoint(x: x+w, y: bottom-r))
                p.addQuadCurve(to: CGPoint(x: x+w-r, y: bottom), control: CGPoint(x: x+w, y: bottom))
                p.addLine(to: CGPoint(x: x+r, y: bottom))
                p.addQuadCurve(to: CGPoint(x: x, y: bottom-r), control: CGPoint(x: x, y: bottom))
                p.closeSubpath()
            }
            // One continuous perimeter; the shared front seam is drawn once.
            let outline = Path { p in
                p.move(to: CGPoint(x: x+inset+r, y: top))
                p.addLine(to: CGPoint(x: x+w-inset-r, y: top))
                p.addQuadCurve(to: CGPoint(x: x+w-inset, y: top+r), control: CGPoint(x: x+w-inset, y: top))
                p.addLine(to: CGPoint(x: x+w, y: faceY-r))
                p.addLine(to: CGPoint(x: x+w, y: bottom-r))
                p.addQuadCurve(to: CGPoint(x: x+w-r, y: bottom), control: CGPoint(x: x+w, y: bottom))
                p.addLine(to: CGPoint(x: x+r, y: bottom))
                p.addQuadCurve(to: CGPoint(x: x, y: bottom-r), control: CGPoint(x: x, y: bottom))
                p.addLine(to: CGPoint(x: x, y: faceY-r))
                p.addLine(to: CGPoint(x: x+inset, y: top+r))
                p.addQuadCurve(to: CGPoint(x: x+inset+r, y: top), control: CGPoint(x: x+inset, y: top))
                p.closeSubpath()
            }
            let seam = Path { p in
                p.move(to: CGPoint(x: x, y: faceY-r))
                p.addQuadCurve(to: CGPoint(x: x+r, y: faceY), control: CGPoint(x: x, y: faceY))
                p.addLine(to: CGPoint(x: x+w-r, y: faceY))
                p.addQuadCurve(to: CGPoint(x: x+w, y: faceY-r), control: CGPoint(x: x+w, y: faceY))
            }
            context.fill(topPlane, with: .color(ZagPalette.blue.opacity(silver ? 0.07 : 0.12)))
            context.fill(front, with: .color(ZagPalette.blue.opacity(silver ? 0.12 : 0.21)))
            context.stroke(outline, with: spectrum, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            context.stroke(seam, with: spectrum, style: StrokeStyle(lineWidth: 1.0, lineCap: .round, lineJoin: .round))
            let mark = unknown ? "tv" : "tv"
            context.draw(Text(mark).font(.system(size: early ? 11.5 : 13.5, weight: .semibold))
                .foregroundColor(ZagPalette.blue), at: CGPoint(x: 21, y: (top+faceY)/2))
            // Static decorative indicator, not a reported power state.
            let led = Path(ellipseIn: CGRect(x: x+w-7, y: faceY+depth/2-0.7, width: 1.4, height: 1.4))
            context.fill(led, with: .color(ZagPalette.blue.opacity(0.85)))
        }
        .frame(width: 42, height: 54)
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Group {
            if isTV { appleTV }
            else if isPad { tablet }
            else if model.face == .foldable { foldedPhone }
            else { phone }
        }
        .frame(width: 42, height: 54)
        .accessibilityHidden(true)
    }
}

// Read-only discovery helpers have a wall-clock deadline independent of
// tokio or a child keeping a pipe open. Output is captured to a private file.
private enum DesktopReadCommand {
    static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval, maxBytes: Int = 65536) -> Data? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("zloader-read-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("output")
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil }
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            let process = Process()
            let finished = DispatchSemaphore(value: 0)
            process.executableURL = executable
            process.arguments = arguments
            process.standardOutput = file
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            process.terminationHandler = { _ in finished.signal() }
            try process.run()
            if finished.wait(timeout: .now() + timeout) == .timedOut {
                if process.isRunning { process.terminate() }
                if finished.wait(timeout: .now() + 0.5) == .timedOut {
                    if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
                    _ = finished.wait(timeout: .now() + 1)
                }
                return nil
            }
            guard process.terminationStatus == 0,
                  let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
                  size.intValue <= maxBytes else { return nil }
            return try Data(contentsOf: url)
        } catch { return nil }
    }
}

// Coalesce concurrent foreground and maintenance requests; never run device
// discovery subprocesses on the main actor or the cooperative executor.
private actor DesktopDiscovery {
    static let shared = DesktopDiscovery()
    private var inFlight: Task<[WiredDevice]?, Never>?
    func scan() async -> [WiredDevice]? {
        if let inFlight { return await inFlight.value }
        let job = Task<[WiredDevice]?, Never> {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: WiredDevice.discover())
                }
            }
        }
        inFlight = job
        let result = await job.value
        inFlight = nil
        return result
    }
}

// Reuse the actual Apple ID verification editors and Digital Seal surface.
// The PIN is held only for the local helper's stdin, never in a report or log.
@MainActor
private final class DesktopTVPairingDialogModel: ObservableObject, Identifiable {
    nonisolated let id = UUID()
    let deviceTitle: String
    enum Phase: Equatable { case entry, verifying, cancelling, success, failure }
    @Published private(set) var phase: Phase = .entry
    @Published private(set) var message = ""
    private var pendingPIN: String?
    init(deviceTitle: String) { self.deviceTitle = deviceTitle }
    var cancelled: Bool { phase == .cancelling }
    func submit(_ pin: String) {
        guard phase == .entry, pin.utf8.count == 6,
              pin.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return }
        pendingPIN = pin
        phase = .verifying
    }
    func takePIN() -> String? {
        defer { pendingPIN = nil }
        return pendingPIN
    }
    func cancel() {
        guard phase == .entry else { return }
        pendingPIN = nil
        phase = .cancelling
    }
    func finish(_ result: String) {
        pendingPIN = nil
        message = result
        phase = result == DesktopTVPairingUI.pairedMessage ? .success : .failure
    }
}

@MainActor
private struct DesktopTVPairingSheet: View {
    @ObservedObject var model: DesktopTVPairingDialogModel
    let close: () -> Void
    @State private var digits = Array(repeating: "", count: 6)
    @State private var invalidPaste = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var palette: RefractionPalette { .init(dark: scheme == .dark) }
    private var valid: Bool { RefractionCodeEdit.valid(digits) && !invalidPaste }
    private var tvSymbol: String {
        NSImage(systemSymbolName: "appletv", accessibilityDescription: nil) != nil ? "appletv" : "tv"
    }
    private func submit() {
        guard valid, model.phase == .entry else { return }
        let pin = digits.joined()
        // Enter verifying synchronously before clearing the editor so a
        // simultaneous Return or click cannot submit another PIN.
        model.submit(pin)
        digits = Array(repeating: "", count: 6)
        invalidPaste = false
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        VStack(spacing: 16) {
            RefractionDialogHeader(title: "Pair Apple TV",
                                   detail: model.phase == .entry ? DesktopLanguage.copy("Enter the six-digit PIN shown on your Apple TV.") + "\n" + model.deviceTitle : model.deviceTitle,
                                   symbol: tvSymbol)
            if model.phase == .entry {
                VStack(spacing: 10) {
                    RefractionCodeInput(digits: $digits, invalidPaste: $invalidPaste, palette: palette,
                                        onVerify: submit)
                        .frame(height: RefractionPalette.fieldHeight)
                        .accessibilityHint(Text(verbatim: DesktopLanguage.copy("Pairing starts automatically after all six digits are entered.")))
                    if invalidPaste {
                        Text(DesktopLanguage.copy("Enter exactly six digits.")).font(.caption).foregroundStyle(.red)
                    }
                }
            } else if model.phase == .success {
                Text(DesktopLanguage.copy("Your Apple TV has been paired successfully."))
                    .font(.system(size: 14)).foregroundStyle(palette.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.phase == .failure {
                Text(verbatim: DesktopLanguage.copy(model.message))
                    .font(.system(size: 14)).foregroundStyle(palette.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(model.phase == .cancelling ? DesktopLanguage.copy("Closing the pairing session…") : DesktopLanguage.copy("Verifying the PIN and saving the authenticated pairing…"))
                    .font(.system(size: 14)).foregroundStyle(palette.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // One stable control throughout the flow, with the same independent
            // green wave as the website-inspired signing seal. No fake percent.
            ZStack {
                RefractionSealSurface(progress: model.phase == .verifying ? 0.55 : (model.phase == .success ? 1 : 0),
                                      working: model.phase == .verifying,
                                      success: model.phase == .success)
                switch model.phase {
                case .entry:
                    Button(action: submit) {
                        Text(DesktopLanguage.copy("Pair")).font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white.opacity(valid ? 1 : 0.55))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .modifier(RefractionHandCursor(actionable: valid))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!valid)
                case .verifying, .cancelling:
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text(model.phase == .verifying ? DesktopLanguage.copy("Pairing…") : DesktopLanguage.copy("Cancelling…"))
                            .font(.system(size: 16, weight: .semibold))
                    }.foregroundStyle(.white)
                case .success:
                    Label(DesktopLanguage.copy("Successfully paired"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.97)))
                case .failure:
                    Label(DesktopLanguage.copy("Pairing not completed"), systemImage: "exclamationmark.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(height: RefractionPalette.sealHeight)
            if model.phase == .entry {
                RefractionCancelLink(title: "Cancel", role: .cancel) {
                    digits = Array(repeating: "", count: 6)
                    model.cancel()
                }.keyboardShortcut(.cancelAction)
            } else if model.phase == .success || model.phase == .failure {
                RefractionCancelLink(title: "Done", action: close)
                    .keyboardShortcut(.defaultAction)
            } else {
                Text(" ").font(.system(size: 14))
                    .accessibilityHidden(true)
            }
        }
        .modifier(RefractionDialogChrome())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: model.phase)
        // A completed typed or pasted PIN uses exactly the manual Pair action.
        // The model's entry-phase guard prevents duplicate submission.
        .onChange(of: valid) { complete in
            if complete && !invalidPaste { submit() }
        }
        .onDisappear { digits = Array(repeating: "", count: 6); model.cancel() }
        .interactiveDismissDisabled()
    }
}

// One sheet for the entire Apple TV workflow. The existing PIN sheet is
// embedded unchanged, so no competing modal presentations or PIN storage.
@MainActor
private final class DesktopTVFlowModel: ObservableObject, Identifiable {
    nonisolated let id = UUID()
    enum Stage: Equatable {
        case instructions, discovering, selection, connecting, replace, forget, forgetting, pin, success, failure
    }
    @Published private(set) var stage: Stage = .instructions
    @Published private(set) var candidates: [DesktopTVPairingUI.Candidate] = []
    @Published var selectedTarget: String? = nil
    @Published private(set) var deviceTitle = ""
    @Published private(set) var message = ""
    @Published private(set) var pin: DesktopTVPairingDialogModel?
    let forgetting: Bool
    private var decision: CheckedContinuation<Bool, Never>?
    private var nextStage: Stage = .connecting

    init(forgetting: Bool = false, deviceTitle: String = "") {
        self.forgetting = forgetting
        self.deviceTitle = deviceTitle
        self.stage = forgetting ? .forget : .instructions
    }
    var selected: DesktopTVPairingUI.Candidate? {
        candidates.first { $0.target == selectedTarget }
    }
    func setCandidates(_ values: [DesktopTVPairingUI.Candidate]) {
        candidates = values
        selectedTarget = values.count == 1 ? values.first?.target : nil
    }
    func chooseDevice(_ value: DesktopTVPairingUI.Candidate) { deviceTitle = value.title }
    func ask(_ stage: Stage, next: Stage) async -> Bool {
        guard !Task.isCancelled else { return false }
        return await withCheckedContinuation { continuation in
            self.decision = continuation
            self.nextStage = next
            self.stage = stage
        }
    }
    func respond(_ accepted: Bool) {
        guard let decision else { return }
        if accepted && stage == .selection && selected == nil { return }
        self.decision = nil
        if accepted { stage = nextStage }
        decision.resume(returning: accepted)
    }
    func showPIN(_ model: DesktopTVPairingDialogModel) {
        pin = model
        stage = .pin
    }
    func finish(_ message: String, success: Bool) {
        self.message = message
        stage = success ? .success : .failure
    }
}

@MainActor
private struct DesktopTVFlowSheet: View {
    @ObservedObject var model: DesktopTVFlowModel
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var palette: RefractionPalette { .init(dark: scheme == .dark) }
    private var tvSymbol: String {
        NSImage(systemSymbolName: "appletv", accessibilityDescription: nil) != nil ? "appletv" : "tv"
    }
    private var title: String {
        if model.forgetting { return "Forget Apple TV" }
        return model.stage == .replace ? "Pair Apple TV Again" : "Pair Apple TV"
    }
    private var detail: String {
        switch model.stage {
        case .instructions: return "Connect your Mac and Apple TV to the same network."
        case .discovering: return "Looking for Apple TVs available for PIN pairing."
        case .selection: return "Choose your Apple TV. A six-digit PIN will appear on its screen."
        case .connecting: return model.deviceTitle.isEmpty ? "Opening a secure pairing session…" : model.deviceTitle
        case .replace: return "A saved pairing already exists for this Apple TV."
        case .forget: return model.deviceTitle
        case .forgetting: return "Removing the saved pairing from this Mac…"
        case .success, .failure: return model.deviceTitle
        case .pin: return model.deviceTitle
        }
    }
    private var working: Bool {
        model.stage == .discovering || model.stage == .connecting || model.stage == .forgetting
    }
    private var awaitingChoice: Bool {
        model.stage == .instructions || model.stage == .selection || model.stage == .replace || model.stage == .forget
    }
    private var actionTitle: String {
        switch model.stage {
        case .instructions: return "Find Apple TVs"
        case .selection: return "Pair"
        case .replace: return "Pair Again"
        case .forget: return "Forget"
        default: return "Continue"
        }
    }
    private var workingTitle: String {
        switch model.stage {
        case .discovering: return "Discovering…"
        case .forgetting: return "Forgetting…"
        default: return "Connecting…"
        }
    }
    private var canProceed: Bool { model.stage != .selection || model.selected != nil }
    private func bodyText(_ value: String) -> some View {
        Text(verbatim: DesktopLanguage.copy(value)).font(.system(size: 14)).foregroundStyle(palette.secondary)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
    private func choiceRow(_ candidate: DesktopTVPairingUI.Candidate) -> some View {
        let selected = model.selectedTarget == candidate.target
        return Button { model.selectedTarget = candidate.target } label: {
            HStack(spacing: 12) {
                Image(systemName: tvSymbol).font(.system(size: 24, weight: .light)).foregroundStyle(palette.accent)
                    .frame(width: 36).accessibilityHidden(true)
                Text(verbatim: candidate.title).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(palette.primary).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20)).foregroundStyle(selected ? palette.focus : palette.secondary)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: RefractionPalette.fieldHeight)
            .background(palette.ghost, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous)
                .strokeBorder(selected ? palette.focus : palette.border, lineWidth: selected ? 2 : 1).allowsHitTesting(false))
            .contentShape(RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
        }
        .buttonStyle(.plain)
        .modifier(RefractionHandCursor())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    @ViewBuilder private var flowContent: some View {
        VStack(spacing: 16) {
            RefractionDialogHeader(title: title, detail: detail, symbol: tvSymbol)
            switch model.stage {
            case .instructions:
                VStack(alignment: .leading, spacing: 10) {
                    Text(DesktopLanguage.copy("On your Apple TV")).font(.system(size: 14, weight: .semibold))
                    Text(DesktopLanguage.copy("Settings → Remotes and Devices → Remote App and Devices"))
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(palette.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(DesktopLanguage.copy("Leave this screen open while Zag Loader searches."))
                        .font(.system(size: 14)).foregroundStyle(palette.secondary)
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.ghost, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous)
                    .strokeBorder(palette.border).allowsHitTesting(false))
            case .selection:
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.candidates, id: \.target) { candidate in choiceRow(candidate) }
                    }.padding(2)
                }
                .frame(height: min(CGFloat(model.candidates.count) * 76 + 4, 280))
                bodyText(DesktopLanguage.copy("Existing pairings will not be replaced without your permission."))
            case .replace:
                bodyText(model.deviceTitle + "\n\n" + DesktopLanguage.copy("Pair Again replaces the local record only after successful PIN authentication. Installed apps and signing accounts are unchanged."))
            case .forget:
                bodyText(DesktopLanguage.copy("Remove this Apple TV’s saved pairing from your Mac? Installed apps, certificates and Apple IDs are not affected. To revoke remote authorization as well, use Remote App and Devices on Apple TV."))
            case .success, .failure:
                bodyText(model.message)
            default:
                EmptyView()
            }
            if awaitingChoice {
                Button { model.respond(true) } label: { Text(verbatim: DesktopLanguage.copy(actionTitle)) }
                    .buttonStyle(RefractionSealButtonStyle())
                    .modifier(RefractionHandCursor(actionable: canProceed))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canProceed)
                RefractionCancelLink(title: "Cancel", role: .cancel) { model.respond(false) }
                    .keyboardShortcut(.cancelAction)
            } else {
                ZStack {
                    RefractionSealSurface(progress: working ? 0.55 : (model.stage == .success ? 1 : 0),
                                          working: working, success: model.stage == .success)
                    if working {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small).tint(.white)
                            Text(verbatim: DesktopLanguage.copy(workingTitle)).font(.system(size: 16, weight: .semibold))
                        }.foregroundStyle(.white)
                    } else {
                        Label(model.stage == .success ? (model.forgetting ? DesktopLanguage.copy("Successfully forgotten") : DesktopLanguage.copy("Successfully paired")) : (model.forgetting ? DesktopLanguage.copy("Could not forget") : DesktopLanguage.copy("Pairing not completed")),
                              systemImage: model.stage == .success ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    }
                }.frame(height: RefractionPalette.sealHeight)
                if !working {
                    RefractionCancelLink(title: "Done", action: close).keyboardShortcut(.defaultAction)
                } else {
                    Text(" ").font(.system(size: 14)).accessibilityHidden(true)
                }
            }
        }
        .modifier(RefractionDialogChrome())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: model.stage)
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Group {
            if model.stage == .pin, let pin = model.pin {
                DesktopTVPairingSheet(model: pin, close: close)
            } else {
                flowContent
            }
        }
        .interactiveDismissDisabled()
        .onDisappear { model.respond(false) }
    }
}

private enum DesktopTVPairingUI {
    struct Candidate: Sendable {
        let target: String
        let title: String
    }

    static var helper: URL? {
        guard Bundle.main.object(forInfoDictionaryKey: "ZagTVOSDevelopment") as? Bool == true,
              let url = Bundle.main.resourceURL?.appendingPathComponent("DesktopEngine/helpers/zag-tvos"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    static func candidates(_ helper: URL) -> [Candidate] {
        guard let data = DesktopReadCommand.run(helper, ["discover", "--seconds", "3"], timeout: 18, maxBytes: 524288),
              let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              report["schema"] as? String == "zag-tvos-diagnostics/1", report["ok"] as? Bool == true,
              let rows = report["manual_pairing"] as? [[String: Any]], rows.count <= 32 else { return [] }
        var found: [Candidate] = []
        var seen = Set<String>()
        for row in rows {
            guard row["eligible"] as? Bool == true, let model = row["model"] as? String, model.hasPrefix("AppleTV") else { continue }
            let target = (row["identifier"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (row["instance"] as? String ?? "")
            guard !target.isEmpty, target.utf8.count <= 128, !target.contains("…"), !target.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }), seen.insert(target).inserted else { continue }
            let name = (row["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (row["instance"] as? String ?? "Apple TV")
            found.append(Candidate(target: target, title: String(name.prefix(100)) + " · " + WiredDevice.friendlyModel(model)))
        }
        return found
    }

    static let existingPairing = "A saved pairing already exists for this Apple TV."
    static let pairedMessage = "Apple TV paired. Refreshing the authenticated device connection."

    @MainActor static func pair(_ helper: URL, _ candidate: Candidate, replacing: Bool = false,
                                presentPIN: (DesktopTVPairingDialogModel) -> Void) async -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("zag-tv-pair-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            let resultURL = directory.appendingPathComponent("report.json")
            guard FileManager.default.createFile(atPath: resultURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return "Could not start pairing." }
            let output = try FileHandle(forWritingTo: resultURL)
            defer { try? output.close() }
            let input = Pipe()
            let process = Process()
            process.executableURL = helper
            process.arguments = ["pair", "--target", candidate.target, "--host-name", "Zag Loader - macOS", "--seconds", "4", "--ui-pipe"] + (replacing ? ["--replace"] : [])
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            defer {
                try? input.fileHandleForWriting.close()
                if process.isRunning { process.terminate() }
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 235
            var requestedPIN = false
            var submittedPIN = false
            var dialog: DesktopTVPairingDialogModel?
            var eventLength = 0
            func readReport() -> Data? {
                guard let size = try? FileManager.default.attributesOfItem(atPath: resultURL.path)[.size] as? NSNumber,
                      size.intValue <= 524288 else { return nil }
                return try? Data(contentsOf: resultURL)
            }
            while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline && !Task.isCancelled {
                guard let bytes = readReport() else { return "Pairing returned an invalid report. Refresh devices before retrying." }
                if !requestedPIN, let newline = bytes.firstIndex(of: 10), newline < 128,
                   let event = try? JSONSerialization.jsonObject(with: Data(bytes.prefix(upTo: newline))) as? [String: String],
                   event == ["event": "pairing_pin_requested"] {
                    requestedPIN = true
                    eventLength = newline + 1
                    let model = DesktopTVPairingDialogModel(deviceTitle: candidate.title)
                    dialog = model
                    presentPIN(model)
                }
                if let dialog {
                    if dialog.cancelled { return "Pairing cancelled. No PIN was submitted." }
                    if !submittedPIN, let value = dialog.takePIN() {
                        guard process.isRunning else { return "The PIN expired. Try pairing again with the current PIN." }
                        // PIN is never a command-line argument, file, or diagnostic field.
                        try input.fileHandleForWriting.write(contentsOf: Data((value + "\n").utf8))
                        try input.fileHandleForWriting.close()
                        submittedPIN = true
                    }
                }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            guard !process.isRunning, let bytes = readReport(), bytes.count >= eventLength,
                  let report = try? JSONSerialization.jsonObject(with: Data(bytes.dropFirst(eventLength))) as? [String: Any],
                  report["schema"] as? String == "zag-tvos-diagnostics/1", report["operation"] as? String == "pair" else {
                return "Pairing did not complete. Refresh devices and check the Apple TV before retrying."
            }
            if process.terminationStatus == 0, requestedPIN, submittedPIN, report["ok"] as? Bool == true,
               let record = report["record"] as? [String: Any], let id = record["id"] as? String,
               id.range(of: #"^[a-f0-9]{16}$"#, options: .regularExpression) != nil {
                return pairedMessage
            }
            let error = report["error"] as? [String: Any]
            switch error?["code"] as? String {
            case "already_paired": return existingPairing
            case "invalid_pin", "authentication_failed": return "The PIN was rejected or expired. Try pairing again with the current PIN."
            case "not_found", "ambiguous_target": return "The selected Apple TV is no longer uniquely available. Open Remote App and Devices on the Apple TV and try again."
            case "timeout": return "Pairing timed out. Check the Apple TV and refresh devices."
            default: return "Pairing did not complete. Check the Apple TV and try again. Existing pairings were not deliberately replaced."
            }
        } catch { return "Pairing was interrupted. Refresh devices before trying again." }
    }
}

private struct WiredDevice: Sendable, Equatable {
    // Translate only recognised status segments at display time; preserve model names and OS versions.
    var localizedDetail: String {
        let parts = detail.components(separatedBy: " · ")
        guard parts.count > 1 else { return DesktopLanguage.copy(detail) }
        return parts.map { part in
            switch part {
            case "Trusted connection", "Trust not verified", "Network reachable", "Pairing not verified", "Installation not supported":
                return DesktopLanguage.copy(part)
            default: return part
            }
        }.joined(separator: " · ")
    }

    let title: String
    let detail: String
    let ready: Bool
    var developerModeRequired = false
    var trusted = false
    var modelIdentifier: String? = nil
    var networkOnlyCount = 0
    var udid: String? = nil
    var usb = false
    var wifi = false
    var systemVersion: String? = nil
    var tvRecordID: String? = nil
    var isAppleTV: Bool { tvRecordID != nil }
    var requiresLegacyPairing: Bool {
        !isAppleTV && DesktopLegacySetupPolicy.supportsIOS16Setup(version: systemVersion, trusted: trusted)
    }
    var stableID: String { udid?.lowercased() ?? "" }

    static func friendlyModel(_ identifier: String) -> String {
        DesktopDeviceModels.model(identifier).name
    }

    static func discoverAppleTVs() -> [WiredDevice] {
        guard Bundle.main.object(forInfoDictionaryKey: "ZagTVOSDevelopment") as? Bool == true,
              let helper = Bundle.main.resourceURL?.appendingPathComponent("DesktopEngine/helpers/zag-tvos"),
              FileManager.default.isExecutableFile(atPath: helper.path) else { return [] }
        let deadline = ProcessInfo.processInfo.systemUptime + 16
        func query(_ args: [String]) -> [String: Any]? {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0,
                  let data = DesktopReadCommand.run(helper, args, timeout: min(8, remaining), maxBytes: 524288),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["ok"] as? Bool == true else { return nil }
            return object
        }
        guard let rows = query(["list"])?["records"] as? [[String: Any]], rows.count <= 64 else { return [] }
        var result: [WiredDevice] = []
        for row in rows.prefix(16) {
            guard let record = row["id"] as? String,
                  record.range(of: #"^[a-f0-9]{16}$"#, options: .regularExpression) != nil,
                  let savedID = row["saved_udid"] as? String,
                  savedID.range(of: #"^(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{8}-[a-fA-F0-9]{16})$"#, options: .regularExpression) != nil,
                  let savedModel = row["model"] as? String, savedModel.hasPrefix("AppleTV") else { continue }
            let savedName = (row["name"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(128)) } ?? friendlyModel(savedModel)
            let remembered = WiredDevice(title: savedName, detail: friendlyModel(savedModel) + " · Pairing not verified",
                ready: false, trusted: false, modelIdentifier: savedModel, udid: savedID,
                usb: false, wifi: false, systemVersion: nil, tvRecordID: record)
            guard let report = query(["inspect", "--device", record, "--seconds", "1"]),
                  let returned = report["record"] as? [String: Any], returned["id"] as? String == record,
                  let info = report["device"] as? [String: Any], info["device_class"] as? String == "AppleTV",
                  let id = info["udid"] as? String,
                  id.range(of: #"^(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{8}-[a-fA-F0-9]{16})$"#, options: .regularExpression) != nil,
                  let model = info["product_type"] as? String, model.hasPrefix("AppleTV"),
                  let version = info["tvos_version"] as? String,
                  version.range(of: #"^[0-9]+(?:\.[0-9]+){1,2}$"#, options: .regularExpression) != nil,
                  id.lowercased() == savedID.lowercased() else {
                result.append(remembered)
                continue
            }
            // Use the authenticated inspect response on every refresh. Never
            // substitute the name in the saved pairing-list record here.
            let reportedName = (info["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = reportedName.flatMap { $0.isEmpty ? nil : String($0.prefix(128)) } ?? friendlyModel(model)
            result.append(WiredDevice(title: name, detail: friendlyModel(model) + " · tvOS " + version + " · Network reachable",
                ready: true, trusted: true, modelIdentifier: model, udid: id,
                usb: false, wifi: true, systemVersion: version, tvRecordID: record))
        }
        return result
    }

    static func discover() -> [WiredDevice]? {
        let bundled = Bundle.main.object(forInfoDictionaryKey: "ZagEngineBundled") as? Bool == true
        let helper = bundled ? Bundle.main.resourceURL?.appendingPathComponent("DesktopEngine/helpers/zag-usb") : URL(fileURLWithPath: ProcessInfo.processInfo.environment["ZAG_INSTALLER_ROOT"] ?? NSHomeDirectory() + "/Documents/ZagStore-claude").appendingPathComponent("tools/zag-loader/native-usb/target/release/zag-usb")
        let televisions = discoverAppleTVs()
        guard let helper, FileManager.default.isExecutableFile(atPath: helper.path) else { return televisions.isEmpty ? nil : televisions }
        let deadline = ProcessInfo.processInfo.systemUptime + 24
        func query(_ args: [String]) -> [String: Any]? {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0,
                  let data = DesktopReadCommand.run(helper, args, timeout: min(12, remaining)),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return object
        }
        guard let rows = query(["discover-grouped"])?["devices"] as? [[String: Any]], rows.count <= 64 else { return televisions.isEmpty ? nil : televisions }
        var result: [WiredDevice] = []
        for row in rows {
            guard let id = row["udid"] as? String, let usb = row["usb"] as? Bool,
                  let wifi = row["network"] as? Bool, usb || wifi else { continue }
            // Use the exact advertised transport. Never silently authorize writes
            // via Wi-Fi when the preferred USB connection failed validation.
            let report = query(["device-status", id, usb ? "usb" : "network"])
            let trusted = report?["trust_verified"] as? Bool == true
            let info = report?["device"] as? [String: Any]
            let model = info?["ProductType"] as? String
            let name = info?["DeviceName"] as? String ?? "Unverified device"
            let version = info?["ProductVersion"] as? String
            let developerMode = report?["developer_mode"] as? Bool
            let deviceClass = info?["DeviceClass"] as? String
            let isPad = deviceClass == "iPad" && model?.hasPrefix("iPad") == true
            let isPhone = deviceClass == "iPhone" && model?.hasPrefix("iPhone") == true
            let supported = isPad || isPhone
            let ready = trusted && developerMode == true && supported
            let connection = trusted ? "Trusted connection" : "Trust not verified"
            let platform = isPad ? "iPadOS" : (isPhone ? "iOS" : "OS")
            let support = trusted && !supported ? "Installation not supported" : nil
            result.append(WiredDevice(title: name, detail: [model.map { friendlyModel($0) }, version.map { platform + " " + $0 }, connection, support].compactMap { $0 }.joined(separator: " · "), ready: ready, developerModeRequired: developerMode == false, trusted: trusted, modelIdentifier: model, udid: id, usb: usb, wifi: wifi, systemVersion: trusted ? version : nil))
        }
        // Prefer the dedicated Apple TV record over an unverified mobile discovery of the same UDID.
        return televisions + result
    }

    private static func inspectUSB() -> WiredDevice {
        let bundled = Bundle.main.object(forInfoDictionaryKey: "ZagEngineBundled") as? Bool == true
        let helper: URL?
        if bundled {
            helper = Bundle.main.resourceURL?.appendingPathComponent("DesktopEngine/helpers/zag-usb")
        } else {
            let root = ProcessInfo.processInfo.environment["ZAG_INSTALLER_ROOT"]
                ?? NSHomeDirectory() + "/Documents/ZagStore-claude"
            helper = URL(fileURLWithPath: root).appendingPathComponent("tools/zag-loader/native-usb/target/release/zag-usb")
        }
        guard let helper, FileManager.default.isExecutableFile(atPath: helper.path) else {
            return WiredDevice(title: "Native USB helper unavailable",
                               detail: "Zag Loader requires its bundled USB helper.", ready: false)
        }
        do {
            let process = Process()
            let stdout = Pipe()
            process.executableURL = helper
            process.arguments = ["status"]
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus == 0, data.count <= 8192,
               let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               report["transport"] as? String == "system-usbmuxd",
               report["trust_verified"] as? Bool == false,
               let code = report["diagnostic"] as? String {
                switch code {
                case "no_device":
                    return WiredDevice(title: "No wired device", detail: "Connect your device using a data-capable USB cable.", ready: false)
                case "multiple_devices":
                    return WiredDevice(title: "Multiple wired devices", detail: "Disconnect other devices and leave only the intended device connected.", ready: false)
                case "pairing_unavailable":
                    return WiredDevice(title: "USB trust unavailable", detail: "Unlock your device and confirm Trust if prompted. Existing pairing is not reset.", ready: false)
                case "session_failed", "connection_failed":
                    return WiredDevice(title: "USB session unavailable", detail: "Unlock your device, reconnect the cable and check Trust if prompted.", ready: false)
                case "unsupported_device":
                    return WiredDevice(title: "Unsupported device", detail: "This installer currently requires an iPhone or iPad.", ready: false)
                default: break
                }
            }
            guard process.terminationStatus == 0, data.count <= 8192,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  root["transport"] as? String == "system-usbmuxd",
                  root["trust_verified"] as? Bool == true,
                  let info = root["device"] as? [String: Any],
                  let kind = info["DeviceClass"] as? String,
                  let version = info["ProductVersion"] as? String,
                  let model = info["ProductType"] as? String,
                  (kind == "iPhone" && model.hasPrefix("iPhone")) || (kind == "iPad" && model.hasPrefix("iPad")),
                  let name = info["DeviceName"] as? String else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let developerMode = root["developer_mode"] as? Bool
            let ready = developerMode == true
            let modelName = friendlyModel(model)
            let modelAlreadyInName = name.range(of: modelName, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            return WiredDevice(title: name,
                               detail: ((modelAlreadyInName ? [] : [modelName]) + ["\(kind == "iPad" ? "iPadOS" : "iOS") \(version)",
                                        "Trusted connection"])
                                   .joined(separator: " · "),
                               ready: ready, developerModeRequired: developerMode == false, trusted: true, modelIdentifier: model, udid: root["udid"] as? String, usb: true, systemVersion: version)
        } catch {
            return WiredDevice(title: "No trusted wired device",
                               detail: "Connect and unlock one iPhone or iPad; confirm Trust and Developer Mode.",
                               ready: false)
        }
    }
}

// Shared with the production WordPress Refraction theme and realtime analytics.
private enum ZagPalette {
    static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255,
              green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }
    static let cyan = rgb(0x00e5ff)
    static let blue = rgb(0x2979ff)
    static let violet = rgb(0x8b5cf6)
    static let magenta = rgb(0xff2bd6)
    static let spectrum = LinearGradient(colors: [cyan, blue, violet, magenta], startPoint: .leading, endPoint: .trailing)
}

private enum RememberedAccounts {
    static func decode(_ data: String) -> [String] {
        guard let bytes = data.data(using: .utf8),
              let values = try? JSONDecoder().decode([String].self, from: bytes) else { return [] }
        return Array(values.prefix(20))
    }
    static func encode(_ values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(Array(values.prefix(20))) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// The zagstore.app installation page's switch (.zi-switch), shared with Windows:
/// 51×31 pill; off = --bg-sunken with a 1-pt --border-strong edge; on = --spectrum-brand
/// (cyan → blue → magenta), crossfading over 350 ms ease; 27-pt white thumb travelling
/// 20 pt over 480 ms cubic-bezier(.16, 1, .3, 1); disabled = switch at 50%; label 15.5 pt
/// semibold, 18 pt before the switch. No motion with Reduce Motion.
enum ZagSwitchTokens {
    static let width: CGFloat = 51, height: CGFloat = 31, thumb: CGFloat = 27, inset: CGFloat = 2, travel: CGFloat = 20
    static let labelSize: CGFloat = 15.5, gap: CGFloat = 18, disabledOpacity = 0.5
    static let cyan = Color(red: 0x13 / 255, green: 0xd5 / 255, blue: 0xed / 255)
    static let blue = Color(red: 0x47 / 255, green: 0x77 / 255, blue: 0xf8 / 255)
    static let magenta = Color(red: 0xbc / 255, green: 0x44 / 255, blue: 0xe5 / 255)
    static func track(_ dark: Bool) -> Color { dark ? Color(red: 0x03 / 255, green: 0x04 / 255, blue: 0x0a / 255) : Color(red: 0xee / 255, green: 0xf2 / 255, blue: 0xf9 / 255) }
    static func edge(_ dark: Bool) -> Color { dark ? Color(red: 160 / 255, green: 180 / 255, blue: 1).opacity(0.20) : Color(red: 30 / 255, green: 48 / 255, blue: 90 / 255).opacity(0.18) }
    static func label(_ dark: Bool) -> Color { dark ? Color(red: 0xf3 / 255, green: 0xf5 / 255, blue: 0xfb / 255) : Color(red: 0x0f / 255, green: 0x17 / 255, blue: 0x29 / 255) }
    static let shade = Color(red: 10 / 255, green: 16 / 255, blue: 40 / 255)
    static let thumbMotion = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.48)
    static let fillMotion = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.35)
}

private struct ZagSwitchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

struct ZagSwitchToggleStyle: ToggleStyle {
    /// Shows a configuration fixed by the selected file: full colour, not changeable.
    var locked = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let dark = colorScheme == .dark
        let on = configuration.isOn
        return Button { if !locked { configuration.isOn.toggle() } } label: {
            HStack(spacing: ZagSwitchTokens.gap) {
                configuration.label
                    .font(.system(size: ZagSwitchTokens.labelSize, weight: .semibold))
                    .foregroundStyle(ZagSwitchTokens.label(dark))
                    .lineLimit(1)
                ZStack(alignment: .leading) {
                    Capsule().fill(ZagSwitchTokens.track(dark))
                    Capsule().strokeBorder(ZagSwitchTokens.edge(dark), lineWidth: 1)
                        .opacity(on ? 0 : 1)
                        .animation(reduceMotion ? nil : ZagSwitchTokens.fillMotion, value: on)
                    Capsule().fill(LinearGradient(stops: [.init(color: ZagSwitchTokens.cyan, location: 0),
                                                         .init(color: ZagSwitchTokens.blue, location: 0.5),
                                                         .init(color: ZagSwitchTokens.magenta, location: 1)],
                                                  startPoint: .leading, endPoint: .trailing))
                        .opacity(on ? 1 : 0)
                        .animation(reduceMotion ? nil : ZagSwitchTokens.fillMotion, value: on)
                    Circle().fill(Color.white)
                        .overlay { Circle().strokeBorder(ZagSwitchTokens.shade.opacity(0.06), lineWidth: 0.5) }
                        .frame(width: ZagSwitchTokens.thumb, height: ZagSwitchTokens.thumb)
                        .shadow(color: ZagSwitchTokens.shade.opacity(0.28), radius: 3, x: 0, y: 2)
                        .offset(x: ZagSwitchTokens.inset + (on ? ZagSwitchTokens.travel : 0))
                        .animation(reduceMotion ? nil : ZagSwitchTokens.thumbMotion, value: on)
                }
                .frame(width: ZagSwitchTokens.width, height: ZagSwitchTokens.height)
                .opacity(isEnabled ? 1 : ZagSwitchTokens.disabledOpacity)
            }
            .contentShape(Rectangle())
        }
        // Not .plain, which greys the label when disabled: as on the website, only the switch dims.
        .buttonStyle(ZagSwitchButtonStyle())
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .disabled(locked || !isEnabled)
        }
    }
}

fileprivate struct ImportedApplication: Decodable, Sendable {
    let name: String
    let bundle: String
    let version: String
    let build: String
    let icon: String?
    let minimumOS: String?
    let deviceFamilies: [Int]?
    let platforms: [String]?
    let entitlements: [String]?
    let extensions: [String]?
    let unreadableExtensions: Int?
    let fileSharing: Bool?

    static func inspect(_ url: URL) -> ImportedApplication? {
        let bundled = Bundle.main.object(forInfoDictionaryKey: "ZagEngineBundled") as? Bool == true
        let root = bundled
            ? Bundle.main.resourceURL?.appendingPathComponent("DesktopEngine")
            : URL(fileURLWithPath: ProcessInfo.processInfo.environment["ZAG_INSTALLER_ROOT"]
                ?? NSHomeDirectory() + "/Documents/ZagStore-claude")
        guard let root else { return nil }
        let script = root.appendingPathComponent("tools/zag-loader/ipa_preview.py")
        let process = Process()
        process.executableURL = bundled ? root.appendingPathComponent("python/bin/python3")
            : URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-B", script.path, url.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, data.count <= 512 * 1024 else { return nil }
            return try JSONDecoder().decode(ImportedApplication.self, from: data)
        } catch { return nil }
    }
}

fileprivate struct ImportedCustomization: Codable, Equatable {
    var name = ""
    var version = ""
    var build = ""
    var fileSharing = false
    var instance = ""
    var removeExtensions = false

    init() {}
    init(_ app: ImportedApplication) {
        name = app.name
        version = app.version
        build = app.build
        fileSharing = app.fileSharing ?? false
    }

    var valid: Bool {
        let pattern = #"^[0-9]{1,9}(?:\.[0-9]{1,9}){0,3}$"#
        return !name.isEmpty && name.unicodeScalars.count <= 120 &&
            name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
            !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } &&
            version.range(of: pattern, options: .regularExpression) != nil &&
            build.range(of: pattern, options: .regularExpression) != nil &&
            (instance.isEmpty || instance.range(of: #"^[A-Za-z0-9-]{1,48}$"#, options: .regularExpression) != nil)
    }

    func arguments(for app: ImportedApplication) -> [String] {
        var result: [String] = []
        if !instance.isEmpty { result += ["--instance=" + instance] }
        if removeExtensions { result += ["--remove-extensions"] }
        if name != app.name { result += ["--display-name=" + name] }
        if version != app.version { result += ["--custom-version", version] }
        if build != app.build { result += ["--custom-build", build] }
        if fileSharing != (app.fileSharing ?? false) {
            result += ["--file-sharing", fileSharing ? "enabled" : "disabled"]
        }
        return result
    }
}

// Presets are explicitly applied and scoped to the exact source version.
private enum DesktopSigningPresets {
    private static let storageKey = "zLoader.signingPresets.v1"
    private static func key(_ app: ImportedApplication) -> String {
        let identity = [app.bundle.lowercased(), app.version, app.build].joined(separator: "|")
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private static func entries() -> [String: ImportedCustomization] {
        guard let data = UserDefaults.standard.data(forKey: storageKey), data.count <= 256 * 1024,
              let decoded = try? JSONDecoder().decode([String: ImportedCustomization].self, from: data)
        else { return [:] }
        return decoded
    }
    static func load(_ app: ImportedApplication) -> ImportedCustomization? {
        guard let value = entries()[key(app)], value.valid else { return nil }
        return value
    }
    static func save(_ value: ImportedCustomization, for app: ImportedApplication) -> Bool {
        guard value.valid else { return false }
        var saved = entries()
        let id = key(app)
        guard saved[id] != nil || saved.count < 100 else { return false }
        saved[id] = value
        guard let data = try? JSONEncoder().encode(saved), data.count <= 256 * 1024 else { return false }
        UserDefaults.standard.set(data, forKey: storageKey)
        return true
    }
    static func remove(_ app: ImportedApplication) {
        var saved = entries()
        saved.removeValue(forKey: key(app))
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: storageKey) }
    }
}

private struct LocalAppleSessionStatus: Decodable, Sendable, Equatable {
    let account: String
    let expires: Double?
    let name: String

    var isSigned: Bool {
        guard let expires else { return false }
        return expires > Date().timeIntervalSince1970 + 60
    }

    static func load(accounts: [String], engine: URL) -> [Self]? {
        guard !accounts.isEmpty else { return [] }
        let python = engine.appendingPathComponent("python/bin/python3")
        let script = engine.appendingPathComponent("tools/zag-loader/zag_loader.py")
        let helpers = engine.appendingPathComponent("helpers")
        guard FileManager.default.isExecutableFile(atPath: python.path) else { return nil }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = python
        process.arguments = ["-B", script.path, "--precompiled-helpers", helpers.path, "session-status"]
            + accounts.flatMap { ["--account", $0] }
        let relay = DesktopCredentialRelay(bundled: true)
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "PYTHONDONTWRITEBYTECODE": "1"]
            .merging(relay != nil ? ["ZAG_CREDENTIAL_RELAY": "stdio"] : [:]) { _, new in new }
        let requests = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = relay != nil ? requests : FileHandle.nullDevice
        defer { relay?.stop() }
        do {
            try process.run()
            // Credential requests (one line each) precede the final JSON result line.
            var buffer = Data()
            var result: Data?
            let reader = pipe.fileHandleForReading
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                guard buffer.count <= DesktopCredentialRelay.requestLimit + 65536 else { process.terminate(); return nil }
                while let newline = buffer.firstIndex(of: 10) {
                    let line = Data(buffer.prefix(upTo: newline))
                    buffer.removeSubrange(...newline)
                    if line.starts(with: Data(#"{"type":"credential","#.utf8)), let relay,
                       let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                       let request = object["request"] as? [String: Any], request["op"] as? String == "exists" || request["op"] as? String == "get" {
                        requests.fileHandleForWriting.write(relay.answer(request))
                    } else {
                        result = line
                    }
                }
            }
            try? requests.fileHandleForWriting.close()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let data = result ?? (buffer.isEmpty ? nil : buffer), data.count <= 65536 else { return nil }
            return try JSONDecoder().decode([Self].self, from: data)
        } catch { return nil }
    }
}

private struct ChannelReleaseVersion: Sendable, Equatable {
    let version: String
    let build: String
    let expires: String
    let prereleaseNumber: String?
    let releaseClassification: String?
    let sequence: Int

    var isCurrent: Bool {
        guard let expiry = ISO8601DateFormatter().date(from: expires) else { return false }
        return expiry > Date()
    }

    func caption(channel: String) -> String {
        let name = (releaseClassification ?? channel).capitalized
        let label = prereleaseNumber.map { name + " " + $0 } ?? name
        return "\(version) \(label) (Build \(build))"
    }

    static func load(channel: String) async -> Self? {
        guard let payload = try? await ZagUpdateV2Discovery.fetchVerifiedForDisplay(channel: channel) else { return nil }
        // The signed IPA URL identifies the actual release tag. Build numbers
        // and prerelease ordinals are distinct and need not match.
        var ordinal: String?
        var classification: String?

        if let url = URL(string: payload.ipaURL),
           let tag = url.pathComponents.dropLast().last {
            let stableTag = "v" + payload.version

            if tag == stableTag {
                classification = "stable"
            } else {
                for kind in ["beta", "nightly"] {
                    let prefix = stableTag + "-" + kind + "."
                    guard tag.hasPrefix(prefix) else { continue }

                    let suffix = String(tag.dropFirst(prefix.count))

                    if suffix.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil {
                        classification = kind
                        ordinal = suffix
                        break
                    }
                }
            }
        }

        return Self(version: payload.version, build: payload.build,
                    expires: payload.expiresAt, prereleaseNumber: ordinal,
                    releaseClassification: classification, sequence: payload.sequence)
    }
}

// These results are display-only. Installation still performs its own
// independent signed release discovery and rollback/expiry validation.
private enum ChannelCaptionState: Equatable {
    case checking, available(ChannelReleaseVersion), unavailable

    func caption(channel: String) -> String {
        switch self {
        case .checking: return DesktopLanguage.copy("Checking…")
        case .available(let release) where release.isCurrent: return release.caption(channel: channel)
        default: return DesktopLanguage.copy("Release unavailable")
        }
    }

    var verified: Bool {
        if case .available(let release) = self { return release.isCurrent }
        return false
    }
}

private struct RefractionRefreshButton: View {
    let surface: Color
    let border: Color
    let foreground: Color
    var symbol: String = "arrow.clockwise"
    var text: String = "Refresh"
    var accessibilityTitle: String = "Refresh all devices"
    var alwaysExpanded = false
    var appleTVPairingGlyph = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Button(action: action) {
            ZStack(alignment: .leading) {
                Group {
                    if appleTVPairingGlyph {
                        // Apple TV hardware silhouette with a small pairing/add badge.
                        Image(systemName: NSImage(systemSymbolName: "appletv", accessibilityDescription: nil) != nil ? "appletv" : "tv")
                            .font(.system(size: 18, weight: .semibold))
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(1)
                                    .background(surface, in: Circle())
                                    .offset(x: 3, y: 2)
                            }
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 16, weight: .semibold))
                    }
                }
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
                Text(verbatim: DesktopLanguage.copy(text))
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize()
                    .padding(.leading, 32)
                    .padding(.trailing, 12)
                    .opacity(alwaysExpanded || hovered ? 1 : 0)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(foreground)
            .frame(width: (alwaysExpanded || hovered) ? nil : 32, height: 32, alignment: .leading)
            .clipped()
            .background(surface.opacity(hovered || alwaysExpanded ? 1 : 0.5), in: Capsule())
            .overlay { Capsule().strokeBorder(border, lineWidth: 1) }
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : desktopAnimation(duration: 0.32), value: hovered)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(DesktopLanguage.copy(accessibilityTitle))
        .onHover { inside in
            hovered = inside
            if inside && enabled { NSCursor.pointingHand.set() }
            else { NSCursor.arrow.set() }
        }
        .onContinuousHover { phase in
            if case .active = phase, enabled { NSCursor.pointingHand.set() }
        }
        .modifier(RefractionHandCursor())
    }
}


private struct LocalDevelopmentCertificate: Identifiable, Sendable {
    let id: String
    let name: String
    let expires: Date?
    let keyAvailable: Bool?
}

private enum LocalCertificateInventory {
    // Read certificate and identity references only. Never export a private key.
    static func load() -> [LocalDevelopmentCertificate]? {
        func query(_ itemClass: CFString) -> (OSStatus, [AnyObject]) {
            // Keep the read-only inventory silent even when Keychain access
            // requires authentication. Use a fresh context for each query.
            let context = LAContext()
            context.interactionNotAllowed = true
            let request: [String: Any] = [
                kSecClass as String: itemClass,
                kSecMatchLimit as String: kSecMatchLimitAll,
                kSecReturnRef as String: true,
                kSecUseAuthenticationContext as String: context
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(request as CFDictionary, &result)
            return (status, result as? [AnyObject] ?? [])
        }
        func fingerprint(_ certificate: SecCertificate) -> String {
            SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
                .map { String(format: "%02x", $0) }.joined()
        }
        let (certStatus, certs) = query(kSecClassCertificate)
        guard certStatus == errSecSuccess || certStatus == errSecItemNotFound else { return nil }
        let (identityStatus, identities) = query(kSecClassIdentity)
        let identityKnown = identityStatus == errSecSuccess || identityStatus == errSecItemNotFound
        var matched = Set<String>()
        for item in identities where CFGetTypeID(item) == SecIdentityGetTypeID() {
            let identity = item as! SecIdentity
            var certificate: SecCertificate?
            if SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate {
                matched.insert(fingerprint(certificate))
            }
        }
        var rows: [String: LocalDevelopmentCertificate] = [:]
        for item in certs where CFGetTypeID(item) == SecCertificateGetTypeID() {
            let certificate = item as! SecCertificate
            let name = SecCertificateCopySubjectSummary(certificate) as String? ?? ""
            guard name.hasPrefix("Apple Development:") || name.hasPrefix("iPhone Developer:") ||
                  name.hasPrefix("iOS Development:") || name.hasPrefix("Mac Developer:") else { continue }
            let id = fingerprint(certificate)
            let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1ValidityNotAfter] as CFArray, nil) as? [String: Any]
            let expiryProperty = values?[kSecOIDX509V1ValidityNotAfter as String] as? [String: Any]
            let value = expiryProperty?[kSecPropertyKeyValue as String]
            let expires = (value as? Date) ?? (value as? NSNumber).map { Date(timeIntervalSinceReferenceDate: $0.doubleValue) }
            rows[id] = .init(id: id, name: name, expires: expires,
                             keyAvailable: identityKnown ? matched.contains(id) : nil)
        }
        return rows.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

fileprivate struct PortalCertificateRow: Identifiable {
    let id: String
    let serial: String
    let name: String
    let expires: Date
    let keyAvailable: Bool

    static func parse(_ rows: [[String: Any]]) -> [Self]? {
        var seen = Set<String>()
        var result: [Self] = []
        for row in rows {
            guard Set(row.keys) == Set(["fingerprint", "serial", "name", "expires", "key_available"]),
                  let id = row["fingerprint"] as? String, id.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil,
                  seen.insert(id).inserted,
                  let serial = row["serial"] as? String, serial.range(of: #"^[A-F0-9]{1,128}$"#, options: .regularExpression) != nil,
                  let name = row["name"] as? String, !name.isEmpty, name.count <= 48,
                  let expiry = row["expires"] as? Double, expiry.isFinite, expiry >= 0, expiry <= 253402300799,
                  let key = row["key_available"] as? Bool else { return nil }
            result.append(.init(id: id, serial: serial, name: name, expires: Date(timeIntervalSince1970: expiry), keyAvailable: key))
        }
        return result
    }
}

fileprivate struct PortalCertificateSnapshot {
    let account: String
    let team: String
    let rows: [PortalCertificateRow]
}

private struct PortalCertificateManager: View {
    let snapshot: PortalCertificateSnapshot
    let importIdentity: () -> Void
    let exportIdentity: (PortalCertificateRow, URL) -> Void
    let revokeIdentity: (PortalCertificateRow) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let palette = RefractionPalette(dark: scheme == .dark)
        VStack(alignment: .leading, spacing: 16) {
            RefractionDialogHeader(title: "Manage Certificates", detail: "Apple Personal Team", symbol: "checkmark.shield")
            Text(DesktopLanguage.technical(snapshot.account) + " · " + DesktopLanguage.technical(snapshot.team)).font(.subheadline).foregroundStyle(palette.secondary)
            if snapshot.rows.isEmpty {
                desktopEmptyState(DesktopLanguage.copy("No eligible development certificates"), systemImage: "checkmark.shield",
                    description: Text(DesktopLanguage.copy("Apple did not return any active development certificates with verified inventory metadata.")))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(snapshot.rows) { row in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(row.name).font(.headline)
                                Text(DesktopLanguage.copy("SN ") + DesktopLanguage.technical(row.serial)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                Text(DesktopLanguage.copy("Expires {0}", arguments: [String(describing: row.expires.formatted(date: .abbreviated, time: .omitted))]))
                                    .foregroundStyle(row.expires <= Date() ? Color.orange : palette.secondary)
                                Label(row.keyAvailable ? DesktopLanguage.copy("Matching Zag Loader signing key found") : DesktopLanguage.copy("No matching Zag Loader key found"),
                                      systemImage: row.keyAvailable ? "checkmark.circle.fill" : "info.circle")
                                    .foregroundStyle(row.keyAvailable ? palette.live : palette.secondary)
                                if row.keyAvailable && row.expires > Date() {
                                    desktopIconButton(DesktopLanguage.copy("Export PKCS#12…"), systemImage: "square.and.arrow.up") {
                                        let panel = NSSavePanel()
                                        panel.allowedContentTypes = [UTType(filenameExtension: "p12") ?? .data]
                                        panel.nameFieldStringValue = "development-certificate.p12"
                                        guard panel.runModal() == .OK, let url = panel.url,
                                              !FileManager.default.fileExists(atPath: url.path) else { return }
                                        exportIdentity(row, url)
                                    }.font(.caption)
                                }
                                Button(DesktopLanguage.copy("Revoke Certificate…"), role: .destructive) {
                                    revokeIdentity(row)
                                }.font(.caption)
                            }
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: RefractionPalette.radius))
                        }
                    }
                }.frame(maxHeight: 320)
            }
            Text(DesktopLanguage.copy("Import or export a matching signing identity. Revocation requires separate confirmation and may invalidate apps on all devices."))
                .font(.caption).foregroundStyle(palette.secondary)
            HStack {
                Button(DesktopLanguage.copy("Import Certificate…")) { importIdentity() }.disabled(snapshot.rows.isEmpty)
                Spacer()
                Button(DesktopLanguage.copy("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 560)
        .background { palette.atmosphere.ignoresSafeArea() }
    }
}

private struct LocalCertificateManager: View {
    let openPortal: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var rows: [LocalDevelopmentCertificate]?
    @State private var loading = true
    @State private var request = UUID()

    private func refresh() {
        let id = UUID()
        request = id
        loading = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { LocalCertificateInventory.load() }.value
            guard request == id else { return }
            rows = result
            loading = false
        }
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        let palette = RefractionPalette(dark: scheme == .dark)
        VStack(alignment: .leading, spacing: 16) {
            RefractionDialogHeader(title: "Manage Certificates", detail: "Local macOS Keychain · Read-only", symbol: "checkmark.shield")
            Text(DesktopLanguage.copy("Development certificates visible to macOS. Apple portal certificates and Zag Loader’s separately stored signing keys are not included."))
                .font(.subheadline).foregroundStyle(palette.secondary).fixedSize(horizontal: false, vertical: true)
            if loading {
                ProgressView("Reading local certificates…").frame(maxWidth: .infinity, minHeight: 120)
            } else if let rows {
                if rows.isEmpty {
                    desktopEmptyState(DesktopLanguage.copy("No local development certificates"), systemImage: "checkmark.shield",
                                           description: Text(DesktopLanguage.copy("A signing identity stored privately by Zag Loader may still be available.")))
                        .frame(minHeight: 120)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(rows) { row in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(row.name).font(.system(size: 14, weight: .semibold)).textSelection(.enabled)
                                    if let expires = row.expires {
                                        Text(DesktopLanguage.copy("Expires {0}", arguments: [String(describing: expires.formatted(date: .abbreviated, time: .omitted))]))
                                            .foregroundStyle(expires <= Date() ? Color.orange : palette.secondary)
                                    } else {
                                        Text(DesktopLanguage.copy("Expiry unavailable")).foregroundStyle(palette.secondary)
                                    }
                                    Label(row.keyAvailable == true ? DesktopLanguage.copy("Matching local identity found") :
                                          row.keyAvailable == false ? "No matching local identity found" : "Identity status unavailable",
                                          systemImage: row.keyAvailable == true ? "checkmark.circle.fill" : "info.circle")
                                        .foregroundStyle(row.keyAvailable == true ? palette.live : palette.secondary)
                                    Text(DesktopLanguage.copy("SHA-256: ") + DesktopLanguage.technical(row.id)).font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(palette.tertiary).textSelection(.enabled)
                                }
                                .font(.caption)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(palette.elevated, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                                .overlay { RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous).strokeBorder(palette.border) }
                            }
                        }
                    }.frame(maxHeight: 300)
                }
            } else {
                Text(DesktopLanguage.copy("Keychain inventory unavailable. Check Keychain access and try again."))
                    .foregroundStyle(palette.secondary)
            }
            Text(DesktopLanguage.copy("A matching identity does not establish Apple portal validity. No certificate is issued, exported or revoked here."))
                .font(.caption).foregroundStyle(palette.secondary)
            HStack {
                Button(DesktopLanguage.copy("Refresh")) { refresh() }.disabled(loading)
                Button(DesktopLanguage.copy("Apple Personal Team…")) { openPortal() }
                Spacer()
                Button(DesktopLanguage.copy("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background { palette.atmosphere.ignoresSafeArea() }
        .task { refresh() }
    }
}

private struct InstallerDiagnosticsWindow: View {
    @ObservedObject var installer: InstallerController
    @State private var search = ""
    @State private var follow = true
    @State private var copied = false
    @State private var errorsOnly = false
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private var filtered: String {
        let source = errorsOnly ? installer.diagnosticErrors.joined(separator: "\n") : installer.log
        guard !search.isEmpty else { return source }
        return source.components(separatedBy: .newlines)
            .filter { $0.localizedCaseInsensitiveContains(search) }.joined(separator: "\n")
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "terminal").foregroundStyle(RefractionPalette(dark: scheme == .dark).accent)
                Text(DesktopLanguage.copy("Diagnostics")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Toggle(DesktopLanguage.copy("Follow latest"), isOn: $follow).toggleStyle(.checkbox)
            }
            Text(DesktopLanguage.copy("Local diagnostic output may contain device or account information. Only the safe summary is copied by the export action."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField(DesktopLanguage.copy("Search diagnostic output"), text: $search)
                    .focused($searchFocused)
                    .modifier(RefractionFieldChrome(focused: searchFocused))
                Picker(DesktopLanguage.copy("Severity"), selection: $errorsOnly) {
                    Text(DesktopLanguage.copy("All")).tag(false)
                    Text(DesktopLanguage.copy("Errors")).tag(true)
                }.pickerStyle(.segmented).frame(width: 150)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(filtered.isEmpty ? DesktopLanguage.copy("No matching diagnostic output.") : filtered)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        Color.clear.frame(height: 1).id("diagnostics-end")
                    }
                    .padding(12)
                }
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                .onChange(of: installer.log) { _ in
                    if follow && search.isEmpty { proxy.scrollTo("diagnostics-end", anchor: .bottom) }
                }
                .onChange(of: follow) { enabled in
                    if enabled && search.isEmpty { proxy.scrollTo("diagnostics-end", anchor: .bottom) }
                }
                .onAppear { if follow { proxy.scrollTo("diagnostics-end", anchor: .bottom) } }
            }
            HStack {
                Text(installer.busy ? DesktopLanguage.copy("Operation active") : DesktopLanguage.copy("Idle")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(copied ? DesktopLanguage.copy("Copied") : DesktopLanguage.copy("Copy safe diagnostic summary")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(installer.safeDiagnosticReport, forType: .string)
                    copied = true
                }
                .buttonStyle(RefractionQuietButtonStyle()).modifier(RefractionHandCursor())
                Button(DesktopLanguage.copy("Export Safe Summary…")) {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.plainText]
                    panel.nameFieldStringValue = "zLoader-diagnostics.txt"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do {
                        try installer.safeDiagnosticReport.write(to: url, atomically: true, encoding: .utf8)
                    } catch {
                        Task { @MainActor in
                            _ = await RefractionModal.ask(title: "Could not export diagnostic summary",
                                detail: "Choose a writable location and try again.", symbol: "exclamationmark.circle", cancel: nil)
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 600, minHeight: 380)
        .background { RefractionPalette(dark: scheme == .dark).atmosphere.ignoresSafeArea() }
        .onChange(of: installer.safeDiagnosticSummary) { _ in copied = false }
    }
}

// Artwork is a local preview from a user-selected IPA, not a remote lookup
// or a claim that the icon was fetched from the installed device. Cache
// entries are scoped to the exact device, installed bundle, version and build.
@MainActor
private enum DesktopImportedArtwork {
    private static let limit = 256 * 1024
    private static let countLimit = 64
    private static func directory() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("app.zagstore.zloader-imported-artwork-v1", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let values = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink == false else { return nil }
            return dir
        } catch { return nil }
    }
    private static func key(_ deviceID: String, _ bundle: String, _ version: String, _ build: String) -> String {
        SHA256.hash(data: Data([deviceID.lowercased(), bundle, version, build].joined(separator: "|").utf8))
            .map { String(format: "%02x", $0) }.joined() + ".png"
    }
    private static func valid(_ data: Data) -> Bool {
        guard (24...limit).contains(data.count) else { return false }
        let bytes = Array(data.prefix(24))
        guard Array(bytes.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10],
              Array(bytes[12..<16]) == [73, 72, 68, 82] else { return false }
        let width = bytes[16..<20].reduce(0) { ($0 << 8) | Int($1) }
        let height = bytes[20..<24].reduce(0) { ($0 << 8) | Int($1) }
        return (1...512).contains(width) && (1...512).contains(height)
    }
    static func store(_ encoded: String, deviceID: String, bundle: String, version: String, build: String) {
        guard bundle.hasPrefix("app.zloader.imported."), !deviceID.isEmpty,
              encoded.utf8.count <= 350_000, let data = Data(base64Encoded: encoded), valid(data),
              let dir = directory() else { return }
        let url = dir.appendingPathComponent(key(deviceID, bundle, version, build))
        do {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let entries = try FileManager.default.contentsOfDirectory(at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey])
                .compactMap { item -> (URL, Date)? in
                    guard item.lastPathComponent.range(of: #"^[a-f0-9]{64}\.png$"#, options: .regularExpression) != nil,
                          let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                          values.isRegularFile == true, values.isSymbolicLink == false else { return nil }
                    return (item, values.contentModificationDate ?? .distantPast)
                }.sorted { $0.1 > $1.1 }
            for entry in entries.dropFirst(countLimit) { try? FileManager.default.removeItem(at: entry.0) }
        } catch { /* Artwork must never affect installation success. */ }
    }
    static func image(deviceID: String, app: DesktopInstalledApp) -> NSImage? {
        guard app.id.hasPrefix("app.zloader.imported."), let dir = directory() else { return nil }
        let url = dir.appendingPathComponent(key(deviceID, app.id, app.version, app.build))
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, (24...limit).contains(size),
              let data = try? Data(contentsOf: url), valid(data) else { return nil }
        return NSImage(data: data)
    }
}

private struct DesktopInstalledApp: Identifiable, Sendable {
    let id: String
    let name: String
    let version: String
    let build: String
    let reportedSigningTeam: String?
    let matchingProfileExpiries: [Date]
    let reportedCodeHash: String?

    var renewalCandidate: Bool {
        id.range(of: #"^app\.zagstore\.ios\.[A-Z0-9]{10}$|^app\.zloader\.imported\.[a-f0-9]{32}\.[A-Z0-9]{10}$"#,
                 options: .regularExpression) != nil
    }
}

private struct DesktopRenewalResult: Decodable, Sendable, Identifiable {
    let bundle: String
    let status: String
    let reason: String
    var id: String { bundle }
}

private struct DesktopRenewalResponse: Decodable, Sendable {
    let udid: String
    let results: [DesktopRenewalResult]
}

private struct DesktopProfileEvidence {
    let team: String
    let applicationIdentifier: String
    let expiration: Date

    static func verified(_ cms: Data, deviceID: String) -> Self? {
        guard cms.count <= 512 * 1024,
              let payload = try? ZagCMSVerifier.verify(cms).get(),
              let plist = (try? PropertyListSerialization.propertyList(from: payload, format: nil)) as? [String: Any],
              let teams = plist["TeamIdentifier"] as? [String], teams.count == 1, let team = teams.first,
              team.utf8.count == 10, team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }),
              let entitlements = plist["Entitlements"] as? [String: Any],
              entitlements["com.apple.developer.team-identifier"] as? String == team,
              let application = entitlements["application-identifier"] as? String,
              application.hasPrefix(team + "."), !application.contains("*"),
              let devices = plist["ProvisionedDevices"] as? [String],
              devices.contains(where: { $0.lowercased() == deviceID }),
              let expiration = plist["ExpirationDate"] as? Date else { return nil }
        return .init(team: team, applicationIdentifier: application, expiration: expiration)
    }
}

private enum DeviceManagement {
    static func request(_ device: WiredDevice, _ arguments: [String], pairingValidation: Bool = false) -> Data? {
        guard !device.isAppleTV, (pairingValidation ? device.usb && ["validate-pairing", "import-pairing", "pair-device", "recover-pairing", "pairing-check"].contains(arguments.first ?? "") : device.trusted),
              let id = device.udid, device.usb || device.wifi,
              let helper = Bundle.main.resourceURL?.appendingPathComponent("DesktopEngine/helpers/zag-usb"),
              FileManager.default.isExecutableFile(atPath: helper.path) else { return nil }
        let process = Process()
        let output = Pipe()
        process.executableURL = helper
        process.arguments = ["--target", id, device.usb ? "usb" : "network"] + arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, data.count <= 2_000_000 else { return nil }
            return data
        } catch { return nil }
    }

    static func verifiedProfiles(_ device: WiredDevice) -> [DesktopProfileEvidence] {
        guard let data = request(device, ["device-profiles"]),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["udid"] as? String, id.lowercased() == device.stableID,
              let rows = object["profiles"] as? [String], rows.count <= 256 else { return [] }
        return rows.compactMap { encoded in
            guard let cms = Data(base64Encoded: encoded) else { return nil }
            return DesktopProfileEvidence.verified(cms, deviceID: device.stableID)
        }
    }

    static func apps(_ device: WiredDevice) -> [DesktopInstalledApp]? {
        guard let data = request(device, ["user-apps"]),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["udid"] as? String, id.lowercased() == device.stableID,
              let rows = object["apps"] as? [[String: Any]], rows.count <= 2000 else { return nil }
        let profiles = verifiedProfiles(device)
        var seen = Set<String>()
        var result: [DesktopInstalledApp] = []
        for row in rows {
            guard let bundle = row["bundle"] as? String, !bundle.isEmpty, bundle.count <= 255,
                  seen.insert(bundle).inserted,
                  let name = row["name"] as? String, name.count <= 128,
                  let version = row["version"] as? String, version.count <= 64,
                  let build = row["build"] as? String, build.count <= 64 else { return nil }
            let team = (row["reported_signing_team"] as? String).flatMap { value -> String? in
                guard value.utf8.count == 10, value.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else { return nil }
                return value
            }
            let expiries = team.map { owner in
                Array(Set(profiles.filter {
                    $0.team == owner && $0.applicationIdentifier == owner + "." + bundle
                }.map(\.expiration))).sorted()
            } ?? []
            result.append(.init(id: bundle, name: name.isEmpty ? bundle : name, version: version, build: build,
                                reportedSigningTeam: team, matchingProfileExpiries: expiries,
                                reportedCodeHash: (row["reported_cdhash"] as? String).flatMap { hash in
                                    hash.range(of: #"^[a-f0-9]{40}$"#, options: .regularExpression) != nil ? hash : nil
                                }))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func renew(_ device: WiredDevice, bundles: [String], dueHours: Int? = nil) -> DesktopRenewalResponse? {
        guard !fullUpdateTest, !device.isAppleTV, device.trusted, let id = device.udid, device.usb || device.wifi,
              Bundle.main.object(forInfoDictionaryKey: "ZagEngineBundled") as? Bool == true,
              Bundle.main.object(forInfoDictionaryKey: "ZagNativeInstallDevelopment") as? Bool == true,
              !bundles.isEmpty, bundles.count <= 256, Set(bundles).count == bundles.count,
              bundles.allSatisfy({ $0.range(of: #"^[A-Za-z0-9.-]{1,255}$"#, options: .regularExpression) != nil }),
              let root = Bundle.main.resourceURL?.appendingPathComponent("DesktopEngine") else { return nil }
        let python = root.appendingPathComponent("python/bin/python3")
        let script = root.appendingPathComponent("tools/zag-loader/renewal.py")
        let helpers = root.appendingPathComponent("helpers")
        guard FileManager.default.isExecutableFile(atPath: python.path),
              FileManager.default.fileExists(atPath: script.path) else { return nil }
        let process = Process()
        let output = Pipe()
        process.executableURL = python
        process.arguments = [script.path, "--helpers", helpers.path, "--udid", id,
                             "--transport", device.usb ? "usb" : "network", "--confirm", "RENEW-PROFILES"]
            + bundles.flatMap { ["--bundle", $0] }
            + (dueHours.map { ["--due-within-hours", String($0)] } ?? [])
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, data.count <= 2_000_000,
                  let response = try? JSONDecoder().decode(DesktopRenewalResponse.self, from: data),
                  response.udid.lowercased() == device.stableID,
                  response.results.count == bundles.count,
                  Set(response.results.map(\.bundle)) == Set(bundles),
                  response.results.allSatisfy({ ["renewed", "skipped", "unconfirmed"].contains($0.status) && $0.reason.count <= 300 })
            else { return nil }
            return response
        } catch { return nil }
    }

    static func expiryInventory(_ device: WiredDevice, includeOwner: Bool = false) -> DesktopExpiryResponse? {
        guard !fullUpdateTest, !device.isAppleTV, device.trusted, let id = device.udid, device.usb || device.wifi,
              Bundle.main.object(forInfoDictionaryKey: "ZagEngineBundled") as? Bool == true,
              Bundle.main.object(forInfoDictionaryKey: "ZagNativeInstallDevelopment") as? Bool == true,
              let root = Bundle.main.resourceURL?.appendingPathComponent("DesktopEngine") else { return nil }
        let python = root.appendingPathComponent("python/bin/python3")
        let script = root.appendingPathComponent("tools/zag-loader/renewal.py")
        guard FileManager.default.isExecutableFile(atPath: python.path),
              FileManager.default.fileExists(atPath: script.path) else { return nil }
        let arguments = [script.path, "--helpers", root.appendingPathComponent("helpers").path,
                         "--udid", id, "--transport", device.usb ? "usb" : "network", "--inspect"]
            + (includeOwner ? ["--include-owner"] : [])
        // Read-only inspection must not retain the operation lock indefinitely.
        guard let data = DesktopReadCommand.run(python, arguments, timeout: 120, maxBytes: 2_000_000),
              let response = try? JSONDecoder().decode(DesktopExpiryResponse.self, from: data),
              response.udid.lowercased() == device.stableID,
              response.apps.count <= 256,
              Set(response.apps.map(\.bundle)).count == response.apps.count else { return nil }
        return response
    }

    static func validatePairing(_ device: WiredDevice, from url: URL) -> Bool {
        guard device.usb,
              let data = request(device, ["validate-pairing", url.path, "VALIDATE-PAIRING"], pairingValidation: true),
              let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = result["udid"] as? String, id.lowercased() == device.stableID else { return false }
        return result["validated"] as? Bool == true
    }

    /// Outcome of a Mac trust change, already phrased for the user. The helper
    /// journals the previous record and restores it if the new one is not confirmed.
    static func managePairing(_ device: WiredDevice, source: URL?) -> String {
        let arguments = source.map { ["import-pairing", $0.path, "IMPORT-PAIRING"] }
            ?? ["pair-device", UUID().uuidString, "PAIR-DEVICE"]
        let result = pairingResult(device, arguments)
        return pairingMessage(result?.status, recovered: result?.recovered, reason: result?.reason)
    }

    /// Resolves an interrupted Mac trust change for this device, if one is journalled.
    static func recoverPairing(_ device: WiredDevice) -> String? {
        guard let status = pairingResult(device, ["recover-pairing", "RECOVER-PAIRING"])?.status,
              status != "none" else { return nil }
        return pairingMessage(nil, recovered: status)
    }

    private static func pairingResult(_ device: WiredDevice, _ arguments: [String]) -> (status: String, recovered: String?, reason: String?)? {
        guard let data = request(device, arguments, pairingValidation: true),
              let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = result["udid"] as? String, id.lowercased() == device.stableID,
              let status = result["status"] as? String else { return nil }
        return (status, result["recovered"] as? String, result["reason"] as? String)
    }

    /// Read-only: whether Pair Device would replace anything ("already_trusted",
    /// "replacement_required", "unavailable" or "recovery_pending").
    static func pairingCheck(_ device: WiredDevice) -> String? {
        pairingResult(device, ["pairing-check", "CHECK-PAIRING"])?.status
    }

    /// Each sentence is localised on its own so combined outcomes stay translated.
    static func pairingMessage(_ status: String?, recovered: String?, reason: String? = nil) -> String {
        let earlier: String? = switch recovered {
        case "committed": "An interrupted pairing change was verified and completed."
        case "externally_replaced": "The Mac trust record changed outside Zag Loader. Verify device trust before continuing."
        case "recovered_incomplete": "Device trust was recovered, but the pairing is incomplete. Unlock the device and pair again. Existing pairing files may no longer work."
        case "rolled_back": "The previous Mac trust record was restored and the device accepts it."
        case "previous_untrusted": "The previous Mac trust record was restored, but the device does not accept it. Pair the device again."
        case "not_confirmed": "There was no previous Mac trust record to restore. Pair the device again."
        case "not_paired": "An interrupted pairing was not accepted by the device. The Mac trust record is unchanged."
        case "recovery_pending" where status == nil: "A pairing change is unresolved. Unlock the device and keep it connected by USB, then try again."
        default: nil
        }
        let unconfirmed = "The imported pairing could not be confirmed."
        let outcome: [String] = switch status {
        case nil: []
        case "trusted": ["Pairing saved and verified."]
        case "already_trusted": ["Existing device trust verified. No replacement was needed."]
        case "unavailable": ["The device is locked, disconnected or busy, so its trust could not be checked. Nothing was changed."]
        case "candidate_rejected" where reason == "device-locked": ["Unlock the device and keep it unlocked while pairing. Nothing was changed."]
        case "candidate_rejected" where reason == "trust-pending": ["Trust was not confirmed on the device. Nothing was changed."]
        case "candidate_rejected" where reason == "device-unavailable": ["The device is locked, disconnected or busy, so its trust could not be checked. Nothing was changed."]
        case "candidate_rejected": ["The device did not accept the new pairing. Nothing was changed."]
        case "rolled_back": [unconfirmed, "The previous Mac trust record was restored and the device accepts it."]
        case "previous_untrusted": [unconfirmed, "The previous Mac trust record was restored, but the device does not accept it. Pair the device again."]
        case "not_confirmed": [unconfirmed, "There was no previous Mac trust record to restore. Pair the device again."]
        case "recovery_pending": ["A pairing change is unresolved. Unlock the device and keep it connected by USB, then try again."]
        case "busy": ["Another pairing operation is in progress for this device."]
        case "externally_replaced": ["The Mac trust record changed outside Zag Loader. Verify device trust before continuing."]
        case "recovered_incomplete", "incomplete": ["Device trust was recovered, but the pairing is incomplete. Unlock the device and pair again. Existing pairing files may no longer work."]
        case "not_paired": ["The device did not accept the new pairing. Verify device trust before retrying."]
        default: ["Pairing could not be confirmed. Check device trust before retrying."]
        }
        let parts = ([earlier].compactMap { $0 } + outcome).map { DesktopLanguage.copy($0) }
        return parts.isEmpty ? DesktopLanguage.copy("Pairing could not be confirmed. Check device trust before retrying.") : parts.joined(separator: " ")
    }

    static func prepareZagStorePairing(
        _ device: WiredDevice,
        to url: URL
    ) -> Bool {
        guard device.usb,
              device.trusted,
              device.requiresLegacyPairing,
              !FileManager.default.fileExists(atPath: url.path),
              url.pathExtension == "mobiledevicepairing",
              let data = request(
                device,
                [
                    "prepare-zag-pairing",
                    url.path,
                    UUID().uuidString.uppercased(),
                    UUID().uuidString.uppercased(),
                    "CREATE-DEDICATED-ZAG-PAIRING"
                ]
              ),
              let result = try? JSONSerialization.jsonObject(
                with: data
              ) as? [String: Any],
              result["prepared"] as? Bool == true,
              let attributes = try? FileManager.default
                .attributesOfItem(atPath: url.path),
              let permissions = attributes[.posixPermissions] as? NSNumber,
              permissions.intValue & 0o077 == 0,
              let size = attributes[.size] as? NSNumber,
              size.intValue > 0,
              size.intValue <= 32768
        else {
            return false
        }

        return true
    }

    static func exportPairing(_ device: WiredDevice, to url: URL) -> Bool {
        guard let data = request(device, ["export-pairing", url.path, "EXPORT-PAIRING"]),
              let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return result["exported"] as? Bool == true
    }
}

private struct DesktopInstalledAppsView: View {
    let device: WiredDevice
    @ObservedObject var installer: InstallerController
    @ObservedObject var updates: InstallerUpdates
    @Environment(\.dismiss) private var dismiss
    @State private var apps: [DesktopInstalledApp]?
    @State private var artwork: [String: NSImage] = [:]
    @State private var loading = true
    @State private var renewing = false
    @State private var search = ""
    @State private var results: [String: DesktopRenewalResult] = [:]
    @State private var expiryEvidence: [String: DesktopExpiryApp] = [:]
    @State private var expiryAvailable = false
    @State private var summary: String?
    private var renewalAvailable: Bool {
        !fullUpdateTest && Bundle.main.object(forInfoDictionaryKey: "ZagNativeInstallDevelopment") as? Bool == true
    }
    private var candidates: [String] {
        (apps ?? []).filter { $0.renewalCandidate && expiryEvidence[$0.id]?.verified == true && expiryEvidence[$0.id]?.can_refresh == true }.map(\.id)
    }
    private var blocked: Bool {
        loading || renewing || installer.busy || installer.externalDeviceOperation || updates.blocksInstallerOperation
    }
    @MainActor private func renew(_ bundles: [String]) async {
        guard renewalAvailable, !blocked, !bundles.isEmpty, bundles.count <= 256 else { return }
        guard await RefractionModal.ask(title: bundles.count == 1 ? "Refresh this app?" : DesktopLanguage.copy("Refresh {0} apps?", arguments: [String(describing: bundles.count)]),
            detail: "Only apps with a verified original signing receipt and matching installed code identity can be refreshed. Missing or expired Apple ID sessions will be skipped. No app will be reinstalled.",
            symbol: "arrow.clockwise", primary: "Refresh").choice == 0, !blocked,
              bundles.allSatisfy({ candidates.contains($0) }) else { return }
        renewing = true
        installer.externalDeviceOperation = true
        installer.busy = true
        updates.setInstallerBusy(true)
        summary = nil
        results = [:]
        Task {
            let response = await Task.detached(priority: .userInitiated) {
                DeviceManagement.renew(device, bundles: bundles)
            }.value
            if let response {
                results = Dictionary(uniqueKeysWithValues: response.results.map { ($0.bundle, $0) })
                let renewed = response.results.filter { $0.status == "renewed" }.count
                let skipped = response.results.filter { $0.status == "skipped" }.count
                let unconfirmed = response.results.count - renewed - skipped
                summary = DesktopLanguage.copy("{0} refreshed · {1} skipped · {2} unconfirmed", arguments: [String(describing: renewed), String(describing: skipped), String(describing: unconfirmed)])
                DesktopActivityLog.record(title: bundles.count == 1 ? "Refresh app" : "Refresh All", detail: summary ?? "")
            } else {
                summary = "Refresh not confirmed. Check the connection and current profiles before retrying."
                DesktopActivityLog.record(title: "Refresh", detail: "Unconfirmed")
            }
            await readInventory()
            renewing = false
            installer.externalDeviceOperation = false
            installer.busy = false
            updates.setInstallerBusy(false)
        }
    }
    private var filtered: [DesktopInstalledApp] {
        (apps ?? []).filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search) }
    }
    @MainActor private func readInventory() async {
        let includeEvidence = renewalAvailable
        let snapshot = await Task.detached(priority: .userInitiated) {
            let rows = DeviceManagement.apps(device)
            let evidence = rows != nil && includeEvidence ? DeviceManagement.expiryInventory(device, includeOwner: true) : nil
            return (rows, evidence)
        }.value
        var icons: [String: NSImage] = [:]
        for app in (snapshot.0 ?? []).filter({ $0.id.hasPrefix("app.zloader.imported.") }).prefix(64) {
            if let image = DesktopImportedArtwork.image(deviceID: device.stableID, app: app) {
                icons[app.id] = image
            }
        }
        artwork = icons
        apps = snapshot.0
        expiryAvailable = snapshot.1 != nil
        expiryEvidence = Dictionary(uniqueKeysWithValues: (snapshot.1?.apps ?? []).map { ($0.bundle, $0) })
    }

    @MainActor private func reload() {
        guard !renewing, !installer.busy, !installer.externalDeviceOperation, !updates.blocksInstallerOperation else {
            loading = false
            return
        }
        loading = true
        installer.externalDeviceOperation = true
        installer.busy = true
        updates.setInstallerBusy(true)
        Task {
            defer {
                loading = false
                installer.externalDeviceOperation = false
                installer.busy = false
                updates.setInstallerBusy(false)
            }
            await readInventory()
        }
    }

    private func expiryCaption(_ expiry: Date) -> some View {
        let days = expiry.timeIntervalSinceNow / 86400
        let color: Color = days <= 2 ? .red : days <= 4 ? .orange : .secondary
        return Text(DesktopLanguage.copy("Verified expiry: ") + DesktopLanguage.technical(expiry.formatted(date: .abbreviated, time: .shortened)))
            .font(.caption2).foregroundStyle(color)
    }

    @FocusState private var searchFocused: Bool

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        VStack(alignment: .leading, spacing: 14) {
            RefractionDialogHeader(title: "Installed Apps", detail: device.title + " · User apps", symbol: "square.grid.2x2")
            TextField(DesktopLanguage.copy("Search apps"), text: $search)
                .focused($searchFocused)
                .modifier(RefractionFieldChrome(focused: searchFocused))
            if renewing {
                ProgressView("Refreshing provisioning profiles…").frame(maxWidth: .infinity)
            }
            if let summary {
                Text(verbatim: DesktopLanguage.copy(summary)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            if loading {
                ProgressView("Reading device inventory…").frame(maxWidth: .infinity, minHeight: 140)
            } else if apps == nil {
                Text(DesktopLanguage.copy("Could not read the device inventory. Unlock the device and check the connection.")).foregroundStyle(.secondary)
            } else if filtered.isEmpty {
                desktopEmptyState(DesktopLanguage.copy("No matching apps"), systemImage: "square.grid.2x2")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(filtered) { app in
                            HStack {
                                if let image = artwork[app.id] {
                                    Image(nsImage: image).resizable().scaledToFit()
                                        .frame(width: 36, height: 36)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .help(Text(verbatim: DesktopLanguage.copy("Cached artwork from the selected IPA")))
                                } else {
                                    Image(systemName: "app.fill").font(.title2).foregroundStyle(ZagPalette.blue)
                                        .frame(width: 36, height: 36)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(app.name).font(.headline)
                                    Text(DesktopLanguage.technical(app.id)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                    if let evidence = expiryEvidence[app.id], evidence.verified {
                                        if let owner = evidence.owner, !owner.isEmpty {
                                            Text(DesktopLanguage.copy("Original Apple ID: ") + DesktopLanguage.technical(owner))
                                                .font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                                        }
                                        if let team = app.reportedSigningTeam {
                                            Text(DesktopLanguage.copy("Verified team: ") + DesktopLanguage.technical(team)).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                                        }
                                        if let expiry = evidence.expiry { expiryCaption(expiry) }
                                        Text(evidence.can_refresh ? DesktopLanguage.copy("Ready for profile refresh") : DesktopLanguage.copy("Refresh unavailable · Check original account and certificate"))
                                            .font(.caption2).foregroundStyle(evidence.can_refresh ? Color.green : Color.secondary)
                                    } else if let team = app.reportedSigningTeam {
                                        Text(DesktopLanguage.copy("Reported team: {0}", arguments: [String(describing: team)])).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                                        if app.matchingProfileExpiries.count == 1, let expiry = app.matchingProfileExpiries.first {
                                            Text(DesktopLanguage.copy("Matching profile expires {0}", arguments: [String(describing: expiry.formatted(date: .abbreviated, time: .shortened))]))
                                                .font(.caption2).foregroundStyle(.secondary)
                                        } else if app.matchingProfileExpiries.count > 1 {
                                            Text(DesktopLanguage.copy("Multiple matching profile expiry dates")).font(.caption2).foregroundStyle(.secondary)
                                        } else {
                                            Text(DesktopLanguage.copy("Matching profile expiry unavailable")).font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    if renewalAvailable && app.renewalCandidate && expiryEvidence[app.id]?.verified != true {
                                        Text(expiryAvailable ? DesktopLanguage.copy("Signing ownership not verified") : DesktopLanguage.copy("Verified inventory unavailable"))
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                    if let result = results[app.id] {
                                        Text(verbatim: DesktopLanguage.engineMessage(result.reason)).font(.caption2)
                                            .foregroundStyle(result.status == "renewed" ? Color.green : Color.secondary)
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 5) {
                                    Text(DesktopLanguage.technical([app.version, app.build.isEmpty ? "" : "(\(app.build))"].filter { !$0.isEmpty }.joined(separator: " ")))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    if renewalAvailable && app.renewalCandidate {
                                        Button(DesktopLanguage.copy("Refresh")) { Task { await renew([app.id]) } }
                                            .buttonStyle(RefractionQuietButtonStyle())
                                            .modifier(RefractionHandCursor())
                                            .disabled(blocked || !candidates.contains(app.id))
                                            .help(candidates.contains(app.id) ? DesktopLanguage.copy("Refresh profiles using the verified original signing identity.") : DesktopLanguage.copy("Refresh requires verified ownership and an available original account and certificate."))
                                    }
                                }
                            }
                            .padding(10)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: RefractionPalette.radius))
                        }
                    }
                }.frame(height: 330)
            }
            Text(DesktopLanguage.copy("Verified expiry includes the original certificate and every retained component. Reported profile dates are informational. Refresh All includes only currently verified, eligible apps."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(DesktopLanguage.copy("Reload")) { reload() }
                    .buttonStyle(RefractionQuietButtonStyle()).modifier(RefractionHandCursor()).disabled(blocked)
                if renewalAvailable {
                    Button(DesktopLanguage.copy("Refresh All")) { Task { await renew(candidates) } }
                        .buttonStyle(RefractionQuietButtonStyle()).modifier(RefractionHandCursor())
                        .disabled(blocked || candidates.isEmpty || candidates.count > 256)
                }
                Spacer()
                RefractionCancelLink(title: "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(renewing || loading)
            }
        }.modifier(RefractionDialogChrome(width: 620))
        .interactiveDismissDisabled(renewing || loading)
        .task { reload() }
    }
}

// BEGIN DESKTOP DEVICE COMMAND REGISTRY
private enum DesktopDeviceCommand: String, CaseIterable, Identifiable {
    case information, installedApps, appleID, appIDs, pairing, certificates
    var id: String { rawValue }
    var title: String {
        switch self {
        case .information: return "Device Information"
        case .installedApps: return "Installed Apps…"
        case .appleID: return "Apple ID"
        case .appIDs: return "Manage App IDs"
        case .pairing: return "Manage Pairing File…"
        case .certificates: return "Manage Certificates…"
        }
    }
    var symbol: String {
        switch self {
        case .information: return "info.circle"
        case .installedApps: return "square.grid.2x2"
        case .appleID: return "plus.circle"
        case .appIDs: return "list.bullet.rectangle"
        case .pairing: return "link"
        case .certificates: return "checkmark.shield"
        }
    }
    // Match iLoader's established management shortcuts on macOS.
    // Commands without an upstream equivalent remain menu-accessible.
    var key: Character? {
        switch self {
        case .information, .installedApps, .appleID: return nil
        case .appIDs: return "a"
        case .pairing: return "p"
        case .certificates: return "c"
        }
    }
    var modifiers: EventModifiers {
        switch self {
        case .appIDs, .certificates: return [.command, .shift]
        default: return .command
        }
    }
    var shortcut: KeyboardShortcut? {
        key.map { KeyboardShortcut(KeyEquivalent($0), modifiers: modifiers) }
    }
    var hint: String? {
        key.map { (modifiers.contains(.shift) ? "⌘⇧" : "⌘") + String($0).uppercased() }
    }
}
// END DESKTOP DEVICE COMMAND REGISTRY

private struct DesktopDeviceCommandContext {
    let enabled: (DesktopDeviceCommand) -> Bool
    let perform: (DesktopDeviceCommand) -> Void
}

private struct DesktopDeviceCommandKey: FocusedValueKey {
    typealias Value = DesktopDeviceCommandContext
}

private extension FocusedValues {
    var zagDeviceCommands: DesktopDeviceCommandContext? {
        get { self[DesktopDeviceCommandKey.self] }
        set { self[DesktopDeviceCommandKey.self] = newValue }
    }
}

private struct DesktopDeviceCommands: Commands {
    @AppStorage(DesktopLanguage.preferenceKey) private var language = DesktopLanguage.en.rawValue
    @FocusedValue(\.zagDeviceCommands) private var context

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some Commands {
        let _ = translationLanguagePreference
        let _ = translationRevision
        CommandMenu(DesktopLanguage.localized("Device", locale: DesktopLanguage.locale(for: language))) {
            ForEach(DesktopDeviceCommand.allCases) { command in
                Button(DesktopLanguage.localized(command.title, locale: DesktopLanguage.locale(for: language))) { context?.perform(command) }
                    .keyboardShortcut(command.shortcut)
                    .disabled(context?.enabled(command) != true)
            }
        }
    }
}

private struct InstallerView: View {
    @ObservedObject var updates: InstallerUpdates
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var dark: Bool { colorScheme == .dark }
    private var completed: Bool { !installer.busy && !installer.installedBundle.isEmpty }
    private var successfulSetup: Bool { completed && (installer.identityImported || installer.importedInstallation) }
    private var actionTitle: String {
        if completed { return "Done" }
        if device.isAppleTV {
            if inspectingIPA { return "Reading IPA…" }
            if let importedApplication { return "Install \(importedApplication.name)" }
            return "Import a tvOS IPA"
        }
        if inspectingIPA { return "Reading IPA…" }
        if localCandidateSHA != nil { return "Install Local Zag Store" }
        if let importedApplication { return "Install \(importedCustomization.name.isEmpty ? importedApplication.name : importedCustomization.name)" }
        if importedIPA != nil { return "Install IPA" }
        return upgrade ? "Upgrade Zag Store" : "Install Zag Store"
    }
    // Bundle capabilities are immutable for this process. Avoid repeated
    // localized bundle resource resolution during SwiftUI body evaluation.
    private static let engineBundled = Bundle.main.object(forInfoDictionaryKey: "ZagEngineBundled") as? Bool == true
    private static let nativeInstallEnabled = Bundle.main.object(forInfoDictionaryKey: "ZagNativeInstallDevelopment") as? Bool == true
    private static let pairingHandoffEnabled = Bundle.main.object(forInfoDictionaryKey: "ZagPairingHandoffDevelopment") as? Bool == true
    private var nativeDevelopment: Bool { Self.engineBundled && Self.nativeInstallEnabled }
    private var localCandidateEnabled: Bool {
        nativeDevelopment &&
        Bundle.main.object(forInfoDictionaryKey: "ZagLocalCandidateDevelopment") as? Bool == true
    }
    private var nativeUSBPreview: Bool { Self.engineBundled && !Self.nativeInstallEnabled }
    // Readiness is derived from existing verified state. No additional polling,
    // credential queries, or view-body side effects.
    private static func osVersionPrecedes(_ actual: String, _ minimum: String) -> Bool {
        let a = actual.split(separator: ".").compactMap { Int($0) }
        let b = minimum.split(separator: ".").compactMap { Int($0) }
        guard a.count == actual.split(separator: ".").count,
              b.count == minimum.split(separator: ".").count else { return false }
        for index in 0..<max(a.count, b.count) {
            let lhs = index < a.count ? a[index] : 0
            let rhs = index < b.count ? b[index] : 0
            if lhs != rhs { return lhs < rhs }
        }
        return false
    }
    // The pill and its explanation share exactly the same eligibility state.
    private var tvInstallBlocker: String? {
        guard device.isAppleTV else { return "Select an Apple TV." }
        guard !discoveryFailed, device.ready, device.trusted, device.udid != nil,
              device.tvRecordID != nil, device.systemVersion != nil else {
            return "The Apple TV connection is not verified. Refresh devices."
        }
        guard nativeDevelopment,
              Bundle.main.object(forInfoDictionaryKey: "ZagTVOSDevelopment") as? Bool == true else {
            return "This build does not have native tvOS installation enabled."
        }
        guard !updates.updateSessionActive, !installer.externalDeviceOperation else {
            return "Another operation is in progress."
        }
        guard !inspectingIPA else { return "Reading application metadata…" }
        guard importedIPA != nil else { return "Import a tvOS IPA to continue." }
        guard importedApplication != nil else { return "Unable to read the IPA. Choose another application package." }
        guard localCandidateSHA == nil else { return "Zag Store for iOS cannot be installed on Apple TV." }
        return importedCompatibilityIssue
    }
    private var tvInstallReady: Bool { tvInstallBlocker == nil }
    private var importedCompatibilityIssue: String? {
        guard let app = importedApplication else { return nil }
        if device.isAppleTV {
            guard app.platforms == ["AppleTVOS"], app.deviceFamilies == [3] else {
                return "Apple TV requires a genuine tvOS application. iOS and iPadOS IPAs are not compatible."
            }
            if localCandidateSHA != nil { return "Zag Store for iOS cannot be installed on Apple TV." }
            if (app.unreadableExtensions ?? 0) > 0 {
                return "This tvOS IPA contains invalid extension metadata. Choose a valid IPA."
            }
            if !(app.extensions ?? []).isEmpty &&
                Bundle.main.object(forInfoDictionaryKey: "ZagTVOSAppExtensions") as? Bool != true {
                return "This build does not support tvOS application extensions."
            }
            if let minimum = app.minimumOS, let actual = device.systemVersion,
               Self.osVersionPrecedes(actual, minimum) {
                return "This application requires tvOS \(minimum) or later."
            }
            return nil
        }
        if let platforms = app.platforms, !platforms.isEmpty, platforms != ["iPhoneOS"] {
            return "This IPA targets a different Apple platform. This build installs iOS and iPadOS applications only."
        }
        if let families = app.deviceFamilies, !families.isEmpty, !families.contains(1), !families.contains(2) {
            return "This IPA is not an iPhone or iPad application."
        }
        if let minimum = app.minimumOS, let actual = device.systemVersion,
           minimum.range(of: #"^[0-9]+(?:\.[0-9]+){0,3}$"#, options: .regularExpression) != nil,
           actual.range(of: #"^[0-9]+(?:\.[0-9]+){0,3}$"#, options: .regularExpression) != nil,
           Self.osVersionPrecedes(actual, minimum) {
            return "This IPA requires OS \(minimum) or later. The selected device runs \(actual)."
        }
        if let model = device.modelIdentifier, let families = app.deviceFamilies, !families.isEmpty {
            if model.hasPrefix("iPhone") && !families.contains(1) {
                return "This IPA does not declare iPhone support. Select a compatible device."
            }
            if model.hasPrefix("iPad") && !families.contains(2) {
                return "This IPA does not declare iPad support. Select a compatible device."
            }
        }
        return nil
    }
    private var readinessIssue: (title: String, detail: String)? {
        if discoveryFailed { return ("Discovery unavailable", "Check the connection and use Refresh devices.") }
        if discoveringDevices && devices.isEmpty { return nil }
        if device.udid == nil {
            return ("Select a device", devices.isEmpty ? "Connect an iPhone, iPad or paired Apple TV." : "Select the device you want to install on.")
        }
        if device.isAppleTV {
            if inspectingIPA { return nil }
            if let issue = tvInstallBlocker { return ("Apple TV installation", issue) }
            return nil
        }
        if !device.trusted { return ("Trust required", "Unlock the device and approve Trust. Connect by USB if pairing is needed.") }
        if device.developerModeRequired { return ("Developer Mode required", "Enable Developer Mode on the device and refresh its connection.") }
        if !device.ready { return ("Device not ready", "Check Device Information and verify installation compatibility.") }
        if nativeUSBPreview { return ("Installation unavailable", "This build supports device discovery only.") }
        if localCandidateSHA != nil && !device.usb {
            return ("USB connection required", "Connect the selected device using USB to install a local Zag Store build.")
        }
        if let issue = importedCompatibilityIssue { return ("Incompatible IPA", issue) }
        if importedIPA != nil && !inspectingIPA {
            if importedApplication == nil { return ("IPA unavailable", "Import a valid application package.") }
            if (importedApplication?.unreadableExtensions ?? 0) > 0 { return ("Invalid extension metadata", "Choose a valid IPA before signing.") }
            if localCandidateSHA == nil && !importedCustomization.valid { return ("Review IPA options", "Correct the custom name, version, build or instance identifier.") }
        }
        return nil
    }
    private var surface: Color { ZagPalette.rgb(dark ? 0x141e33 : 0xffffff) }
    private var accountPanelSurface: Color { ZagPalette.rgb(dark ? 0x111a2c : 0xf5f7fb) }
    private var selectionTileSurface: Color { ZagPalette.rgb(dark ? 0x1c2940 : 0xffffff) }
    private var border: Color { ZagPalette.rgb(dark ? 0x29374e : 0xdcdcde) }
    private var muted: Color { dark ? ZagPalette.rgb(0xa6b5d2) : Color.secondary }
    private var success: Color { ZagPalette.rgb(dark ? 0x5eead4 : 0x087f75) }
    private var attention: Color { ZagPalette.rgb(dark ? 0xf0b85c : 0x946000) }
    private var atmosphere: some View {
        ZStack {
            ZagPalette.rgb(dark ? 0x0a1020 : 0xf7f9fd)
            RadialGradient(colors: [ZagPalette.blue.opacity(dark ? 0.18 : 0.09), .clear], center: .topLeading, startRadius: 0, endRadius: 390)
            RadialGradient(colors: [ZagPalette.magenta.opacity(dark ? 0.12 : 0.06), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 350)
        }
    }
    @Environment(\.colorScheme) private var colorScheme
    @State private var devices: [WiredDevice] = []
    @State private var selectedDeviceID: String?
    @AppStorage("zLoader.preferredDeviceHash") private var preferredDeviceHash = ""
    private func devicePreferenceHash(_ id: String) -> String {
        SHA256.hash(data: Data(id.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
    }
    @State private var discoveryFailed = false
    @State private var discoveringDevices = false
    @State private var menuDeviceID: String?
    @State private var developerModePreparation: String?
    @State private var developerModePreparationDevice: String?

    @MainActor private func prepareDeveloperMode(_ item: WiredDevice) {
        guard !fullUpdateTest, !discoveryFailed, !discoveringDevices, !installer.busy,
              !installer.externalDeviceOperation, !updates.blocksInstallerOperation,
              item.trusted, item.usb, !item.isAppleTV,
              (item.modelIdentifier?.hasPrefix("iPhone") == true || item.modelIdentifier?.hasPrefix("iPad") == true),
              let id = item.udid,
              devices.contains(where: { $0.stableID == item.stableID && $0.trusted && $0.usb }),
              let helper = Bundle.main.resourceURL?.appendingPathComponent("DesktopEngine/helpers/zag-usb"),
              FileManager.default.isExecutableFile(atPath: helper.path) else { return }
        installer.externalDeviceOperation = true
        developerModePreparation = nil
        developerModePreparationDevice = item.stableID
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                guard let data = DesktopReadCommand.run(helper, ["--target", id, "usb", "reveal-developer-mode"],
                                                        timeout: 15, maxBytes: 4096),
                      let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let returned = report["udid"] as? String, returned.lowercased() == id.lowercased()
                      else { return "" }
                return report["result"] as? String ?? ""
            }.value
            installer.externalDeviceOperation = false
            switch result {
            case "already_enabled":
                developerModePreparation = "Developer Mode is already enabled. Refreshing the connection."
            case "reveal_requested":
                developerModePreparation = "Request sent. Open Settings → Privacy & Security → Developer Mode on your device. Enable it, restart and confirm on the device."
            default:
                developerModePreparation = "Could not prepare Developer Mode. Unlock and reconnect the device using USB, then try again."
            }
            await refreshDevices()
        }
    }

    @MainActor private func forgetAppleTV(_ item: WiredDevice) {
        guard !fullUpdateTest, !installer.busy, !installer.externalDeviceOperation,
              !updates.blocksInstallerOperation, appleTVPairingDialog == nil, let helper = DesktopTVPairingUI.helper,
              let record = item.tvRecordID, devices.contains(where: { $0.tvRecordID == record }),
              record.range(of: #"^[a-f0-9]{16}$"#, options: .regularExpression) != nil else { return }
        let flow = DesktopTVFlowModel(forgetting: true, deviceTitle: item.title)
        installer.externalDeviceOperation = true
        appleTVPairingDialog = flow
        Task {
            guard await flow.ask(.forget, next: .forgetting) else {
                installer.externalDeviceOperation = false
                appleTVPairingDialog = nil
                return
            }
            // refreshDevices already discards its results while an external
            // operation is active and clears discoveringDevices on exit.
            for _ in 0..<300 {
                if !discoveringDevices || Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard !fullUpdateTest, !discoveringDevices, !Task.isCancelled, !installer.busy,
                  !updates.blocksInstallerOperation,
                  devices.contains(where: { $0.tvRecordID == record }) else {
                installer.externalDeviceOperation = false
                flow.finish("Device discovery has not settled or the device state changed. Refresh and try again. No pairing was removed.", success: false)
                return
            }
            let ok = await Task.detached(priority: .userInitiated) {
                guard let data = DesktopReadCommand.run(helper, ["forget", "--device", record], timeout: 12, maxBytes: 32768),
                      let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
                return report["schema"] as? String == "zag-tvos-diagnostics/1" &&
                    report["operation"] as? String == "forget" && report["ok"] as? Bool == true &&
                    report["forgotten_record"] as? String == record
            }.value
            if ok {
                devices.removeAll { $0.tvRecordID == record }
                if device.tvRecordID == record {
                    preferredDeviceHash = ""
                    selectedDeviceID = nil
                    device = WiredDevice(title: "No device selected", detail: "", ready: false)
                }
            }
            installer.externalDeviceOperation = false
            flow.finish(ok ? "Apple TV pairing forgotten on this Mac." : "Could not confirm that the saved pairing was removed. Refresh devices before retrying.", success: ok)
            await refreshDevices()
        }
    }

    @MainActor private func beginAppleTVPairing() {
        guard !fullUpdateTest, !discoveringDevices, !installer.busy, !installer.externalDeviceOperation,
              !updates.blocksInstallerOperation, appleTVPairingDialog == nil,
              let helper = DesktopTVPairingUI.helper else { return }
        let flow = DesktopTVFlowModel()
        installer.externalDeviceOperation = true
        appleTVPairingDialog = flow
        Task {
            guard await flow.ask(.instructions, next: .discovering) else {
                installer.externalDeviceOperation = false
                appleTVPairingDialog = nil
                return
            }
            let candidates = await Task.detached(priority: .userInitiated) { DesktopTVPairingUI.candidates(helper) }.value
            guard !candidates.isEmpty else {
                installer.externalDeviceOperation = false
                flow.finish("No Apple TV offering PIN pairing was found. Check the network and leave Remote App and Devices open.", success: false)
                return
            }
            flow.setCandidates(candidates)
            guard await flow.ask(.selection, next: .connecting), let candidate = flow.selected else {
                installer.externalDeviceOperation = false
                appleTVPairingDialog = nil
                return
            }
            flow.chooseDevice(candidate)
            guard !Task.isCancelled, !installer.busy, !updates.blocksInstallerOperation else {
                installer.externalDeviceOperation = false
                flow.finish("Device state changed. Try pairing again.", success: false)
                return
            }
            var shownDialog: DesktopTVPairingDialogModel?
            var message = await DesktopTVPairingUI.pair(helper, candidate) { model in
                shownDialog = model
                flow.showPIN(model)
            }
            if message == DesktopTVPairingUI.existingPairing, shownDialog == nil {
                guard await flow.ask(.replace, next: .connecting) else {
                    installer.externalDeviceOperation = false
                    appleTVPairingDialog = nil
                    return
                }
                guard !Task.isCancelled, !installer.busy, !updates.blocksInstallerOperation else {
                    installer.externalDeviceOperation = false
                    flow.finish("Device state changed. Existing pairing preserved.", success: false)
                    return
                }
                message = await DesktopTVPairingUI.pair(helper, candidate, replacing: true) { model in
                    shownDialog = model
                    flow.showPIN(model)
                }
            }
            installer.externalDeviceOperation = false
            if let shownDialog {
                if shownDialog.cancelled { appleTVPairingDialog = nil }
                else { shownDialog.finish(message) }
            } else {
                flow.finish(message, success: message == DesktopTVPairingUI.pairedMessage)
            }
            await refreshDevices()
        }
    }

    @MainActor private func beginPairing(_ device: WiredDevice, importing: Bool) async {
        guard !fullUpdateTest, nativeDevelopment, device.usb, (!importing || !device.trusted), !installer.busy, !installer.externalDeviceOperation, !updates.updateSessionActive, !exportingPairing, !discoveryFailed else { return }
        let decision: RefractionModal.Answer
        if importing {
            decision = await RefractionModal.ask(title: "Import a pairing file?",
                detail: "Only import a pairing file you trust. Zag Loader verifies it against the connected device before saving it to macOS. A working existing pairing is preserved; an unusable local record may be replaced.",
                symbol: "link", primary: "Import", defaultPrimary: false)
        } else {
            // A new pairing replaces this Mac's trust on the device itself, so warn
            // only when the helper finds that trust is invalid or incomplete.
            exportingPairing = true
            let check = await Task.detached(priority: .userInitiated) { DeviceManagement.pairingCheck(device) }.value
            exportingPairing = false
            guard check == "replacement_required" || check == "incomplete" else {
                pairingExportResult = DeviceManagement.pairingMessage(check, recovered: nil)
                await refreshDevices()
                return
            }
            decision = await RefractionModal.ask(title: "Replace Pairing?",
                detail: "Creating a new pairing may invalidate existing pairing files for this device. You may need to export a new pairing file or reconnect Zag Store afterwards.",
                symbol: "link", primary: "Replace Pairing", defaultPrimary: false)
        }
        guard decision.choice == 0, !installer.busy, !installer.externalDeviceOperation,
              !updates.updateSessionActive, !exportingPairing, !discoveryFailed,
              devices.contains(where: { $0.stableID == device.stableID && $0.usb && (!importing || !$0.trusted) }) else { return }
        var source: URL?
        if importing {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.init(filenameExtension: "mobiledevicepairing") ?? .data, .propertyList]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            source = url
        }
        guard !pairingManagerBlocked,
              devices.contains(where: { $0.stableID == device.stableID && $0.usb && (!importing || !$0.trusted) }) else { return }
        let selectedSource = source
        exportingPairing = true
                                    installer.externalDeviceOperation = true
        Task {
            let message = await Task.detached(priority: .userInitiated) { DeviceManagement.managePairing(device, source: selectedSource) }.value
            await refreshDevices()
            exportingPairing = false
            installer.externalDeviceOperation = false
            pairingExportResult = message
        }
    }

    @MainActor private func exportPairingFile(_ item: WiredDevice, forZagStore: Bool = false) async {
        guard !fullUpdateTest, !discoveryFailed, !installer.busy, !installer.externalDeviceOperation,
              !updates.blocksInstallerOperation, !exportingPairing,
              let target = devices.first(where: { $0.stableID == item.stableID }),
              target.trusted, !target.stableID.isEmpty,
              !forZagStore || (target.usb && target.requiresLegacyPairing) else { return }
        let decision = await RefractionModal.ask(title: forZagStore
                ? "Prepare Zag Store pairing?" : "Export sensitive pairing credentials?",
            detail: forZagStore
                ? "Create a dedicated pairing identity for Zag Store on this iPhone or iPad. Unlock the device and approve Trust if prompted. No Apple ID, signing certificate or app installation is required. Your Mac's existing trust is preserved. Keep the resulting file private."
                : "This file contains private keys that allow trusted access to the selected device. Save it privately and import it only into the intended app. Existing pairing records will not be changed.",
            symbol: "lock.shield", primary: "Export", defaultPrimary: false)
        guard decision.choice == 0, !pairingManagerBlocked,
              devices.contains(where: { $0.stableID == target.stableID && $0.trusted && (!forZagStore || ($0.usb && $0.requiresLegacyPairing)) }) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = forZagStore ? "ZagStore.mobiledevicepairing" : "device.mobiledevicepairing"
        panel.allowedContentTypes = [.init(filenameExtension: "mobiledevicepairing") ?? .data]
        panel.message = "Choose a private local folder; avoid shared or cloud-synced locations."
        guard panel.runModal() == .OK, let url = panel.url,
              !FileManager.default.fileExists(atPath: url.path),
              !pairingManagerBlocked,
              devices.contains(where: { $0.stableID == target.stableID && $0.trusted && (!forZagStore || ($0.usb && $0.requiresLegacyPairing)) }) else { return }
        exportingPairing = true
        installer.externalDeviceOperation = true
        installer.busy = true
        updates.setInstallerBusy(true)
        Task {
            defer {
                exportingPairing = false
                installer.externalDeviceOperation = false
                installer.busy = false
                updates.setInstallerBusy(false)
            }
            let ok = await Task.detached(priority: .userInitiated) {
                if forZagStore {
                    DeviceManagement.prepareZagStorePairing(
                        target,
                        to: url
                    )
                } else {
                    DeviceManagement.exportPairing(
                        target,
                        to: url
                    )
                }
            }.value
            if ok && forZagStore {
                pairingExportResult = "Dedicated Zag Store pairing created and verified over USB. Transfer the file privately to the same device. Open Zag Store → Settings → Installation → Import Pairing File, then enable LocalDevVPN and verify the connection. No reinstall or Apple ID authentication is required. Delete unnecessary copies after successful import."
            } else if forZagStore {
                pairingExportResult = "Dedicated pairing could not be confirmed. Check the device's Trust prompt and USB connection before retrying. No app installation was requested."
            } else {
                pairingExportResult = ok ? "Pairing file saved. Keep it private." : "Could not export the existing pairing record. Unlock and reconnect the original device, then retry."
            }
        }
    }

    private enum PairingManagerAction {
        case pair, importTrust, validateTrust, exportTrust, prepareLegacy, transfer
    }

    private var pairingManagerBlocked: Bool {
        !nativeDevelopment || fullUpdateTest || discoveryFailed || installer.busy ||
        installer.externalDeviceOperation || updates.blocksInstallerOperation || exportingPairing
    }

    private func supportsComputerPairing(_ item: WiredDevice) -> Bool {
        guard !item.isAppleTV, let version = item.systemVersion else { return false }
        return item.requiresLegacyPairing ||
            (!Self.osVersionPrecedes(version, "17.4") && Self.osVersionPrecedes(version, "27"))
    }

    private func openPairingManager(_ item: WiredDevice) {
        guard !pairingManagerBlocked, !item.isAppleTV, !item.stableID.isEmpty,
              devices.contains(where: { $0.stableID == item.stableID }) else { return }
        pairingManagerID = item.stableID
        pendingPairingAction = nil
        pairingRecoveryNote = nil
        showPairingManager = true
        guard item.usb, nativeDevelopment else { return }
        // Finish or revert a Mac trust change that an earlier run could not complete.
        exportingPairing = true
        Task {
            let note = await Task.detached(priority: .userInitiated) { DeviceManagement.recoverPairing(item) }.value
            exportingPairing = false
            if pairingManagerID == item.stableID { pairingRecoveryNote = note }
            if note != nil { await refreshDevices() }
        }
    }

    private func choosePairingAction(_ action: PairingManagerAction) {
        pendingPairingAction = action
        showPairingManager = false
    }

    @MainActor private func validateTrustFile(_ item: WiredDevice) {
        guard !pairingManagerBlocked, item.usb else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.init(filenameExtension: "mobiledevicepairing") ?? .data, .propertyList]
        panel.message = "Choose a Mac trust pairing file to verify against this USB-connected device. Existing pairing records will not be changed."
        guard panel.runModal() == .OK, let url = panel.url,
              !pairingManagerBlocked,
              devices.contains(where: { $0.stableID == item.stableID && $0.usb }) else { return }
        exportingPairing = true
        installer.externalDeviceOperation = true
        Task {
            let ok = await Task.detached(priority: .userInitiated) { DeviceManagement.validatePairing(item, from: url) }.value
            exportingPairing = false
            installer.externalDeviceOperation = false
            pairingExportResult = ok ? "Pairing file verified against this device. Existing pairing is unchanged." : "Could not verify this file against the selected device. Unlock the device and check the file. Existing pairing is unchanged."
        }
    }

    @MainActor private func performPairingAction() {
        defer { pendingPairingAction = nil; pairingManagerID = nil }
        guard let action = pendingPairingAction, let id = pairingManagerID,
              !pairingManagerBlocked,
              let target = devices.first(where: { $0.stableID == id && !$0.isAppleTV }) else { return }
        switch action {
        case .pair: Task { await beginPairing(target, importing: false) }
        case .importTrust: Task { await beginPairing(target, importing: true) }
        case .validateTrust: validateTrustFile(target)
        case .exportTrust: Task { await exportPairingFile(target) }
        case .prepareLegacy: Task { await exportPairingFile(target, forZagStore: true) }
        case .transfer:
            guard Self.pairingHandoffEnabled, target.usb, target.trusted, target.ready,
                  supportsComputerPairing(target) else { return }
            if installer.installationTargetID == target.stableID,
               installer.installedBundle.range(of: #"^app\.zagstore\.ios\.[A-Z0-9]{10}$"#, options: .regularExpression) != nil {
                resumeInstalledSigningSetup()
            } else {
                // Reuse the receipt-checked rescue flow; never select an
                // arbitrary installed destination or reinstall an app.
                selectedDeviceID = target.udid
                device = target
                showAdvanced = true
                showRecovery = true
                findRecoveryCopies()
            }
        }
    }

    @ViewBuilder private func pairingManagerSheet() -> some View {
        VStack(spacing: 16) {
            if let id = pairingManagerID, let target = devices.first(where: { $0.stableID == id }) {
                RefractionDialogHeader(title: "Manage Pairing File", detail: target.title + " · " + (target.systemVersion ?? "Unknown system"), symbol: "link")
                LabeledContent(DesktopLanguage.copy("Mac trust"), value: target.trusted ? DesktopLanguage.copy("Verified") : DesktopLanguage.copy("Not verified"))
                LabeledContent(DesktopLanguage.copy("Connection"), value: target.usb ? DesktopLanguage.copy("USB") : DesktopLanguage.copy("Connect by USB"))
                LabeledContent(DesktopLanguage.copy("Installation pairing"), value: target.requiresLegacyPairing ? DesktopLanguage.copy("Lockdown") : DesktopLanguage.copy("RemotePairing"))
                Text(DesktopLanguage.copy("Mac trust and Zag Store installation pairing are separate. A working pairing is never replaced automatically."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let note = pairingRecoveryNote {
                    Text(DesktopLanguage.copy(note))
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
                Button(DesktopLanguage.copy("Transfer to Zag Store")) { choosePairingAction(.transfer) }
                    .buttonStyle(RefractionSealButtonStyle())
                    .modifier(RefractionHandCursor())
                    .disabled(pairingManagerBlocked || !Self.pairingHandoffEnabled || !target.usb || !target.ready || !supportsComputerPairing(target))
                Text(DesktopLanguage.copy("Uses Signing Setup for a verified Personal Team copy. Keep USB connected and enable LocalDevVPN. No reinstall is required."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if target.requiresLegacyPairing {
                    Button(DesktopLanguage.copy("Prepare Pairing File")) { choosePairingAction(.prepareLegacy) }
                        .buttonStyle(RefractionQuietButtonStyle())
                        .modifier(RefractionHandCursor())
                        .disabled(pairingManagerBlocked || !target.usb || !target.trusted)
                }
                HStack {
                    Button(DesktopLanguage.copy("Pair Device")) { choosePairingAction(.pair) }
                    if !target.trusted {
                        Button(DesktopLanguage.copy("Import Mac Trust File")) { choosePairingAction(.importTrust) }
                    }
                }
                .buttonStyle(RefractionQuietButtonStyle())
                .modifier(RefractionHandCursor())
                .disabled(pairingManagerBlocked || !target.usb)
                HStack {
                    Button(DesktopLanguage.copy("Validate Mac Trust File")) { choosePairingAction(.validateTrust) }
                        .buttonStyle(RefractionQuietButtonStyle()).modifier(RefractionHandCursor())
                        .disabled(pairingManagerBlocked || !target.usb)
                    Button(DesktopLanguage.copy("Export Mac Trust File")) { choosePairingAction(.exportTrust) }
                        .buttonStyle(RefractionQuietButtonStyle()).modifier(RefractionHandCursor())
                        .disabled(pairingManagerBlocked || !target.trusted)
                }
            } else {
                RefractionDialogHeader(title: "Manage Pairing File", detail: "Reconnect the selected device.", symbol: "link")
            }
            RefractionCancelLink(title: "Close", role: .cancel) { showPairingManager = false }
                .keyboardShortcut(.cancelAction)
        }
        .modifier(RefractionDialogChrome())
    }

    // Resolve the current device again at invocation, not from a stale menu snapshot.
    private func commandDevice(_ id: String) -> WiredDevice? {
        guard !id.isEmpty, !discoveryFailed else { return nil }
        return devices.first(where: { $0.stableID == id })
    }

    private var deviceCommandBlocked: Bool {
        fullUpdateTest || completed || installer.busy || installer.externalDeviceOperation ||
        updates.blocksInstallerOperation || exportingPairing || showDeviceDetails ||
        showInstalledApps || showPairingManager || showCertificates || showPortalCertificates ||
        showAppIDInventory || appleTVPairingDialog != nil || installer.prompt != nil
    }

    private func canPerformDeviceCommand(_ command: DesktopDeviceCommand, id: String) -> Bool {
        guard !deviceCommandBlocked else { return false }
        switch command {
        case .appleID, .appIDs, .certificates: return true
        case .information: return commandDevice(id) != nil
        case .installedApps:
            guard let target = commandDevice(id) else { return false }
            return !target.isAppleTV && target.trusted
        case .pairing:
            guard let target = commandDevice(id) else { return false }
            return !target.isAppleTV && !pairingManagerBlocked
        }
    }

    private func performDeviceCommand(_ command: DesktopDeviceCommand, id: String) {
        guard canPerformDeviceCommand(command, id: id) else { return }
        switch command {
        case .information:
            guard let target = commandDevice(id) else { return }
            inspectedDeviceID = target.stableID
            showDeviceDetails = true
        case .installedApps:
            guard let target = commandDevice(id) else { return }
            inventoryDevice = target
            showInstalledApps = true
        case .appleID:
            beginAccountSignIn(nil)
        case .appIDs:
            installer.begin(upgrade: false, team: "", appIDsOnly: true, reuseSession: activeReusableSession)
        case .pairing:
            guard let target = commandDevice(id) else { return }
            openPairingManager(target)
        case .certificates:
            showCertificates = true
        }
    }

    /// Sign Out ends the local session and keeps the account in the list;
    /// Sign Out & Forget asks first, then also removes this one account.
    /// Neither revokes certificates or deletes apps.
    private func performAccountAction(_ action: DesktopAccountAction, _ account: String) {
        switch action {
        case .signIn:
            beginAccountSignIn(account)
        case .checkAppIDs:
            selectAccount(account)
            installer.begin(upgrade: false, team: "", appIDsOnly: true, reuseSession: reusableSession(for: account))
        case .manageCertificates:
            selectAccount(account)
            showCertificates = true
        case .signOut:
            forgetAfterSignOut = nil
            installer.begin(upgrade: false, team: "", signOut: account)
        case .signOutAndForget:
            forgetConfirmationAccount = account
        }
    }

    private var deviceCommandContext: DesktopDeviceCommandContext {
        DesktopDeviceCommandContext(enabled: { command in
            canPerformDeviceCommand(command, id: device.stableID)
        }, perform: { command in
            performDeviceCommand(command, id: device.stableID)
        })
    }

    private func deviceMenuLink(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        RefractionDeviceMenuLink(title: title, systemImage: systemImage) {
            menuDeviceID = nil
            // Dismiss the popover before a menu action presents its sheet or panel.
            DispatchQueue.main.async { action() }
        }
    }

    private var footerDeviceStatus: some View {
        let trustedCount = devices.filter(\.trusted).count
        let status: String = fullUpdateTest ? DesktopLanguage.copy("Test mode") :
            discoveryFailed ? DesktopLanguage.copy("Discovery unavailable") :
            devices.isEmpty ? DesktopLanguage.copy(device.title == "Checking USB connection…" ? "Checking devices…" : "No devices connected") :
            trustedCount == devices.count ? DesktopLanguage.copy(trustedCount == 1 ? "{0} device connected" : "{0} devices connected", arguments: [String(trustedCount)]) :
            DesktopLanguage.copy(devices.count == 1 ? "{0} device detected" : "{0} devices detected", arguments: [String(devices.count)])
        let color: Color = fullUpdateTest || devices.isEmpty && !discoveryFailed ? muted :
            discoveryFailed || trustedCount < devices.count ? attention : .green
        return HStack(spacing: 7) {
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(verbatim: status).font(.system(size: 12, weight: .medium))
                .foregroundStyle(muted).lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .help(Text(verbatim: DesktopLanguage.copy("Status from the most recent local USB and Wi-Fi device discovery.")))
        .accessibilityElement(children: .combine)
    }

    @MainActor private func refreshDevices() async {
        guard !fullUpdateTest, !discoveringDevices, !installer.busy, !installer.externalDeviceOperation else { return }
        discoveringDevices = true
        defer { discoveringDevices = false }
        let result = await DesktopDiscovery.shared.scan()
        guard !Task.isCancelled, !installer.busy, !installer.externalDeviceOperation else { return }
        guard let result else {
            discoveryFailed = true
            // No fresh authenticated TV reports exist. Do not keep a remembered
            // network tile marked as connected after a failed discovery pass.
            if devices.contains(where: { $0.isAppleTV }) {
                withAnimation(reduceMotion ? nil : desktopAnimation(duration: 0.25)) {
                    devices.removeAll { $0.isAppleTV }
                }
            }
            device = WiredDevice(title: "Discovery unavailable", detail: "Refresh to retry.", ready: false)
            installer.postNotice(.init(id: "device-discovery", scope: .devices, kind: .warning,
                                       title: "Device discovery unavailable", detail: "Refresh to verify the connection.",
                                       dismissible: false, actionTitle: "Refresh devices"))
            return
        }
        discoveryFailed = false
        installer.clearNotice("device-discovery")
        var unique: [WiredDevice] = []
        var seen = Set<String>()
        for item in result {
            guard let id = item.udid, seen.insert(id.lowercased()).inserted else { continue }
            unique.append(item)
        }
        // Retain the visual ordering of existing devices across discovery polls.
        // Only newly discovered identities are appended and animated.
        let previousIDs = devices.compactMap { $0.udid?.lowercased() }
        let byID = Dictionary(uniqueKeysWithValues: unique.compactMap { item in
            item.udid.map { ($0.lowercased(), item) }
        })
        let previous = Set(previousIDs)
        unique = previousIDs.compactMap { byID[$0] } + unique.filter { !previous.contains($0.udid?.lowercased() ?? "") }
        let nextIDs = unique.compactMap { $0.udid?.lowercased() }
        if let menuDeviceID, !nextIDs.contains(menuDeviceID) { self.menuDeviceID = nil }
        if devices != unique {
            if previousIDs != nextIDs && !reduceMotion {
                withAnimation(desktopAnimation(duration: 0.32)) { devices = unique }
            } else {
                devices = unique
            }
        }
        // Never silently switch to a different physical device after a selection.
        if selectedDeviceID == nil {
            if !preferredDeviceHash.isEmpty {
                if let remembered = unique.first(where: { devicePreferenceHash($0.stableID) == preferredDeviceHash })?.udid {
                    selectedDeviceID = remembered
                }
            } else if unique.count == 1 {
                selectedDeviceID = unique[0].udid
            }
        }
        let nextDevice: WiredDevice
        if let selectedDeviceID, let selected = unique.first(where: { $0.udid?.lowercased() == selectedDeviceID.lowercased() }) {
            nextDevice = selected
        } else {
            nextDevice = WiredDevice(title: unique.isEmpty ? "No connected devices" : "No device selected", detail: "", ready: false)
        }
        if device != nextDevice { device = nextDevice }
    }

    @State private var device = WiredDevice(title: "Checking USB connection…", detail: "", ready: false)
    @Environment(\.openWindow) private var openWindow
    @State private var showCertificates = false
    @State private var showPairingManager = false
    @State private var pairingManagerID: String?
    @State private var pendingPairingAction: PairingManagerAction?
    @State private var pairingRecoveryNote: String?
    @State private var requestPortalCertificates = false
    @State private var showPortalCertificates = false
    @State private var pendingCertificateImport: PortalCertificateSnapshot?
    @State private var pendingCertificateExport: (String, URL)?
    @State private var pendingCertificateRevoke: String?
    @State private var showDeviceDetails = false
    @State private var showInstalledApps = false
    @State private var inventoryDevice: WiredDevice?
    @State private var exportingPairing = false
    @State private var pairingExportResult: String?
    @State private var appleTVPairingDialog: DesktopTVFlowModel?
    @State private var inspectedDeviceID: String?
    @State private var showAdvanced = false

    private static let brandImages: [String: NSImage] = {
        var images: [String: NSImage] = [:]
        for name in ["zagstore_dark_installer", "zagstore_installer"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                images[name] = image
            }
        }
        return images
    }()

    private var brandImage: NSImage? {
        Self.brandImages[dark ? "zagstore_dark_installer" : "zagstore_installer"]
    }
    @ObservedObject var installer: InstallerController
    @State private var showRecovery = false
    @State private var recoveryCandidates: [DesktopInstalledApp] = []
    @State private var recoverySelection = ""
    @State private var recoveryDeviceID: String?
    @State private var recoveryMessage: String?
    @State private var checkingRecovery = false
    @State private var upgrade = false
    @AppStorage("ZagLoaderIncludeContainers") private var includeContainers = false
    @State private var team = ""
    @State private var reply = ""
    @AppStorage("rememberedAppleID") private var rememberedAppleID = ""
    @AppStorage("rememberedAppleIDs") private var rememberedAppleIDs = "[]"
    @State private var rememberAccount = false
    @State private var revealPassword = false
    @State private var combinedPassword = ""
    @FocusState private var promptFocused: Bool
    @FocusState private var combinedPasswordFocused: Bool
    @State private var preferredAccount: String?
    @State private var localAppleSessions: [String: LocalAppleSessionStatus] = [:]
    @State private var sessionStatusUnavailable = false
    @State private var menuAccount: String?

    private var selectionAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.24)
    }

    private var activeReusableSession: LocalAppleSessionStatus? {
        reusableSession(for: preferredAccount)
    }

    /// The explicit account's verified session, without waiting for a pending
    /// selection change to apply (menu actions select and start in one step).
    private func reusableSession(for account: String?) -> LocalAppleSessionStatus? {
        guard let account,
              RememberedAccounts.decode(rememberedAppleIDs).contains(where: { $0.caseInsensitiveCompare(account) == .orderedSame }) else { return nil }
        let key = account.lowercased()
        guard let session = installer.confirmedAppleSessions[key] ?? localAppleSessions[key],
              session.isSigned, session.account.caseInsensitiveCompare(account) == .orderedSame else { return nil }
        return session
    }

    private func selectAccount(_ account: String?) {
        withAnimation(selectionAnimation) { preferredAccount = account }
    }

    private func beginAccountSignIn(_ account: String?) {
        guard !installer.busy, !completed else { return }
        selectAccount(account)
        installer.begin(upgrade: false, team: "", signInOnly: true)
    }

    private func accountActionLabel(_ title: String, symbol: String, shortcut: String? = nil) -> some View {
        HStack(spacing: 0) {
            Image(systemName: symbol)
                .foregroundStyle(ZagPalette.blue)
                .frame(width: 44, alignment: .leading)
            Text(verbatim: DesktopLanguage.copy(title))
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(maxWidth: .infinity)
                .layoutPriority(1)
            Group {
                if let shortcut {
                    Text(verbatim: shortcut)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(muted.opacity(0.48))
                        .fixedSize()
                        .accessibilityHidden(true)
                } else { Color.clear.frame(height: 1) }
            }
            .frame(width: 44, alignment: .trailing)
        }
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 38)
        .background(accountPanelSurface, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous).strokeBorder(border, lineWidth: 1) }
        .contentShape(Rectangle())
    }
    @State private var forgetAfterSignOut: String?
    @State private var forgetConfirmationAccount: String?
    @State private var showAppIDInventory = false
    @AppStorage("zLoader.preferredReleaseChannel") private var releaseChannel = "beta"
    @State private var channelCaptions: [String: ChannelCaptionState] = [:]
    @State private var channelCaptionRequests: [String: UUID] = [:]
    @State private var channelCaptionCheckedAt: [String: Date] = [:]
    @State private var channelHighestSequence: [String: Int] = [:]

    @MainActor private func requestChannelCaption(_ channel: String) {
        guard !fullUpdateTest, ["stable", "beta", "nightly"].contains(channel),
              channelCaptionRequests[channel] == nil else { return }
        if let checked = channelCaptionCheckedAt[channel], let state = channelCaptions[channel] {
            let age = Date().timeIntervalSince(checked)
            if state.verified && age >= 0 && age < 60 { return }
            if !state.verified && age >= 0 && age < 15 { return }
        }
        let token = UUID()
        channelCaptionRequests[channel] = token
        if channelCaptions[channel]?.verified != true { channelCaptions[channel] = .checking }
        // UI deadline is independent of the network delegate. Late results
        // cannot overwrite a newer request or leave Checking indefinitely.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard channelCaptionRequests[channel] == token else { return }
            channelCaptionRequests.removeValue(forKey: channel)
            channelCaptionCheckedAt[channel] = Date()
            if channelCaptions[channel]?.verified != true { channelCaptions[channel] = .unavailable }
        }
        Task { @MainActor in
            let version = await ChannelReleaseVersion.load(channel: channel)
            guard channelCaptionRequests[channel] == token else { return }
            channelCaptionRequests.removeValue(forKey: channel)
            channelCaptionCheckedAt[channel] = Date()
            if let version, version.isCurrent,
               version.sequence >= (channelHighestSequence[channel] ?? 0) {
                channelHighestSequence[channel] = version.sequence
                channelCaptions[channel] = .available(version)
            } else if channelCaptions[channel]?.verified != true {
                channelCaptions[channel] = .unavailable
            }
        }
    }
    private struct LocalChecksumRequest: Identifiable {
        let id = UUID()
        let url: URL
    }
    @State private var localChecksumRequest: LocalChecksumRequest?
    @State private var approvedLocalChecksum: (url: URL, digest: String)?
    @State private var localCandidateSHA: String?
    @State private var importedIPA: URL?
    @State private var importedApplication: ImportedApplication?
    @State private var importedCustomization = ImportedCustomization()
    @State private var showImportedOptions = false
    @State private var savedPreset: ImportedCustomization?
    @State private var presetMessage: String?
    @State private var inspectingIPA = false
    @State private var importError = false
    @State private var importRequest = UUID()
    @State private var dropTargeted = false

    /// The configuration a selected local Zag Store IPA carries, from its extensions:
    /// true = Containers (only LiveProcess), false = Standard (none), nil = none selected,
    /// not inspected yet, or another configuration. The engine checks the file again.
    private var localContainersDetected: Bool? {
        guard importedIPA != nil, localCandidateSHA != nil, let app = importedApplication,
              app.bundle == "app.zagstore.ios", (app.unreadableExtensions ?? 0) == 0 else { return nil }
        switch app.extensions ?? [] {
        case []: return false
        case ["app.zagstore.ios.LiveProcess"]: return true
        default: return nil
        }
    }

    /// Why Include Zag Containers can't apply to the current selection, or nil.
    private var containersUnavailableReason: String? {
        if device.isAppleTV { return "Zag Containers is available for iPhone and iPad." }
        if importedIPA != nil && localCandidateSHA == nil {
            return "Zag Containers applies to Zag Store installations. For a Zag Store IPA, use Local Zag Store."
        }
        if importedIPA != nil && localContainersDetected == nil {
            return importedApplication == nil ? "Checking the selected IPA…"
                : "This IPA is neither the Standard nor the Containers configuration. Apple ID installations support only these two."
        }
        return nil
    }

    private var containersNote: String? {
        containersUnavailableReason ?? localContainersDetected.map {
            $0 ? "Containers configuration, detected from the selected IPA." : "Standard configuration, detected from the selected IPA."
        }
    }

    @MainActor private func selectLocalCandidate() {
        guard !device.isAppleTV else { return }
        guard localCandidateEnabled, !installer.busy, !completed,
              !installer.externalDeviceOperation,
              !updates.blocksInstallerOperation, localChecksumRequest == nil,
              !RefractionModal.isPresenting else { return }

        let panel = NSOpenPanel()
        panel.title = "Select a Local Zag Store Build"
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }

        approvedLocalChecksum = nil
        localChecksumRequest = LocalChecksumRequest(url: url)
    }

    @MainActor private func finishLocalChecksum() {
        let approved = approvedLocalChecksum
        approvedLocalChecksum = nil
        guard let approved, localCandidateEnabled, !device.isAppleTV,
              (approved.digest == "official" || approved.digest.range(of: #"^[0-9a-fA-F]{64}$"#, options: .regularExpression) != nil) else { return }
        selectIPA(approved.url, localSHA: approved.digest.lowercased())
    }

    @MainActor private func selectIPA(_ url: URL, localSHA: String? = nil) {
        guard !fullUpdateTest, !installer.busy, !installer.externalDeviceOperation,
              !updates.blocksInstallerOperation, !completed, url.isFileURL,
              url.pathExtension.lowercased() == "ipa" else { return }
        installer.resetIdleAttempt()
        let request = UUID()
        importRequest = request
        localCandidateSHA = localSHA
        importedIPA = url
        importedApplication = nil
        inspectingIPA = true
        importError = false
        installer.clearNotice("ipa-import")
        Task {
            let inspected = await Task.detached(priority: .userInitiated) {
                ImportedApplication.inspect(url)
            }.value
            guard importRequest == request else { return }
            let result = localSHA != nil && inspected?.bundle != "app.zagstore.ios"
                ? nil : inspected
            importedApplication = result
            importedCustomization = result.map { ImportedCustomization($0) } ?? ImportedCustomization()
            savedPreset = result.flatMap { DesktopSigningPresets.load($0) }
            presetMessage = nil
            showImportedOptions = false
            inspectingIPA = false
            importError = result == nil
            if result == nil {
                installer.postNotice(.init(id: "ipa-import", scope: .application, kind: .error,
                                           title: "Unable to read IPA", detail: "Choose a valid application package and try again."))
            }
        }
    }

    @MainActor private func clearIPA() {
        guard !installer.busy else { return }
        installer.resetIdleAttempt()
        importRequest = UUID()
        localCandidateSHA = nil
        importedIPA = nil
        importedApplication = nil
        importedCustomization = ImportedCustomization()
        savedPreset = nil
        presetMessage = nil
        showImportedOptions = false
        inspectingIPA = false
        importError = false
        installer.clearNotice("ipa-import")
    }

    private var appIDInventorySheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            RefractionDialogHeader(title: "Manage App IDs", detail: "Personal Team · Read-only", symbol: "list.bullet.rectangle")
            if let snapshot = installer.currentAppIDSnapshot {
                Text(DesktopLanguage.technical(snapshot.account) + " · " + DesktopLanguage.technical(snapshot.team)).font(.subheadline).foregroundStyle(.secondary)
                if let expiry = snapshot.nextExpiry() {
                    HStack {
                        Label(DesktopLanguage.copy("Next expiry"), systemImage: "calendar.badge.clock")
                        Spacer()
                        Text(expiry.formatted(date: .abbreviated, time: .shortened))
                    }.font(.subheadline)
                }
            }
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(DesktopLanguage.copy("Registered")).font(.caption).foregroundStyle(.secondary)
                    Text("\(installer.appIDRows.count)").font(.system(size: 29, weight: .semibold, design: .rounded))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(DesktopLanguage.copy("Available")).font(.caption).foregroundStyle(.secondary)
                    Text(installer.appIDAvailable.map { String($0) } ?? DesktopLanguage.copy("Unknown"))
                        .font(.system(size: 29, weight: .semibold, design: .rounded))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(DesktopLanguage.copy("Maximum")).font(.caption).foregroundStyle(.secondary)
                    Text(installer.appIDMaximum.map { String($0) } ?? DesktopLanguage.copy("Unknown"))
                        .font(.system(size: 29, weight: .semibold, design: .rounded))
                }
                Spacer()
            }
            if let maximum = installer.appIDMaximum, maximum > 0, let available = installer.appIDAvailable {
                ProgressView(value: Double(maximum - available), total: Double(maximum))
                    .tint(available == 0 ? Color.orange : ZagPalette.blue)
            }
            Text(DesktopLanguage.copy("Quota is reported by Apple. A missing balance or expiry is shown as unknown, not estimated from installed apps."))
                .font(.caption).foregroundStyle(.secondary)
            if installer.appIDRows.isEmpty {
                Text(DesktopLanguage.copy("No registered App IDs returned.")).foregroundStyle(.secondary).padding(.vertical, 24)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(DesktopAppIDGroup.group(installer.appIDRows)) { group in
                            appIDInventoryRow(group.parent, child: false)
                            ForEach(group.children) { row in
                                appIDInventoryRow(row, child: true)
                            }
                            Divider()
                        }
                    }
                }.frame(minHeight: 180, maxHeight: 340)
            }
            Button(DesktopLanguage.copy("Done")) { showAppIDInventory = false }
                .buttonStyle(RefractionSealButtonStyle())
                .modifier(RefractionHandCursor())
                .keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(width: 680)
    }

    private func appIDInventoryRow(_ row: DesktopAppIDRow, child: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: child ? "arrow.turn.down.right" : "app.dashed")
                .foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.name.isEmpty ? DesktopLanguage.copy("App ID") : row.name)
                    .font(child ? .subheadline : .headline)
                Text(DesktopLanguage.technical(row.identifier)).font(.caption.monospaced())
                    .foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                if let expiry = row.expires {
                    Text(expiry.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(expiry <= Date() ? Color.orange : Color.primary)
                    Text(expiry <= Date() ? DesktopLanguage.copy("Expired") : DesktopLanguage.copy("Expires")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(DesktopLanguage.copy("Expiry unknown")).foregroundStyle(.secondary)
                }
            }.font(.caption)
        }.padding(.vertical, 8).padding(.leading, child ? 24 : 0)
    }

    private var fullWidthNotices: some View {
        RefractionNoticeStack(notices: installer.noticeLedger.notices, dismiss: { notice in
            installer.clearNotice(notice.id, revision: notice.revision)
        }, action: { notice in
            if notice.id == "device-discovery" {
                Task { await refreshDevices() }
            } else if notice.id == "operation-result", notice.actionTitle == "Resume Signing Setup" {
                resumeInstalledSigningSetup()
            }
        })
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor private func findRecoveryCopies() {
        guard nativeDevelopment, !fullUpdateTest, !installer.busy, !installer.externalDeviceOperation,
              !updates.blocksInstallerOperation, !discoveryFailed, device.ready,
              !device.stableID.isEmpty else { return }
        let target = device
        recoveryCandidates = []
        recoverySelection = ""
        recoveryDeviceID = nil
        recoveryMessage = nil
        checkingRecovery = true
        installer.externalDeviceOperation = true
        installer.busy = true
        updates.setInstallerBusy(true)
        Task {
            defer {
                checkingRecovery = false
                installer.externalDeviceOperation = false
                installer.busy = false
                updates.setInstallerBusy(false)
            }
            let rows = await Task.detached(priority: .userInitiated) {
                DeviceManagement.apps(target)
            }.value
            guard device.stableID == target.stableID else { return }
            guard let rows else {
                recoveryMessage = "Could not read installed apps. Unlock and reconnect the device."
                return
            }
            recoveryCandidates = rows.filter {
                $0.id.range(of: #"^app\.zagstore\.ios\.[A-Z0-9]{10}$"#, options: .regularExpression) != nil
            }
            recoveryDeviceID = target.stableID
            recoverySelection = recoveryCandidates.count == 1 ? recoveryCandidates[0].id : ""
            recoveryMessage = recoveryCandidates.isEmpty
                ? "No Personal Team copy was found. Install Zag Store first, or reconnect and try again."
                : "Select the installed copy. The original signing receipt and key will be checked before transfer."
        }
    }

    @MainActor private func recoverSelectedCopy() {
        guard !installer.busy, !installer.externalDeviceOperation, !updates.blocksInstallerOperation,
              !discoveryFailed, device.ready, device.stableID == recoveryDeviceID,
              recoveryCandidates.contains(where: { $0.id == recoverySelection }),
              recoverySelection.range(of: #"^app\.zagstore\.ios\.[A-Z0-9]{10}$"#, options: .regularExpression) != nil else { return }
        installer.begin(upgrade: false, team: String(recoverySelection.suffix(10)),
                        resumeSetup: true, targetID: device.udid, targetTransport: device.usb ? "usb" : "network")
    }

    private func resumeInstalledSigningSetup() {
        guard !installer.busy, nativeDevelopment,
              installer.installedBundle.range(of: #"^app\.zagstore\.ios\.[A-Z0-9]{10}$"#, options: .regularExpression) != nil,
              let original = installer.installationTargetID,
              let target = devices.first(where: { $0.stableID == original && $0.ready }) else {
            installer.postNotice(.init(id: "setup-device", scope: .operation, kind: .warning,
                title: "Reconnect the original device", detail: "Signing Setup must resume on the device where Zag Store was installed."))
            return
        }
        installer.clearNotice("setup-device")
        installer.begin(upgrade: false, team: String(installer.installedBundle.suffix(10)),
                        resumeSetup: true, targetID: target.udid,
                        targetTransport: target.usb ? "usb" : "network")
    }

    private func sidebarCommand(_ command: DesktopDeviceCommand, title: String) -> some View {
        Button {
            performDeviceCommand(command, id: device.stableID)
        } label: {
            accountActionLabel(title, symbol: command.symbol, shortcut: command.hint)
        }
        .buttonStyle(.plain)
        .modifier(RefractionHandCursor())
        .disabled(!canPerformDeviceCommand(command, id: device.stableID))
    }

    private var accountColumn: some View {
        let accounts = RememberedAccounts.decode(rememberedAppleIDs)
        let signedCount = accounts.filter { account in
            let key = account.lowercased()
            return (installer.confirmedAppleSessions[key] ?? localAppleSessions[key])?.isSigned == true
        }.count
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "apple.logo").font(.system(size: 21, weight: .medium))
                Text(DesktopLanguage.copy("Apple IDs")).font(.system(size: 23, weight: .semibold))
                Spacer()
                Text("\(signedCount)")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: 28, height: 28)
                    .background(border, in: Circle())
                    .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("{0} signed-in Apple IDs", arguments: [String(describing: signedCount)])))
                    .help(Text(verbatim: DesktopLanguage.copy("{0} signed in · {1} remembered", arguments: [String(describing: signedCount), String(describing: accounts.count)])))
            }
            Text(DesktopLanguage.copy("Choose an account for your next installation."))
                .font(.system(size: 14)).foregroundStyle(muted)
            if accounts.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "person.crop.circle").font(.system(size: 36, weight: .light))
                    Text(DesktopLanguage.copy("No remembered accounts")).font(.system(size: 16, weight: .medium))
                    Text(DesktopLanguage.copy("Remember an Apple ID when signing in.")).font(.system(size: 14))
                }.foregroundStyle(muted).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.vertical, 20)
            }
            VStack(spacing: RefractionPalette.tileSpacing) {
            ForEach(accounts, id: \.self) { account in
                let selected = preferredAccount == account
                let confirmed = installer.confirmedAppleSessions[account.lowercased()]
                let session = confirmed ?? localAppleSessions[account.lowercased()]
                let signed = session?.isSigned == true
                let sessionKnown = confirmed != nil || (session != nil && (!sessionStatusUnavailable || signed))
                let status = !sessionKnown ? (sessionStatusUnavailable ? "Status unavailable" : "Checking session…") : (signed ? (selected ? "Active" : "Signed") : (selected ? "Sign-in required" : "Remembered"))
                HStack(spacing: 8) {
                    Button {
                        if signed && sessionKnown {
                            selectAccount(account)
                        } else {
                            beginAccountSignIn(account)
                        }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.system(size: 36, weight: .regular))
                                .foregroundStyle(selected && signed && sessionKnown
                                    ? ZagPalette.blue
                                    : (signed && sessionKnown ? ZagPalette.blue.opacity(dark ? 0.52 : 0.55) : muted.opacity(0.65)))
                                .frame(width: 44, height: 44)
                                .overlay(alignment: .bottomTrailing) {
                                    if selected && signed && sessionKnown {
                                        RefractionSelectedDot()
                                            .background(selectionTileSurface, in: Circle())
                                            .offset(x: 2, y: 2)
                                            .transition(reduceMotion ? .identity : .opacity)
                                    }
                                }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(account).font(.system(size: 15, weight: .medium))
                                    .lineLimit(2).truncationMode(.middle)
                                    .help(account)
                                HStack(spacing: 0) {
                                    Text(verbatim: DesktopLanguage.copy(status))
                                        .foregroundColor(selected && signed && sessionKnown ? Color.green : muted)
                                        .contentTransition(.opacity)
                                    if signed && sessionKnown, let name = session?.name, !name.isEmpty {
                                        Text(verbatim: " · " + name).foregroundColor(muted)
                                    }
                                }
                                .font(.system(size: 12))
                                .lineLimit(2)
                                if let snapshot = installer.appIDSnapshot(for: account) {
                                    Text(snapshot.available.map { DesktopLanguage.copy("{0} App ID slots at last check", arguments: [String(describing: $0)]) } ?? DesktopLanguage.copy("App ID balance unknown"))
                                        .font(.caption).foregroundStyle(snapshot.available == 0 ? Color.orange : muted)
                                    Text(DesktopLanguage.copy("Checked ") + DesktopLanguage.technical(snapshot.checkedAt.formatted(date: .abbreviated, time: .shortened)))
                                        .font(.caption2).foregroundStyle(muted)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 10)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(preferredAccount == account ? .isSelected : [])
                    .modifier(RefractionHandCursor())
                    Button {
                        menuAccount = account
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 20, height: 20)
                            .foregroundStyle(ZagPalette.blue)
                            .frame(width: 28, height: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .modifier(RefractionHandCursor())
                    .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("Apple ID options")))
                    .padding(.trailing, 10)
                    .popover(isPresented: Binding(get: { menuAccount == account }, set: { if !$0 && menuAccount == account { menuAccount = nil } })) {
                        VStack(alignment: .leading, spacing: 1) {
                        // Same actions, order and availability as Windows (DesktopAccountMenu);
                        // rows styled exactly like the device menu.
                        ForEach(DesktopAccountMenu.actions(authenticated: signed && sessionKnown), id: \.title) { action in
                            RefractionDeviceMenuLink(title: action.title, systemImage: "", destructive: action.destructive) {
                                menuAccount = nil
                                performAccountAction(action, account)
                            }
                            .disabled(completed && action != .checkAppIDs && action != .manageCertificates)
                        }
                        if !signed {
                            RefractionDeviceMenuLink(title: "Repair authentication profile", systemImage: "", destructive: false) {
                                menuAccount = nil
                                selectAccount(account)
                                installer.begin(upgrade: false, team: "", signInOnly: true, repairProfile: true)
                            }
                            .disabled(installer.busy || completed)
                        }
                        }
                        .padding(6)
                        .frame(width: 230)
                    }
                }
                    .background(selectionTileSurface, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                    .overlay { RefractionSelectedBorder(selected: selected, radius: RefractionPalette.radius, fallback: border) }
            }
            }
            sidebarCommand(.appleID, title: "Apple ID")
            Divider()
            sidebarCommand(.appIDs, title: "Manage App IDs")
            sidebarCommand(.pairing, title: "Manage Pairing File")
            sidebarCommand(.certificates, title: "Manage Certificates")
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ZagPalette.blue)
                    .accessibilityHidden(true)
                Text(DesktopLanguage.copy("View your Personal Team’s registered IDs, available slots and expiry dates."))
                    .font(.caption)
                    .foregroundStyle(muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 360)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(accountPanelSurface, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous).strokeBorder(border, lineWidth: 1) }
        .disabled(installer.busy)
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        VStack(spacing: 0) {
        ScrollView {
        VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top, spacing: 20) {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if let image = brandImage {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                } else {
                    Text(DesktopLanguage.copy("Z")).font(.largeTitle.bold()).frame(width: 64, height: 64)
                }
                // ZAG_SHARED_HEADER_ROW_121_R2: all four controls share one physical row.
                // ZAG_HEADER_64_PARITY_V2: 38 + 2 + 24 = 64, matching the artwork.
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .center, spacing: 16) {
                        Text(DesktopLanguage.copy("Zag Loader"))
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(dark ? Color.white : Color.primary)
                            .lineLimit(1)
                            .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("Zag Loader")))
                            .offset(y: -3) // ZAG_TITLE_TV_NOTICES_121: optical title alignment only
                        DesktopLanguageMenu()
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 12)
                        RefractionHeaderAppearance()
                            .fixedSize(horizontal: true, vertical: false)
                        RefractionDonateButton()
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .frame(height: 38, alignment: .center)
                    RefractionVersionPill()
                        .fixedSize(horizontal: true, vertical: false)
                }
                .frame(height: 64, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    RefractionRefreshButton(surface: surface, border: border, foreground: muted) {
                        Task { await refreshDevices() }
                    }
                    .disabled(installer.busy)
                    .keyboardShortcut("r", modifiers: .command)
                    .help(Text(verbatim: DesktopLanguage.copy("Refresh devices (⌘R)")))
                    .padding(.leading, 17)
                    Spacer()
                    if DesktopTVPairingUI.helper != nil {
                        RefractionRefreshButton(surface: surface, border: border, foreground: muted,
                                                text: "Pair Apple TV",
                                                accessibilityTitle: "Pair Apple TV", alwaysExpanded: true,
                                                appleTVPairingGlyph: true) {
                            beginAppleTVPairing()
                        }
                        .disabled(installer.busy || installer.externalDeviceOperation || updates.blocksInstallerOperation)
                        .allowsHitTesting(!discoveringDevices)
                        .help(Text(verbatim: DesktopLanguage.copy("Pair a new Apple TV over the local network")))
                    }
                }
                if devices.isEmpty {
                    HStack(spacing: 12) {
                        DeviceIllustration(identifier: nil)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: DesktopLanguage.copy(device.title)).font(.system(size: 19, weight: .semibold))
                            if !device.detail.isEmpty {
                                Text(verbatim: device.localizedDetail).font(.system(size: 13)).foregroundStyle(muted)
                            }
                        }
                        Spacer()
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(surface, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous).strokeBorder(border, lineWidth: 1) }
                } else {
                    VStack(spacing: RefractionPalette.tileSpacing) {
                        ForEach(devices, id: \.stableID) { item in
                            let selected = item.udid?.lowercased() == selectedDeviceID?.lowercased()
                            Button {
                                guard !discoveryFailed else { return }
                                if !selected { installer.resetIdleAttempt() }
                                withAnimation(selectionAnimation) {
                                    selectedDeviceID = item.udid
                                    device = item
                                    let hash = devicePreferenceHash(item.stableID)
                                    if preferredDeviceHash != hash { preferredDeviceHash = hash }
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    if item.modelIdentifier == nil && !item.trusted {
                                        Image(systemName: "questionmark.square.dashed")
                                            .font(.system(size: 28, weight: .regular))
                                            .foregroundStyle(muted)
                                            .frame(width: 44, height: 56)
                                    } else {
                                        DeviceIllustration(identifier: item.modelIdentifier)
                                    }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: item.title)
                                            .font(.system(size: 19, weight: .semibold))
                                            .foregroundStyle(dark ? ZagPalette.rgb(0xe8edf5) : Color.primary)
                                        Text(verbatim: item.localizedDetail).font(.system(size: 13)).foregroundStyle(muted)
                                    }
                                    Spacer(minLength: 8)
                                    if item.usb {
                                        Image(systemName: "cable.connector")
                                            .font(.system(size: 17, weight: .medium))
                                            .foregroundStyle(muted)
                                            .frame(width: 24, height: 24, alignment: .center)
                                            .help(Text(verbatim: DesktopLanguage.copy("USB available")))
                                            .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("USB available")))
                                    }
                                    if item.wifi && !discoveryFailed {
                                        // The TV helper verifies the network transport, not Wi-Fi vs Ethernet,
                                        // signal strength, or whether the HDMI display is awake.
                                        Image(systemName: item.isAppleTV ? "network" : "wifi")
                                            .font(.system(size: 17, weight: .medium))
                                            .foregroundStyle(muted)
                                            .frame(width: 24, height: 24, alignment: .center)
                                            .help(item.isAppleTV ? DesktopLanguage.copy("Authenticated network connection · Power state not reported") : DesktopLanguage.copy("Wi-Fi available · Device signal strength unavailable"))
                                            .accessibilityLabel(item.isAppleTV ? DesktopLanguage.copy("Apple TV network reachable; power state unknown") : DesktopLanguage.copy("Wi-Fi available; signal strength unavailable"))
                                    }
                                    ZStack {
                                        Circle().strokeBorder(border, lineWidth: 1.5)
                                            .frame(width: 19, height: 19)
                                            .opacity(selected ? 0 : 1)
                                        if selected {
                                            Group {
                                                if item.ready && !discoveryFailed {
                                                    RefractionSelectedDot(diameter: 10)
                                                } else {
                                                    Image(systemName: "exclamationmark.circle.fill")
                                                        .foregroundStyle(attention)
                                                        .font(.system(size: 20))
                                                }
                                            }
                                            .transition(reduceMotion ? .identity : .opacity)
                                        }
                                    }
                                    .frame(width: 22, height: 22)
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(selectionTileSurface, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                                .overlay { RefractionSelectedBorder(selected: selected, radius: RefractionPalette.radius, fallback: border, selectedWidth: 1.8) }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .modifier(RefractionDeviceMenuAnchor(
                                deviceID: item.stableID,
                                enabled: !installer.busy && !completed && !updates.updateSessionActive && !fullUpdateTest,
                                activeID: $menuDeviceID
                            ) {
                                VStack(alignment: .leading, spacing: 1) {
                                deviceMenuLink(DesktopDeviceCommand.information.title, systemImage: DesktopDeviceCommand.information.symbol) {
                                    performDeviceCommand(.information, id: item.stableID)
                                }.disabled(!canPerformDeviceCommand(.information, id: item.stableID))
                                deviceMenuLink(DesktopLanguage.copy("Copy UDID"), systemImage: "doc.on.doc") {
                                    guard let id = item.udid else { return }
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(id, forType: .string)
                                }.disabled(item.udid == nil)
                                if item.isAppleTV {
                                    deviceMenuLink(DesktopLanguage.copy("Forget Apple TV…"), systemImage: "zag.appletv.forget") {
                                        forgetAppleTV(item)
                                    }.disabled(installer.busy || installer.externalDeviceOperation || updates.blocksInstallerOperation)
                                }
                                if !item.isAppleTV {
                                deviceMenuLink(DesktopDeviceCommand.installedApps.title, systemImage: DesktopDeviceCommand.installedApps.symbol) {
                                    performDeviceCommand(.installedApps, id: item.stableID)
                                }.disabled(!canPerformDeviceCommand(.installedApps, id: item.stableID))
                                deviceMenuLink(DesktopDeviceCommand.pairing.title, systemImage: DesktopDeviceCommand.pairing.symbol) {
                                    performDeviceCommand(.pairing, id: item.stableID)
                                }.disabled(!canPerformDeviceCommand(.pairing, id: item.stableID))
                                }
                                Divider()
                                if !item.isAppleTV {
                                    deviceMenuLink(DesktopLanguage.copy("Show Developer Mode"), systemImage: "gearshape") {
                                        inspectedDeviceID = item.stableID
                                        showDeviceDetails = true
                                        prepareDeveloperMode(item)
                                    }.disabled(!item.trusted || !item.usb || discoveryFailed || discoveringDevices || installer.busy
                                                || installer.externalDeviceOperation || updates.blocksInstallerOperation)
                                }
                                deviceMenuLink(DesktopLanguage.copy("Check Connection"), systemImage: "arrow.clockwise") {
                                    inspectedDeviceID = item.stableID
                                    showDeviceDetails = true
                                    Task { await refreshDevices() }
                                }
                                .disabled(discoveringDevices || installer.busy)
                                }
                                .padding(6)
                                .frame(width: 230)
                            })
                            .modifier(RefractionHandCursor(actionable: !discoveryFailed))
                            .disabled(installer.busy || completed)
                            .transition(reduceMotion ? .identity : .asymmetric(insertion: .move(edge: .bottom), removal: .opacity))
                        }
                    }
                    .transition(reduceMotion ? .identity : .asymmetric(insertion: .move(edge: .bottom), removal: .opacity))
                }
                if device.developerModeRequired {
                    RefractionNoticeCard(notice: .init(id: "developer-mode", scope: .devices, kind: .warning,
                        title: "Enable Developer Mode",
                        detail: "On your device, open Settings → Privacy & Security → Developer Mode. Enable it, restart and confirm when prompted. If the option is missing, connect by USB and use Show Developer Mode.",
                        dismissible: false), dismiss: {})
                    Button(DesktopLanguage.copy("Show Developer Mode")) { prepareDeveloperMode(device) }
                        .buttonStyle(RefractionQuietButtonStyle())
                        .modifier(RefractionHandCursor())
                        .disabled(!device.trusted || !device.usb || discoveryFailed || discoveringDevices
                                  || installer.busy || installer.externalDeviceOperation || updates.blocksInstallerOperation)
                    if developerModePreparationDevice == device.stableID, let message = developerModePreparation {
                        Text(DesktopLanguage.copy(message)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if nativeUSBPreview {
                    RefractionNoticeCard(notice: .init(id: "usb-preview", scope: .devices, kind: .information,
                        title: "Native USB verified", detail: "Installation remains disabled until the USB transfer path is validated.",
                        dismissible: false), dismiss: {})
                }
            }
            .font(.system(size: 14))
            .foregroundStyle(muted)

            if !nativeDevelopment && importedIPA == nil {
                Toggle(DesktopLanguage.copy("Upgrade an existing Personal Team copy"), isOn: $upgrade)
                    .disabled(installer.busy)
            }
            if !nativeDevelopment && importedIPA == nil {
                if upgrade {
                    TextField(DesktopLanguage.copy("Original Personal Team ID (10 characters)"), text: $team).environment(\.layoutDirection, .leftToRight)
                        .textFieldStyle(.roundedBorder)
                        .disabled(installer.busy)
                }
            }
            Spacer(minLength: 0)
            if importedIPA == nil && !device.isAppleTV {
            VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(["stable", "beta", "nightly"], id: \.self) { channel in
                    Button {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.82)) {
                            releaseChannel = channel
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: channel == "stable" ? "checkmark.shield" : (channel == "beta" ? "testtube.2" : "moon.stars"))
                            Text(DesktopLanguage.copy(channel.capitalized))
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(releaseChannel == channel ? Color.white : muted)
                        .frame(maxWidth: .infinity, minHeight: 30)

                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityAddTraits(releaseChannel == channel ? .isSelected : [])
                    .onHover { inside in
                        if inside && !installer.busy { NSCursor.pointingHand.set() }
                        else { NSCursor.arrow.set() }
                    }
                }
            }

            // ZAG LIQUID SELECTION INDICATOR
            .background(alignment: .leading) {
                GeometryReader { geometry in
                    let gap: CGFloat = 4
                    let tabWidth = max(
                        0,
                        (geometry.size.width - gap * 2) / 3
                    )

                    let index = [
                        "stable", "beta", "nightly"
                    ].firstIndex(of: releaseChannel) ?? 1

                    RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous)
                        .fill(ZagPalette.spectrum)
                        .shadow(color: ZagPalette.blue.opacity(0.22), radius: 5, y: 2)
                        .frame(
                            width: tabWidth,
                            height: geometry.size.height
                        )
                        .offset(
                            x: CGFloat(index) * (tabWidth + gap)
                        )
                        .animation(
                            reduceMotion ? nil :
                                .spring(
                                    response: 0.38,
                                    dampingFraction: 0.82
                                ),
                            value: releaseChannel
                        )
                }
                .allowsHitTesting(false)
            }
            .padding(4)
            .background(surface, in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous).strokeBorder(border, lineWidth: 1) }
            .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("Release channel")))
            .disabled(installer.busy)
            HStack(spacing: 4) {
                ForEach(["stable", "beta", "nightly"], id: \.self) { channel in
                    ZStack {
                        if releaseChannel == channel {
                            let state = channelCaptions[channel] ?? .unavailable
                            // All channel caption states intentionally share identical typography and colour.
                            Text(verbatim: state.caption(channel: channel))
                                .font(.system(size: 12.5, weight: .thin))
                                .foregroundColor(ZagPalette.blue)
                                .lineLimit(1)
                                .minimumScaleFactor(0.9)
                                .monospacedDigit()
                                .transition(reduceMotion ? .identity : .opacity)
                                .help(state.verified ? DesktopLanguage.copy("Verified release metadata") : DesktopLanguage.copy("Signed release metadata is not yet available or could not be verified."))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 18)
                }
            }
            .padding(.horizontal, 4)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: releaseChannel)
            }
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                if localCandidateEnabled && !completed && !device.isAppleTV {
                    Button {
                        selectLocalCandidate()
                    } label: {
                        HStack(spacing: 5) {
                            RefractionZagDockMark()
                                .stroke(style: StrokeStyle(lineWidth: 2.7, lineCap: .round, lineJoin: .round))
                                .frame(width: 14, height: 14)
                                .accessibilityHidden(true)
                            Text(DesktopLanguage.copy("Local Zag Store"))
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .foregroundStyle(ZagPalette.blue)
                        .background(ZagPalette.blue.opacity(dark ? 0.10 : 0.06), in: Capsule())
                        .overlay { Capsule().strokeBorder(ZagPalette.blue.opacity(0.24), lineWidth: 1) }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .modifier(RefractionHandCursor())
                    .disabled(installer.busy || inspectingIPA)
                    .help(Text(verbatim: DesktopLanguage.copy("Installation includes signing setup, pairing and, if needed, local Apple authentication provisioning and a first development certificate. On USB, the selected Apple ID session can be transferred if Zag Store has no accounts.")))
                }
                Spacer(minLength: 0)
                // Zag Store configuration, for online releases and local Zag Store IPAs
                // (whose extensions must match). Always shown; disabled with a reason
                // where Containers can't apply.
                Toggle(DesktopLanguage.copy("Include Zag Containers"),
                       isOn: localContainersDetected.map { Binding.constant($0) } ?? $includeContainers)
                    .toggleStyle(ZagSwitchToggleStyle(locked: localContainersDetected != nil))
                    .disabled(installer.busy || containersUnavailableReason != nil)
                    .help(DesktopLanguage.copy(containersNote ?? "When upgrading, choose the configuration already installed so Containers is kept."))
                }
                if let note = containersNote {
                    Text(verbatim: DesktopLanguage.copy(note))
                        .font(.system(size: 12)).foregroundStyle(muted)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !fullUpdateTest && !installer.busy && !completed, let issue = readinessIssue {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(attention)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: DesktopLanguage.copy(issue.title)).font(.system(size: 13, weight: .semibold))
                            Text(verbatim: DesktopLanguage.copy(issue.detail)).font(.system(size: 12)).foregroundStyle(muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(surface, in: RoundedRectangle(cornerRadius: RefractionPalette.radius))
                    .overlay { RoundedRectangle(cornerRadius: RefractionPalette.radius).strokeBorder(border, lineWidth: 1) }
                }
                InstallerProgressControl(title: actionTitle,
                                         milestone: installer.externalDeviceOperation ? "Device maintenance" : installer.prompt == nil ? installer.milestone : "Awaiting your confirmation",
                                         progress: installer.externalDeviceOperation ? 0 : installer.progressFraction,
                                         measuredPercent: installer.externalDeviceOperation || installer.prompt != nil ? nil : installer.measuredPercent,
                                         busy: installer.busy,
                                         enabled: completed || (device.isAppleTV ? tvInstallReady : (device.ready && !discoveryFailed && !nativeUSBPreview && importedCompatibilityIssue == nil && (importedIPA == nil || (nativeDevelopment && importedApplication != nil && (importedApplication?.unreadableExtensions ?? 0) == 0 && !inspectingIPA && (localCandidateSHA != nil ? device.usb && localContainersDetected != nil : importedCustomization.valid))))),
                                         success: completed,
                                         failed: !installer.busy && (!installer.safeFailure.isEmpty || installer.noticeLedger.notices.contains { $0.id == "operation-result" && $0.kind == .error }) && !completed,
                                         cancelTitle: installer.cancelTitle,
                                         copyDiagnostics: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(installer.safeDiagnosticReport, forType: .string)
                },
                                         action: {
                    if completed {
                        installer.dismissCompletion()
                        clearIPA()
                    } else if device.isAppleTV {
                        guard tvInstallReady, let record = device.tvRecordID, let os = device.systemVersion,
                              let url = importedIPA, let metadata = importedApplication else { return }
                        installer.begin(upgrade: false, team: "", targetID: device.udid, targetTransport: "network",
                            importedURL: url, importedMetadata: metadata, customization: importedCustomization,
                            reuseSession: activeReusableSession, tvRecord: record, tvOS: os)
                    } else if let digest = localCandidateSHA {
                        guard localCandidateEnabled, device.ready, device.usb,
                              !discoveryFailed, importedCompatibilityIssue == nil,
                              let url = importedIPA, let app = importedApplication,
                              app.bundle == "app.zagstore.ios",
                              let containers = localContainersDetected else { return }
                        installer.begin(upgrade: false, team: "", edition: containers ? "containers" : "standard",
                                        targetID: device.udid, targetTransport: "usb",
                                        localCandidate: (url, app, digest),
                                        reuseSession: activeReusableSession)
                    } else if let importedIPA, let importedApplication, nativeDevelopment {
                        guard device.ready, !discoveryFailed, importedCompatibilityIssue == nil else { return }
                        installer.begin(upgrade: false, team: "", targetID: device.udid,
                                        targetTransport: device.usb ? "usb" : "network", importedURL: importedIPA,
                                        importedMetadata: importedApplication, customization: importedCustomization, reuseSession: activeReusableSession)
                    } else if importedIPA == nil {
                        installer.begin(upgrade: upgrade, team: team, channel: releaseChannel, edition: includeContainers ? "containers" : "standard",
                                        targetID: device.udid, targetTransport: device.usb ? "usb" : "network",
                                        reuseSession: activeReusableSession)
                    }
                }, cancel: { installer.cancel() })
                .help(Text(verbatim: nativeDevelopment && device.usb && !device.isAppleTV && (importedIPA == nil || localCandidateSHA != nil) ? DesktopLanguage.copy("Installation includes signing setup, pairing and, if needed, local Apple authentication provisioning and a first development certificate. On USB, the selected Apple ID session can be transferred if Zag Store has no accounts.") : ""))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        accountColumn
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .fixedSize(horizontal: false, vertical: true)
            if !installer.noticeLedger.notices.isEmpty {
                fullWidthNotices
                    .transition(reduceMotion ? .identity : .move(edge: .top).combined(with: .opacity))
            }
            Divider()
            HStack(spacing: 12) {
                Button {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .data]
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let url = panel.url { selectIPA(url) }
                } label: {
                    HStack(spacing: 12) {
                        if let encoded = importedApplication?.icon,
                           let data = Data(base64Encoded: encoded),
                           let image = NSImage(data: data) {
                            Image(nsImage: image).resizable().scaledToFit()
                                .frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
                        } else {
                            Image(systemName: "shippingbox.and.arrow.backward")
                                .font(.system(size: 23, weight: .medium))
                                .foregroundStyle(ZagPalette.blue)
                                .frame(width: 44, height: 44)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(importedApplication?.name ?? importedIPA?.lastPathComponent ?? DesktopLanguage.copy("Import an IPA"))
                                .font(.system(size: 18, weight: .semibold))
                                .lineLimit(1).truncationMode(.middle)
                            if let app = importedApplication {
                                Text([app.version.isEmpty ? nil : DesktopLanguage.copy("Version ") + DesktopLanguage.technical(app.version),
                                      app.bundle].compactMap { $0 }.joined(separator: " · "))
                                    .font(.system(size: 12)).foregroundStyle(muted).lineLimit(1)
                                Text(device.isAppleTV ? (tvInstallBlocker ?? DesktopLanguage.copy("Ready for Apple ID signing")) :
                                     (app.unreadableExtensions ?? 0) > 0 ? "Invalid extension metadata · Signing unavailable" :
                                     localCandidateSHA != nil ? "Local Zag Store build · Checksum required" :
                                     nativeDevelopment ? "Selected · Ready for Apple ID signing" : "Selected · Installation not enabled in this build")
                                    .font(.caption).foregroundStyle(muted)
                            } else {
                                Text(verbatim: DesktopLanguage.copy(inspectingIPA ? "Reading application metadata…" :
                                     importError ? "Choose another application package" :
                                     "Drag an IPA here or browse for an application package"))
                                    .font(.system(size: 12)).foregroundStyle(muted)
                            }
                        }
                        Spacer()
                        if importedIPA == nil {
                            Image(systemName: "plus.circle").font(.system(size: 22)).foregroundStyle(muted)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("o", modifiers: .command)
                .help(Text(verbatim: DesktopLanguage.copy("Import an IPA (⌘O)")))
                .onHover { inside in
                    if inside && !installer.busy && !completed { NSCursor.pointingHand.set() }
                    else { NSCursor.arrow.set() }
                }
                if importedIPA != nil {
                    Button(action: clearIPA) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 22)).foregroundStyle(muted)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
                    .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("Clear imported IPA")))
                    .help(Text(verbatim: DesktopLanguage.copy("Return to Zag Store installation")))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(surface.opacity(dropTargeted ? 1 : 0.55), in: RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: RefractionPalette.radius, style: .continuous).strokeBorder(ZagPalette.blue.opacity(dropTargeted ? 1 : 0.5),
                style: StrokeStyle(lineWidth: dropTargeted ? 2 : 1, dash: [5, 4])) }
            .disabled(installer.busy || completed)
            .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
                guard !installer.busy, !completed, providers.count == 1,
                      let provider = providers.first else { return false }
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url = (item as? URL) ?? (item as? Data).flatMap {
                        URL(dataRepresentation: $0, relativeTo: nil)
                    }
                    guard let url else { return }
                    Task { @MainActor in selectIPA(url) }
                }
                return true
            }
            if let app = importedApplication, localCandidateSHA == nil {
                DisclosureGroup(DesktopLanguage.copy("IPA Details & Signing Options"), isExpanded: $showImportedOptions) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(DesktopLanguage.copy("Original bundle: ") + DesktopLanguage.technical(app.bundle)).font(.caption).textSelection(.enabled)
                        if let minimum = app.minimumOS, !minimum.isEmpty {
                            Text(DesktopLanguage.copy("Minimum OS: ") + DesktopLanguage.technical(minimum)).font(.caption)
                        }
                        if let families = app.deviceFamilies, !families.isEmpty {
                            Text(DesktopLanguage.copy("Devices: ") + families.map { $0 == 1 ? "iPhone" : $0 == 2 ? "iPad" : "Apple TV" }.joined(separator: ", ")).font(.caption)
                        }
                        if let platforms = app.platforms, !platforms.isEmpty {
                            Text(DesktopLanguage.copy("Platform: ") + platforms.joined(separator: ", ")).font(.caption)
                        }
                        if let entitlements = app.entitlements {
                            DisclosureGroup(DesktopLanguage.copy("Original entitlements ({0})", arguments: [String(describing: entitlements.count)])) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(DesktopLanguage.copy("Read from the original executable; availability after signing depends on the new provisioning profile."))
                                        .font(.caption).foregroundStyle(muted)
                                    ForEach(entitlements, id: \.self) { key in
                                        Text(key).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                            Text(DesktopLanguage.copy("Original entitlements could not be inspected. Signing compatibility is not guaranteed."))
                                .font(.caption).foregroundStyle(muted)
                        }
                        if let extensions = app.extensions {
                            Text(DesktopLanguage.copy("Extensions: {0} · Preserved when compatible", arguments: [String(describing: extensions.count)])).font(.caption)
                            if !extensions.isEmpty {
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 3) {
                                        ForEach(extensions.indices, id: \.self) { index in
                                            Text(extensions[index]).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.frame(maxHeight: 100)
                            }
                        }
                        if let unreadable = app.unreadableExtensions, unreadable > 0 {
                            Text(DesktopLanguage.copy("{0} invalid or unreadable extension(s). Choose a valid IPA before signing.", arguments: [String(describing: unreadable)]))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(DesktopLanguage.copy("Installs separately using a protected, team-specific bundle identifier.")).font(.caption).foregroundStyle(.secondary)
                        if device.isAppleTV && app.platforms == ["AppleTVOS"] && nativeDevelopment &&
                            Bundle.main.object(forInfoDictionaryKey: "ZagTVOSAppExtensions") as? Bool == true &&
                            !(app.extensions ?? []).isEmpty {
                            Toggle(DesktopLanguage.copy("Remove all application extensions"), isOn: $importedCustomization.removeExtensions)
                            if importedCustomization.removeExtensions {
                                Text(DesktopLanguage.copy("Top Shelf and other extension features may stop working.")).font(.caption).foregroundStyle(attention)
                            } else {
                                Text(DesktopLanguage.copy("Extensions will be signed separately using their own App IDs and profiles.")).font(.caption).foregroundStyle(muted)
                            }
                        }
                        if nativeDevelopment && app.platforms != ["AppleTVOS"] {
                            TextField(DesktopLanguage.copy("Display name"), text: $importedCustomization.name)
                            HStack {
                                TextField(DesktopLanguage.copy("Version"), text: $importedCustomization.version).environment(\.layoutDirection, .leftToRight)
                                TextField(DesktopLanguage.copy("Build"), text: $importedCustomization.build).environment(\.layoutDirection, .leftToRight)
                            }
                            TextField(DesktopLanguage.copy("Instance identifier (optional)"), text: $importedCustomization.instance).environment(\.layoutDirection, .leftToRight)
                            Text(DesktopLanguage.copy("Use a different identifier to install another copy of this app. Zag Loader generates a protected bundle ID for each instance."))
                                .font(.caption2).foregroundStyle(.secondary)
                            if !(app.extensions ?? []).isEmpty {
                                Toggle(DesktopLanguage.copy("Remove all application extensions"), isOn: $importedCustomization.removeExtensions)
                                if importedCustomization.removeExtensions {
                                    Text(DesktopLanguage.copy("Widgets, sharing and other extension features may stop working.")).font(.caption).foregroundStyle(attention)
                                }
                            }
                            Toggle(DesktopLanguage.copy("Enable Finder file sharing"), isOn: $importedCustomization.fileSharing)
                            if !importedCustomization.valid {
                                Text(DesktopLanguage.copy("Enter a valid name, numeric version and build, and an optional instance identifier using letters, digits or hyphens.")).font(.caption).foregroundStyle(.secondary)
                            }
                            HStack {
                                Button(DesktopLanguage.copy("Reset to Original")) {
                                    importedCustomization = ImportedCustomization(app)
                                    presetMessage = nil
                                }
                                Spacer()
                                if let savedPreset {
                                    Button(DesktopLanguage.copy("Apply Preset")) {
                                        importedCustomization = savedPreset
                                        presetMessage = "Saved preset applied. Review the options before installing."
                                    }
                                    Button(DesktopLanguage.copy("Forget Preset")) {
                                        DesktopSigningPresets.remove(app)
                                        self.savedPreset = nil
                                        presetMessage = "Preset removed."
                                    }
                                }
                                Button(DesktopLanguage.copy("Save Preset")) {
                                    if DesktopSigningPresets.save(importedCustomization, for: app) {
                                        savedPreset = importedCustomization
                                        presetMessage = "Preset saved for this app version."
                                    } else {
                                        presetMessage = "Preset could not be saved. Remove an old preset or review the options."
                                    }
                                }.disabled(!importedCustomization.valid)
                            }
                            if let presetMessage {
                                Text(verbatim: DesktopLanguage.copy(presetMessage)).font(.caption).foregroundStyle(muted)
                            }
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .padding(.top, 6)
                }
                .disabled(installer.busy || completed)
            }
            Divider()
            DisclosureGroup(DesktopLanguage.copy("Advanced"), isExpanded: $showAdvanced) {
            if nativeDevelopment {
                RefractionNoticeCard(notice: .init(id: "development-build", scope: .operation, kind: .information,
                    title: "Development build", detail: "Existing pairing is not changed automatically.", dismissible: false), dismiss: {})
            }
            if nativeDevelopment {
                DisclosureGroup(DesktopLanguage.copy("Zag Store Rescue"), isExpanded: $showRecovery) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(DesktopLanguage.copy("Recover Signing Setup for an installed Personal Team copy without reinstalling or changing pairing."))
                            .font(.caption).foregroundStyle(muted)
                        Button(checkingRecovery ? DesktopLanguage.copy("Checking Installed Copies…") : DesktopLanguage.copy("Find Installed Zag Store")) {
                            findRecoveryCopies()
                        }
                        .disabled(installer.busy || installer.externalDeviceOperation || !device.ready || discoveryFailed)
                        if let recoveryMessage {
                            Text(verbatim: DesktopLanguage.copy(recoveryMessage)).font(.caption).foregroundStyle(muted)
                        }
                        if recoveryDeviceID == device.stableID && !recoveryCandidates.isEmpty {
                            Picker(DesktopLanguage.copy("Installed copy"), selection: $recoverySelection) {
                                Text(DesktopLanguage.copy("Select a copy")).tag("")
                                ForEach(recoveryCandidates) { app in
                                    Text(app.name + " · " + DesktopLanguage.technical(app.version) + " · " + DesktopLanguage.technical(String(app.id.suffix(10)))).tag(app.id)
                                }
                            }
                            Button(DesktopLanguage.copy("Resume Signing Setup")) { recoverSelectedCopy() }
                                .disabled(installer.busy || !device.ready || recoverySelection.isEmpty || discoveryFailed)
                        }
                    }
                }
                .disclosureGroupStyle(RefractionDisclosureStyle())
            }
            Button {
                openWindow(id: "installer-diagnostics")
            } label: {
                Label(DesktopLanguage.copy("Open Diagnostics"), systemImage: "terminal")
            }
            .buttonStyle(.plain)
            .modifier(RefractionHandCursor())
            }
            .disclosureGroupStyle(RefractionDisclosureStyle(prominent: true))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : desktopAnimation(duration: 0.28), value: installer.noticeLedger)
        .padding(24)
        }
        .disabled(fullUpdateTest || updates.updateSessionActive)
        if updates.updateSessionActive && !fullUpdateTest {
            Text(DesktopLanguage.copy("Finish the Zag Loader update before starting another operation."))
                .font(.caption).foregroundStyle(muted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        if fullUpdateTest {
            Text(DesktopLanguage.copy("Isolated full-app update test · device access and Apple ID operations disabled"))
                .font(.caption).foregroundStyle(attention)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        Divider()
            ZStack {
                HStack(spacing: 12) {
                HStack(spacing: 10) {
                    Button {
                        updates.checkNow(installerBusy: installer.busy)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
                            Text(updates.status == .available ? DesktopLanguage.copy("View Update") : DesktopLanguage.copy("Check for Updates"))
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .foregroundStyle(ZagPalette.blue)
                        .background(ZagPalette.blue.opacity(dark ? 0.10 : 0.06), in: Capsule())
                        .overlay { Capsule().strokeBorder(ZagPalette.blue.opacity(0.24), lineWidth: 1) }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .modifier(RefractionHandCursor(actionable: updates.canRequestCheck(installerBusy: installer.busy)))
                    .disabled(!updates.canRequestCheck(installerBusy: installer.busy))
                    HStack(spacing: 7) {
                        if updates.status == .checking {
                            ProgressView().controlSize(.small).frame(width: 16, height: 16)
                        } else {
                            Image(systemName: updates.status.symbol)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(updates.status == .current ? Color.green :
                                    (updates.status == .available ? ZagPalette.blue :
                                     (updates.status == .failed ? attention : muted)))
                                .accessibilityHidden(true)
                        }
                        Text(verbatim: DesktopLanguage.copy(updates.status.title))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(updates.status == .available ? ZagPalette.blue : muted)
                            .contentTransition(.opacity)
                            .help(DesktopLanguage.engineMessage(updates.statusDetail))
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: updates.status)
                if updates.preview != nil {
                    Text(DesktopLanguage.copy("Preview")).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(attention)
                        .help(Text(verbatim: DesktopLanguage.copy("Offline simulation; no update server is contacted.")))
                }
                Spacer(minLength: 16)
                footerDeviceStatus
                }
                HStack(spacing: 5) {
                    RefractionCommunityLink(title: "Zag Store website",
                        destination: URL(string: "https://zagstore.app")!, symbol: "globe")
                    RefractionCommunityLink(title: "Zag Loader on GitHub",
                        destination: URL(string: "https://github.com/zagstore/ZagLoader")!,
                        symbol: "chevron.left.forwardslash.chevron.right", artwork: "zloader-github")
                    RefractionCommunityLink(title: "Join the Zag Store Reddit Community",
                        destination: URL(string: "https://www.reddit.com/r/ZagStoreApp/")!,
                        symbol: "bubble.left.and.bubble.right", artwork: "zloader-reddit")
                    RefractionCommunityLink(title: "Join the Zag Store Discord",
                        destination: URL(string: "https://discord.zagstore.app")!,
                        symbol: "bubble.left.and.bubble.right", artwork: "zloader-discord")
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
        }
        .focusedSceneValue(\.zagDeviceCommands, deviceCommandContext)
        .task {
            guard !fullUpdateTest else { return }
            while !Task.isCancelled {
                await refreshDevices()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
        .frame(minWidth: 930, idealWidth: 1190, minHeight: 460, idealHeight: 800)
        .background { atmosphere.ignoresSafeArea() }
        .tint(ZagPalette.rgb(0x3a5ce8))
        .onAppear {
            #if ZLOADER_EXPERIMENTAL_COMPANION || ZLOADER_SWIFTUI_MENU_BACKGROUND
            let open = openWindow
            DesktopNotificationRouter.shared.installActions(review: {
                DispatchQueue.main.async {
                    NSApp.activate(ignoringOtherApps: true)
                    open(id: "zloader-main")
                }
            }, activity: {
                DispatchQueue.main.async {
                    NSApp.activate(ignoringOtherApps: true)
                    open(id: "zloader-activity")
                }
            })
            #endif
            if !["stable", "beta", "nightly"].contains(releaseChannel) { releaseChannel = "beta" }
            requestChannelCaption(releaseChannel)
            for channel in ["stable", "beta", "nightly"] where channel != releaseChannel {
                requestChannelCaption(channel)
            }
        }
        .onOpenURL { url in
            guard url.isFileURL, url.pathExtension.lowercased() == "ipa", !fullUpdateTest else { return }
            guard !installer.busy, !installer.externalDeviceOperation, !updates.blocksInstallerOperation, !completed else {
                installer.postNotice(.init(id: "ipa-open-busy", scope: .application, kind: .information,
                    title: "Finish the current operation", detail: "Open the IPA again after completing the current installation or update."))
                return
            }
            selectIPA(url)
        }
        .onChange(of: device.stableID) { _ in
            recoveryCandidates = []
            recoverySelection = ""
            recoveryDeviceID = nil
            recoveryMessage = nil
        }
        .onChange(of: releaseChannel) { channel in
            requestChannelCaption(channel)
        }
        .task(id: rememberedAppleIDs + "|" + String(installer.busy)) {
            guard !fullUpdateTest, !installer.busy else { return }
            let accounts = RememberedAccounts.decode(rememberedAppleIDs)
            guard let engine = Bundle.main.resourceURL?.appendingPathComponent("DesktopEngine") else { return }
            let rows = await Task.detached(priority: .utility) { LocalAppleSessionStatus.load(accounts: accounts, engine: engine) }.value
            guard !Task.isCancelled, !installer.busy else { return }
            guard let rows else {
                sessionStatusUnavailable = true
                return
            }
            var next: [String: LocalAppleSessionStatus] = [:]
            for row in rows where accounts.contains(where: { $0.caseInsensitiveCompare(row.account) == .orderedSame }) {
                next[row.account.lowercased()] = row
            }
            let unavailable = next.count != accounts.count
            if sessionStatusUnavailable != unavailable { sessionStatusUnavailable = unavailable }
            if localAppleSessions != next {
                withAnimation(selectionAnimation) { localAppleSessions = next }
            }
            // Publish only a genuinely different session snapshot, once.
            var confirmed = installer.confirmedAppleSessions
            for (key, row) in next where row.isSigned { confirmed[key] = row }
            if confirmed != installer.confirmedAppleSessions {
                installer.confirmedAppleSessions = confirmed
            }
        }
        .onChange(of: installer.savedAppleSession) { session in
            guard let session, session.isSigned else { return }
            var remembered = RememberedAccounts.decode(rememberedAppleIDs)
            let account = remembered.first(where: { $0.caseInsensitiveCompare(session.account) == .orderedSame }) ?? session.account
            // A saved-session event proves the user opted into persistence.
            if !remembered.contains(where: { $0.caseInsensitiveCompare(account) == .orderedSame }) {
                remembered.insert(account, at: 0)
                rememberedAppleIDs = RememberedAccounts.encode(remembered)
            }
            withAnimation(selectionAnimation) {
                localAppleSessions[account.lowercased()] = session
                preferredAccount = account
            }
        }
        .onChange(of: installer.signedInAccount) { account in
            guard let account else { return }
            let remembered = RememberedAccounts.decode(rememberedAppleIDs)
            selectAccount(remembered.first { $0.caseInsensitiveCompare(account) == .orderedSame })
        }
        .onChange(of: installer.signedOutAccount) { account in
            guard let account else { return }
            localAppleSessions[account.lowercased()] = LocalAppleSessionStatus(account: account, expires: nil, name: "")
            if forgetAfterSignOut == account {
                rememberedAppleIDs = RememberedAccounts.encode(RememberedAccounts.decode(rememberedAppleIDs).filter { $0.caseInsensitiveCompare(account) != .orderedSame })
                if preferredAccount == account { selectAccount(nil) }
            }
            forgetAfterSignOut = nil
        }
        .onChange(of: installer.appIDInventoryReady) { ready in
            if ready { showAppIDInventory = true }
        }
        .desktopInitialChange(of: devices) { rows in
            let summary = "\(rows.count) (USB: \(rows.filter { $0.usb }.count), Wi-Fi: \(rows.filter { $0.wifi }.count))"
            if installer.diagnosticDeviceCounts != summary { installer.diagnosticDeviceCounts = summary }
        }
        .desktopInitialChange(of: device) { selected in
            let summary = "USB trust verified: \(selected.trusted)\nDeveloper Mode verified: \(selected.ready)"
            if installer.diagnosticConnectionSummary != summary { installer.diagnosticConnectionSummary = summary }
        }
        .desktopInitialChange(of: sessionStatusUnavailable) { unavailable in
            let summary = "Session status readback: \(unavailable ? "unavailable" : "available")"
            if installer.diagnosticSessionSummary != summary { installer.diagnosticSessionSummary = summary }
        }
        .sheet(item: $localChecksumRequest, onDismiss: finishLocalChecksum) { request in
            RefractionStandardDialog(title: "Verify Local Build",
                detail: "Enter the SHA-256 supplied independently by the build producer.",
                symbol: "checkmark.shield", primary: "Continue", secondary: "Use Official", checksum: true) { choice, digest in
                    guard localChecksumRequest?.id == request.id else { return }
                    if choice == 0, digest.range(of: #"^[0-9a-fA-F]{64}$"#, options: .regularExpression) != nil {
                        approvedLocalChecksum = (request.url, digest)
                    } else if choice == 1 {
                        approvedLocalChecksum = (request.url, "official")
                    } else {
                        approvedLocalChecksum = nil
                    }
                    localChecksumRequest = nil
                }
        }
        .sheet(isPresented: $showPairingManager, onDismiss: performPairingAction) {
            pairingManagerSheet()
        }
        .sheet(isPresented: $showCertificates, onDismiss: {
            guard requestPortalCertificates else { return }
            requestPortalCertificates = false
            installer.begin(upgrade: false, team: "", certificatesOnly: true, reuseSession: activeReusableSession)
        }) {
            LocalCertificateManager(openPortal: {
                requestPortalCertificates = true
                showCertificates = false
            })
        }
        .onChange(of: installer.certificateInventoryReady) { ready in
            if ready { showPortalCertificates = true }
        }
        .sheet(isPresented: $showPortalCertificates, onDismiss: {
            guard let snapshot = pendingCertificateImport else { return }
            pendingCertificateImport = nil
            let export = pendingCertificateExport
            pendingCertificateExport = nil
            let revoke = pendingCertificateRevoke
            pendingCertificateRevoke = nil
            selectAccount(snapshot.account)
            installer.begin(upgrade: false, team: "", certificatesOnly: true, certificateImport: snapshot, certificateExport: export, certificateRevoke: revoke, reuseSession: reusableSession(for: snapshot.account))
        }) {
            if let snapshot = installer.portalCertificateSnapshot {
                PortalCertificateManager(snapshot: snapshot, importIdentity: {
                    pendingCertificateImport = snapshot
                    showPortalCertificates = false
                }, exportIdentity: { row, destination in
                    pendingCertificateImport = snapshot
                    pendingCertificateExport = (row.id, destination)
                    showPortalCertificates = false
                }, revokeIdentity: { row in
                    pendingCertificateImport = snapshot
                    pendingCertificateRevoke = row.id
                    showPortalCertificates = false
                })
            }
        }
        .sheet(isPresented: $showInstalledApps) {
            if let inventoryDevice { DesktopInstalledAppsView(device: inventoryDevice, installer: installer, updates: updates) }
        }
        .sheet(isPresented: Binding(get: { forgetConfirmationAccount != nil }, set: { if !$0 { forgetConfirmationAccount = nil } })) {
            RefractionStandardDialog(title: "Sign Out & Forget",
                detail: DesktopAccountMenu.forgetConfirmation + "\n\n" + (forgetConfirmationAccount ?? ""),
                symbol: "person.crop.circle.badge.xmark", primary: "Sign Out & Forget", destructive: true) { choice, _ in
                    let account = forgetConfirmationAccount
                    forgetConfirmationAccount = nil
                    guard choice == 0, let account else { return }
                    forgetAfterSignOut = account
                    installer.begin(upgrade: false, team: "", signOut: account)
                }
        }
        .sheet(isPresented: Binding(get: { pairingExportResult != nil }, set: { if !$0 { pairingExportResult = nil } })) {
            RefractionStandardDialog(title: "Device Pairing", detail: pairingExportResult ?? "",
                symbol: "link", primary: "OK", cancel: nil) { _, _ in pairingExportResult = nil }
        }
        .sheet(isPresented: $showDeviceDetails) {
            VStack(alignment: .leading, spacing: 16) {
                RefractionDialogHeader(title: "Device Information", detail: "Connection diagnostics", symbol: devices.first(where: { $0.stableID == inspectedDeviceID })?.isAppleTV == true ? "appletv" : "info.circle")
                if let item = devices.first(where: { $0.stableID == inspectedDeviceID }), !discoveryFailed {
                    Text(verbatim: item.title).font(.title2.bold())
                    Text(verbatim: item.localizedDetail).foregroundStyle(.secondary)
                    LabeledContent(DesktopLanguage.copy("USB"), value: item.usb ? DesktopLanguage.copy("Available") : DesktopLanguage.copy("Not detected"))
                    LabeledContent(item.isAppleTV ? DesktopLanguage.copy("Network") : DesktopLanguage.copy("Wi-Fi"), value: item.wifi ? (item.isAppleTV ? DesktopLanguage.copy("Reachable") : DesktopLanguage.copy("Available")) : DesktopLanguage.copy("Not detected"))
                    LabeledContent(DesktopLanguage.copy("Trust"), value: item.trusted ? DesktopLanguage.copy("Verified") : DesktopLanguage.copy("Not verified"))
                    if item.isAppleTV {
                        LabeledContent(DesktopLanguage.copy("Platform"), value: "tvOS")
                        LabeledContent(DesktopLanguage.copy("Pairing"), value: item.trusted ? DesktopLanguage.copy("Authenticated") : DesktopLanguage.copy("Saved · Not verified"))
                        LabeledContent(DesktopLanguage.copy("Power state"), value: "Not reported")
                    } else {
                        LabeledContent(DesktopLanguage.copy("Developer Mode"), value: item.developerModeRequired ? DesktopLanguage.copy("Required") : item.ready ? DesktopLanguage.copy("Verified") : DesktopLanguage.copy("Not verified"))
                    }
                    if let id = item.udid {
                        Text(DesktopLanguage.copy("UDID: ") + DesktopLanguage.technical(id)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                    if !item.isAppleTV && item.trusted && item.usb
                        && (item.modelIdentifier?.hasPrefix("iPhone") == true || item.modelIdentifier?.hasPrefix("iPad") == true) {
                        Button(DesktopLanguage.copy("Show Developer Mode")) { prepareDeveloperMode(item) }
                            .buttonStyle(RefractionQuietButtonStyle())
                            .disabled(discoveryFailed || discoveringDevices || installer.busy
                                      || installer.externalDeviceOperation || updates.blocksInstallerOperation)
                        if developerModePreparationDevice == item.stableID, let message = developerModePreparation {
                            Text(DesktopLanguage.copy(message)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if item.developerModeRequired {
                        Text(DesktopLanguage.copy("Enable Developer Mode in Settings → Privacy & Security on your device, then restart and confirm."))
                            .font(.caption).foregroundStyle(.secondary)
                    } else if !item.trusted && !item.isAppleTV {
                        Text(DesktopLanguage.copy("Unlock the device, connect by USB and accept Trust This Computer if prompted."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(DesktopLanguage.copy("Device not currently verified. Reconnect it and check again."))
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button(DesktopLanguage.copy("Check Again")) { Task { await refreshDevices() } }
                        .buttonStyle(RefractionQuietButtonStyle())
                        .modifier(RefractionHandCursor())
                        .disabled(discoveringDevices || installer.busy || installer.externalDeviceOperation || updates.blocksInstallerOperation)
                    Spacer()
                    RefractionCancelLink(title: "Done") { showDeviceDetails = false }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .modifier(RefractionDialogChrome())
        }
        .sheet(isPresented: $showAppIDInventory) {
            appIDInventorySheet
        }
        .sheet(item: $appleTVPairingDialog) { model in
            DesktopTVFlowSheet(model: model, close: { appleTVPairingDialog = nil })
        }
        .sheet(item: $installer.prompt) { prompt in
            let persistentCombined = prompt.secure && prompt.message == "Apple ID session credentials: "
            let combinedPrompt = persistentCombined || (prompt.secure && prompt.message == "Apple ID credentials: ")
            let sessionPrompt = persistentCombined || prompt.message == "Apple ID session: "
            let candidateKey = reply.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let canReuseSession = (installer.confirmedAppleSessions[candidateKey] ?? localAppleSessions[candidateKey])?.isSigned == true
            let accountPrompt = prompt.message == "Apple ID: " || combinedPrompt || sessionPrompt
            let passwordPrompt = prompt.message == "Apple ID password: "
            let certificatePassword = ["PKCS#12 password: ", "New PKCS#12 export password: ", "Confirm PKCS#12 export password: "].contains(prompt.message) && prompt.secure
            let verificationPrompt = prompt.secure && prompt.message == "Apple verification code: "
            let verificationOptions = prompt.secure && prompt.message.hasPrefix("Apple verification options:")
            if !prompt.secure && prompt.message.hasPrefix("Apple certificate replacement:\n") {
                CertificateReplacementSheet(prompt: prompt, answer: { installer.answer($0) }, cancel: { installer.cancel() })
                    .id(prompt.id)
            } else if !prompt.secure && ["Apple development certificate choice: ", "Apple development certificate recovery: ", "Apple pending certificate recovery: ", "Apple pending certificate retry: ", "Existing development certificate (.p12): "].contains(where: { prompt.message == $0 || prompt.message == $0 + "No matching exportable key on this Mac." || prompt.message == "Apple development certificate recovery: protected legacy key" }) {
                CertificateRecoverySheet(prompt: prompt, answer: { installer.answer($0) }, cancel: { installer.cancel() })
                    .id(prompt.id)
            } else if verificationPrompt || verificationOptions {
                AppleVerificationSheet(prompt: prompt, answer: { installer.answer($0) },
                                       cancel: { installer.cancel() })
                    .id(prompt.id)
            } else {
            VStack(alignment: .leading, spacing: 16) {
                RefractionDialogHeader(title: DesktopConfirmation.title(message: prompt.message, secure: prompt.secure,
                                                                     confirmation: prompt.confirmation, scope: installer.promptScope),
                                       detail: "Zag Loader",
                                       symbol: accountPrompt || passwordPrompt ? "apple.logo" : (prompt.secure ? "lock.shield" : "checkmark.shield"))
                if prompt.confirmation == "AUTO-RECOVER" {
                    Label(DesktopLanguage.copy("Recover existing installation"), systemImage: "arrow.clockwise.circle")
                        .font(.headline)
                } else if prompt.confirmation == "AUTO-UPGRADE" {
                    Label(DesktopLanguage.copy("Update existing installation"), systemImage: "arrow.up.circle")
                        .font(.headline)
                }
                Text(verbatim: certificatePassword ? DesktopLanguage.engineMessage(prompt.message.trimmingCharacters(in: .whitespacesAndNewlines)) : (accountPrompt ? DesktopLanguage.copy("Apple ID") : (passwordPrompt ? DesktopLanguage.copy("Password") : DesktopLanguage.engineMessage(prompt.message))))
                    .font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if prompt.secure && !combinedPrompt {
                    HStack {
                        if passwordPrompt && revealPassword {
                            TextField(DesktopLanguage.copy("Password"), text: $reply).focused($promptFocused)
                        } else {
                            SecureField(passwordPrompt || certificatePassword ? DesktopLanguage.copy("Password") : DesktopLanguage.copy("Enter securely"), text: $reply).focused($promptFocused)
                        }
                        if passwordPrompt {
                            Button { revealPassword.toggle() } label: {
                                Image(systemName: revealPassword ? "eye.slash" : "eye")
                            }.buttonStyle(.plain).modifier(RefractionHandCursor()).accessibilityLabel(revealPassword ? DesktopLanguage.copy("Hide password") : DesktopLanguage.copy("Show password"))
                        }
                    }.modifier(RefractionFieldChrome(focused: promptFocused))
                } else if prompt.confirmation == nil {
                    TextField(accountPrompt ? DesktopLanguage.copy("name@example.com") : DesktopLanguage.copy("Response"), text: $reply).environment(\.layoutDirection, .leftToRight)
                        .focused($promptFocused).modifier(RefractionFieldChrome(focused: promptFocused))
                    if accountPrompt {
                        let accounts = RememberedAccounts.decode(rememberedAppleIDs)
                        if !accounts.isEmpty {
                            Menu(DesktopLanguage.copy("Choose remembered Apple ID")) {
                                ForEach(accounts, id: \.self) { account in
                                    Button(account) { reply = account; rememberAccount = true }
                                }
                                Divider()
                                Button(DesktopLanguage.copy("Use another Apple ID")) { reply = ""; rememberAccount = installer.signingInAppleID; promptFocused = true }
                            }
                            .modifier(RefractionHandCursor())
                        }
                        if combinedPrompt {
                            Text(DesktopLanguage.copy("Password")).font(.system(size: 15, weight: .semibold))
                            HStack {
                                if revealPassword {
                                    TextField(DesktopLanguage.copy("Password"), text: $combinedPassword).focused($combinedPasswordFocused)
                                } else {
                                    SecureField(DesktopLanguage.copy("Password"), text: $combinedPassword).focused($combinedPasswordFocused)
                                }
                                Button { revealPassword.toggle() } label: {
                                    Image(systemName: revealPassword ? "eye.slash" : "eye")
                                }.buttonStyle(.plain).modifier(RefractionHandCursor()).accessibilityLabel(revealPassword ? DesktopLanguage.copy("Hide password") : DesktopLanguage.copy("Show password"))
                            }.modifier(RefractionFieldChrome(focused: combinedPasswordFocused))
                        }
                        Toggle(sessionPrompt ? DesktopLanguage.copy("Keep me signed in on this Mac") : DesktopLanguage.copy("Remember this Apple ID on this Mac"), isOn: $rememberAccount)
                            .modifier(RefractionHandCursor())
                        Text(sessionPrompt ? DesktopLanguage.copy("Save the expiring developer session in Keychain. Turning this off removes any saved session for this account. Your password is never saved.") : DesktopLanguage.copy("Only the account identifier is saved, never your password.")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(spacing: 12) {
                    Button(DesktopLanguage.copy(prompt.action ?? "Continue")) {
                        var answer = prompt.confirmation ?? reply
                        if accountPrompt {
                            let account = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                            var accounts = RememberedAccounts.decode(rememberedAppleIDs)
                            accounts.removeAll { $0.caseInsensitiveCompare(account) == .orderedSame }
                            if rememberAccount && !account.isEmpty && account.utf8.count <= 320 {
                                accounts.insert(account, at: 0)
                            }
                            rememberedAppleIDs = RememberedAccounts.encode(accounts)
                            rememberedAppleID = ""
                        }
                        if sessionPrompt {
                            let fields: [String: Any] = persistentCombined
                                ? ["email": reply, "password": combinedPassword, "keep": rememberAccount]
                                : ["email": reply, "keep": rememberAccount]
                            guard let data = try? JSONSerialization.data(withJSONObject: fields),
                                  let encoded = String(data: data, encoding: .utf8) else { return }
                            answer = encoded
                        } else if combinedPrompt {
                            guard let data = try? JSONSerialization.data(withJSONObject: ["email": reply, "password": combinedPassword]),
                                  let encoded = String(data: data, encoding: .utf8),
                                  encoded.count <= 2048,
                                  let wire = try? JSONSerialization.data(withJSONObject: ["value": encoded]),
                                  wire.count < 4096 else { return }
                            answer = encoded
                        }
                        combinedPassword = ""
                        reply = "" // Do not retain passwords in UI state
                        installer.answer(answer)
                    }
                    .buttonStyle(RefractionSealButtonStyle())
                    .modifier(RefractionHandCursor())
                    .keyboardShortcut(prompt.confirmation == "REVOKE-CERTIFICATE" ? nil : .defaultAction)
                    .disabled(prompt.confirmation == nil && (reply.isEmpty || (combinedPrompt && combinedPassword.isEmpty && !(persistentCombined && canReuseSession && rememberAccount))))
                    RefractionCancelLink(title: "Cancel") {
                        reply = ""
                        combinedPassword = ""
                        revealPassword = false
                        installer.cancel()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }
            .modifier(RefractionDialogChrome())
            .onAppear {
                if !rememberedAppleID.isEmpty {
                    var accounts = RememberedAccounts.decode(rememberedAppleIDs)
                    if !accounts.contains(where: { $0.caseInsensitiveCompare(rememberedAppleID) == .orderedSame }) {
                        accounts.insert(rememberedAppleID, at: 0)
                    }
                    rememberedAppleIDs = RememberedAccounts.encode(accounts)
                    rememberedAppleID = ""
                }
                let selected = preferredAccount.flatMap { account in
                    RememberedAccounts.decode(rememberedAppleIDs).contains(account) ? account : nil
                }
                reply = accountPrompt ? (selected ?? "") : ""
                rememberAccount = accountPrompt && (sessionPrompt || selected != nil || installer.signingInAppleID)
                revealPassword = false
                promptFocused = true
            }
            .onDisappear { reply = ""; combinedPassword = ""; revealPassword = false }
            .interactiveDismissDisabled()
            }
        }
    }
}

private struct DesktopExpiryApp: Decodable, Sendable, Equatable {
    let bundle: String
    let expires: Int?
    let can_refresh: Bool
    let verified: Bool
    let owner: String?
    var expiry: Date? { expires.map { Date(timeIntervalSince1970: Double($0)) } }
}

private struct DesktopExpiryResponse: Decodable, Sendable {
    let udid: String
    let apps: [DesktopExpiryApp]
}

private struct DesktopMaintenanceDevice: Identifiable, Sendable, Equatable {
    let device: WiredDevice
    let apps: [DesktopExpiryApp]
    let available: Bool
    var id: String { device.stableID }
    var renewable: [String] { apps.filter { $0.verified && $0.can_refresh }.map(\.bundle) }
    var expiring: Int { apps.filter { $0.verified && ($0.expiry.map { $0.timeIntervalSinceNow <= 172800 } ?? false) }.count }
    var verifiedCount: Int { apps.filter(\.verified).count }
    var nextExpiry: Date? { apps.filter(\.verified).compactMap(\.expiry).min() }
    var eligible: Bool { available && !renewable.isEmpty && renewable.count <= 256 && Set(renewable).count == renewable.count }
}

@MainActor
private final class DesktopMaintenance: ObservableObject {
    #if ZLOADER_SWIFTUI_MENU_MANUAL
    static let manualPreview = DesktopMaintenance()
    #endif
    @Published private(set) var devices: [DesktopMaintenanceDevice] = []
    @Published private(set) var running = false
    @Published private(set) var status = "Not checked yet"
    private weak var installer: InstallerController?
    private weak var updates: InstallerUpdates?
    private var timer: Timer?
    private let defaults = UserDefaults.standard
    private var attempts: [String: Double] = [:]

    private func attemptKey(device: String, bundle: String) -> String {
        SHA256.hash(data: Data((device + "|" + bundle).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static var supported: Bool {
        !fullUpdateTest && Bundle.main.object(forInfoDictionaryKey: "ZagEngineBundled") as? Bool == true &&
        Bundle.main.object(forInfoDictionaryKey: "ZagNativeInstallDevelopment") as? Bool == true
    }

    var blocked: Bool {
        running || installer?.busy != false || installer?.externalDeviceOperation != false ||
        updates?.blocksInstallerOperation != false || NSApp.modalWindow != nil || RefractionModal.isPresenting
    }

    func connect(installer: InstallerController, updates: InstallerUpdates) {
        self.installer = installer
        self.updates = updates
    }

    func start(installer: InstallerController, updates: InstallerUpdates) {
        connect(installer: installer, updates: updates)
        guard Self.supported, timer == nil else { return }
        attempts = defaults.dictionary(forKey: "zLoader.automaticRefreshAttempts") as? [String: Double] ?? [:]
        // The app-level coordinator survives closing the main window.
        let timer = Timer(timeInterval: 900, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check(automatic: true) }
        }
        timer.tolerance = 60
        // Do not fire maintenance while AppKit is tracking a menu or modal.
        RunLoop.main.add(timer, forMode: .default)
        self.timer = timer
        // The foreground window owns startup. Never contend with its initial
        // device discovery, Keychain readback or updater launch check.
    }

    private func acquire() -> Bool {
        guard Self.supported, !blocked, let installer, let updates else { return false }
        running = true
        installer.externalDeviceOperation = true
        installer.busy = true
        updates.setInstallerBusy(true)
        return true
    }

    private func release() {
        running = false
        installer?.externalDeviceOperation = false
        installer?.busy = false
        updates?.setInstallerBusy(false)
    }

    private var backgroundEnabled: Bool {
        defaults.bool(forKey: "zLoader.automaticRefresh.v2") ||
        defaults.bool(forKey: "zLoader.expiryNotifications.v2") ||
        defaults.bool(forKey: "zLoader.backgroundInventory.v1")
    }

    func check(automatic: Bool) {
        // Inventory-only opt-in does not authorize renewal or notifications.
        guard !automatic || (backgroundEnabled && !NSApp.isActive) else { return }
        guard acquire() else { return }
        status = "Checking devices…"
        Task {
            defer { release() }
            guard let found = await DesktopDiscovery.shared.scan() else {
                devices = []
                status = "Device discovery unavailable"
                return
            }
            var next: [DesktopMaintenanceDevice] = []
            var seen = Set<String>()
            let hours = defaults.integer(forKey: "zLoader.refreshHours.v2")
            let threshold = [12, 24, 48].contains(hours) ? hours : 24
            let timestamp = Date().timeIntervalSince1970
            attempts = attempts.filter { timestamp - $0.value < 86400 }
            var renewedCount = 0
            var unconfirmedCount = 0
            for device in found where !device.isAppleTV && device.trusted && !device.stableID.isEmpty {
                // Stop starting new unattended operations as soon as the user
                // returns or disables all background features.
                if automatic && (NSApp.isActive || !backgroundEnabled) { break }
                guard seen.insert(device.stableID).inserted else { continue }
                guard var inventory = await Task.detached(priority: .utility, operation: {
                    DeviceManagement.expiryInventory(device)
                }).value else {
                    next.append(.init(device: device, apps: [], available: false))
                    continue
                }
                if automatic && defaults.bool(forKey: "zLoader.automaticRefresh.v2") && !NSApp.isActive {
                    let due = inventory.apps.filter { app in
                        let key = attemptKey(device: device.stableID, bundle: app.bundle)
                        return app.verified && app.can_refresh &&
                            (app.expiry.map { $0.timeIntervalSinceNow <= Double(threshold * 3600) } ?? false) &&
                            timestamp - (attempts[key] ?? 0) >= 21600
                    }.map(\.bundle)
                    if !due.isEmpty {
                        for bundle in due { attempts[attemptKey(device: device.stableID, bundle: bundle)] = timestamp }
                        let retained = attempts.sorted { $0.value > $1.value }.prefix(512)
                        defaults.set(Dictionary(uniqueKeysWithValues: retained.map { ($0.key, $0.value) }), forKey: "zLoader.automaticRefreshAttempts")
                        status = "Refreshing expiring apps…"
                        let response = await Task.detached(priority: .utility) {
                            DeviceManagement.renew(device, bundles: due, dueHours: threshold)
                        }.value
                        let renewed = response?.results.filter { $0.status == "renewed" }.count ?? 0
                        let skipped = response?.results.filter { $0.status == "skipped" }.count ?? 0
                        let unconfirmed = response?.results.filter { $0.status == "unconfirmed" }.count ?? due.count
                        renewedCount += renewed
                        unconfirmedCount += unconfirmed
                        DesktopActivityLog.record(title: "Automatic Refresh", detail: DesktopLanguage.copy("{0} refreshed · {1} skipped · {2} unconfirmed", arguments: [String(describing: renewed), String(describing: skipped), String(describing: unconfirmed)]))
                        guard let updated = await Task.detached(priority: .utility, operation: {
                            DeviceManagement.expiryInventory(device)
                        }).value else {
                            next.append(.init(device: device, apps: [], available: false))
                            continue
                        }
                        inventory = updated
                    }
                }
                next.append(.init(device: device, apps: inventory.apps, available: true))
            }
            if devices != next { devices = next }
            status = renewedCount > 0 || unconfirmedCount > 0 ?
                DesktopLanguage.copy("{0} refreshed · {1} unconfirmed", arguments: [String(describing: renewedCount), String(describing: unconfirmedCount)]) :
                DesktopLanguage.copy("Checked {0}", arguments: [String(describing: Date().formatted(date: .omitted, time: .shortened))])
            if timer != nil && defaults.bool(forKey: "zLoader.expiryNotifications.v2") {
                await notifyExpirations(next)
            }
        }
    }

    func refresh(_ item: DesktopMaintenanceDevice) { Task { await refreshSelected([item]) } }

    func refreshAll() {
        let snapshot = devices.filter(\.eligible)
        Task { await refreshSelected(snapshot) }
    }

    private func refreshSelected(_ snapshot: [DesktopMaintenanceDevice]) async {
        guard !blocked, !snapshot.isEmpty, Set(snapshot.map(\.id)).count == snapshot.count,
              snapshot.allSatisfy({ item in
                  item.eligible && devices.contains(where: { $0 == item })
              }) else { return }
        let count = snapshot.reduce(0) { $0 + $1.renewable.count }
        let decision = await RefractionModal.ask(title: snapshot.count == 1
                ? DesktopLanguage.copy("Refresh apps on {0}?", arguments: [String(describing: snapshot[0].device.title)]) : DesktopLanguage.copy("Refresh apps on {0} devices?", arguments: [String(describing: snapshot.count)]),
            detail: DesktopLanguage.copy("Up to {0} verified apps with saved original Apple ID sessions will be attempted. Applications will not be reinstalled.", arguments: [String(describing: count)]),
            symbol: "arrow.clockwise", primary: "Refresh All")
        guard decision.choice == 0, !blocked, snapshot.allSatisfy({ devices.contains($0) }), acquire() else { return }
        status = "Refreshing apps…"
        Task {
            defer { release() }
            var renewed = 0, skipped = 0, unconfirmed = 0
            var next = devices
            for item in snapshot {
                let device = item.device
                let bundles = item.renewable
                // Reuse exact-device, original-owner renewal validation.
                let response = await Task.detached(priority: .userInitiated) {
                    DeviceManagement.renew(device, bundles: bundles)
                }.value
                if let response {
                    renewed += response.results.filter { $0.status == "renewed" }.count
                    skipped += response.results.filter { $0.status == "skipped" }.count
                    unconfirmed += response.results.filter { $0.status == "unconfirmed" }.count
                } else {
                    unconfirmed += bundles.count
                }
                let updated = await Task.detached(priority: .utility) {
                    DeviceManagement.expiryInventory(device)
                }.value
                next = next.map { $0.id == item.id ? .init(device: device, apps: updated?.apps ?? [], available: updated != nil) : $0 }
            }
            if devices != next { devices = next }
            status = DesktopLanguage.copy("{0} refreshed · {1} skipped · {2} unconfirmed", arguments: [String(describing: renewed), String(describing: skipped), String(describing: unconfirmed)])
            DesktopActivityLog.record(title: "Refresh All · menu bar", detail: status)
        }
    }

    private func notifyExpirations(_ rows: [DesktopMaintenanceDevice]) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard defaults.bool(forKey: "zLoader.expiryNotifications.v2"),
              settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        var ledger = defaults.dictionary(forKey: "zLoader.expiryNoticeLedger") as? [String: Double] ?? [:]
        let timestamp = Date().timeIntervalSince1970
        ledger = ledger.filter { timestamp - $0.value < 14 * 86400 }
        var keys: [String] = []
        var expired = false
        for item in rows {
            for app in item.apps where app.verified {
                guard let expiry = app.expiry else { continue }
                let remaining = expiry.timeIntervalSinceNow
                guard remaining <= 172800 else { continue }
                let stage = remaining <= 0 ? "expired" : remaining <= 86400 ? "24h" : "48h"
                let identity = item.id + "|" + app.bundle + "|" + String(app.expires ?? 0) + "|" + stage
                let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
                if ledger[key] == nil { keys.append(key); expired = expired || remaining <= 0 }
            }
        }
        guard !keys.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = DesktopLanguage.copy("Zag Loader · App expiration")
        content.body = expired ? DesktopLanguage.copy("One or more verified apps have expired. Open Zag Loader to review refresh options.") :
            DesktopLanguage.copy("{0} verified app expiration warning(s). Open Zag Loader to review and refresh.", arguments: [String(describing: keys.count)])
        content.categoryIdentifier = "ZLOADER_EXPIRY"
        // The action opens the review window, never writes to a device directly.
        let request = UNNotificationRequest(identifier: "zloader-expiry-" + UUID().uuidString,
                                            content: content, trigger: nil)
        do {
            try await center.add(request)
            for key in keys { ledger[key] = timestamp }
            let retained = ledger.sorted { $0.value > $1.value }.prefix(512)
            defaults.set(Dictionary(uniqueKeysWithValues: retained.map { ($0.key, $0.value) }), forKey: "zLoader.expiryNoticeLedger")
        } catch { /* No successful delivery request: leave warnings eligible. */ }
    }
}

private struct DesktopActivityEntry: Codable, Identifiable {
    let id: UUID
    let date: Date
    let title: String
    let detail: String
}

@MainActor
private enum DesktopActivityLog {
    static let key = "zLoader.activityHistory.v1"
    static func decode(_ data: Data) -> [DesktopActivityEntry] {
        guard data.count <= 128 * 1024 else { return [] }
        return (try? JSONDecoder().decode([DesktopActivityEntry].self, from: data)) ?? []
    }
    static func record(title: String, detail: String) {
        guard !fullUpdateTest else { return }
        let defaults = UserDefaults.standard
        var rows = decode(defaults.data(forKey: key) ?? Data())
        rows.insert(.init(id: UUID(), date: .now, title: String(title.prefix(120)), detail: String(detail.prefix(120))), at: 0)
        if let data = try? JSONEncoder().encode(Array(rows.prefix(100))) {
            defaults.set(data, forKey: key)
        }
    }
}

private struct DesktopActivityWindow: View {
    @AppStorage("zLoader.activityHistory.v1") private var data = Data()
    @State private var confirmClear = false
    @Environment(\.colorScheme) private var scheme

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        VStack(alignment: .leading, spacing: 12) {
            RefractionDialogHeader(title: "Activity", detail: "Local installation and refresh history", symbol: "clock.arrow.circlepath")
            let entries = DesktopActivityLog.decode(data)
            if entries.isEmpty {
                desktopEmptyState(DesktopLanguage.copy("No activity yet"), systemImage: "clock.arrow.circlepath")
            } else {
                List(entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: DesktopLanguage.copy(entry.title)).font(.headline)
                        Text(verbatim: DesktopLanguage.engineMessage(entry.detail)).font(.caption).foregroundStyle(.secondary)
                        Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
            HStack {
                Text(DesktopLanguage.copy("Last 100 results · Stored only on this Mac")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(DesktopLanguage.copy("Clear History…"), role: .destructive) { confirmClear = true }
                    .modifier(RefractionHandCursor()).disabled(entries.isEmpty)
            }
        }.padding(20).frame(minWidth: 460, minHeight: 360)
        .background { RefractionPalette(dark: scheme == .dark).atmosphere.ignoresSafeArea() }
        .sheet(isPresented: $confirmClear) {
            RefractionStandardDialog(title: "Clear local activity history?",
                detail: "Remove the installation and refresh history stored on this Mac.",
                symbol: "trash", primary: "Clear History", destructive: true, defaultPrimary: false) { choice, _ in
                    if choice == 0 { data = Data() }
                    confirmClear = false
                }
        }
    }
}

@MainActor
private final class DesktopNotificationRouter {
    static let shared = DesktopNotificationRouter()
    private var openReview: (() -> Void)?
    var openActivity: (() -> Void)?
    var operationActive: (() -> Bool)?
    private var reviewPending = false
    private var activityPending = false

    func installActions(review: @escaping () -> Void, activity: @escaping () -> Void) {
        openReview = review
        openActivity = activity
        if reviewPending {
            reviewPending = false
            self.review()
        }
        if activityPending {
            activityPending = false
            self.activity()
        }
    }

    func activity() {
        if let openActivity { openActivity() } else { activityPending = true }
    }

    func review() {
        if let openReview { openReview() } else { reviewPending = true }
    }
}


// BEGIN ZAG LOADER ANALYTICS
@MainActor
private enum ZagLoaderAnalytics {
    private static let defaults = UserDefaults.standard
    private static let consentKey = "zagLoader.analytics.consent.v1"
    private static let clientKey = "zagLoader.analytics.client.v1"

    private static var worker: Task<Void, Never>?

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private static var enabled: Bool {
        Bundle.main.object(
            forInfoDictionaryKey: "ZagLoaderAnalyticsEnabled"
        ) as? Bool == true
    }

    private static var consented: Bool {
        defaults.string(forKey: consentKey) == "allowed"
    }

    private static var client: String {
        if let value = defaults.string(forKey: clientKey) {
            return value
        }

        let value = UUID().uuidString
            .replacingOccurrences(of: "-", with: "")
            .lowercased()

        defaults.set(value, forKey: clientKey)
        return value
    }

    private static var queue: URL? {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }

        let directory = base
            .appendingPathComponent("ZagLoaderAnalytics-v1")

        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            return directory
        } catch {
            return nil
        }
    }

    private static var version: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "1.0.0"
    }

    private static var build: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion"
        ) as? String ?? "1"
    }

    private static var macOS: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    private static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    static var engineEnvironment: [String: String] {
        guard enabled, consented, let queue else { return [:] }

        return [
            "ZAG_LOADER_ANALYTICS_QUEUE": queue.path,
            "ZAG_LOADER_ANALYTICS_CLIENT": client,
            "ZAG_LOADER_ANALYTICS_VERSION": version,
            "ZAG_LOADER_ANALYTICS_BUILD": build,
            "ZAG_LOADER_ANALYTICS_MACOS": macOS,
            "ZAG_LOADER_ANALYTICS_ARCH": architecture
        ]
    }

    private static func enqueueMilestone(_ event: String) {
        guard enabled, consented, let queue else { return }

        let key = "zagLoader.analytics.queued." + event

        guard !defaults.bool(forKey: key) else { return }

        let payload: [String: String] = [
            "event": event,
            "client_id": client,
            "operation_id": client,
            "signing_method": "unknown",
            "loader_version": version,
            "loader_build": build,
            "store_version": "",
            "macos_version": macOS,
            "architecture": architecture
        ]

        guard let data = try? JSONSerialization.data(
            withJSONObject: payload
        ) else { return }

        let file = queue.appendingPathComponent(
            UUID().uuidString + ".json"
        )

        do {
            try data.write(to: file, options: .atomic)
            defaults.set(true, forKey: key)
        } catch {
            // Analytics must never interfere with the app.
        }
    }

    private static func observedInApplications() -> Bool {
        let path = Bundle.main.bundleURL
            .resolvingSymlinksInPath()
            .standardizedFileURL.path

        let personal = FileManager.default
            .homeDirectoryForCurrentUser.path + "/Applications/"

        return path.hasPrefix("/Applications/") ||
               path.hasPrefix(personal)
    }


    // BEGIN ZAG ANALYTICS PRIVACY CONTROL

    static func configurePrivacy() async {
        guard enabled else { return }

        let response = await RefractionModal.ask(title: "Anonymous Usage Statistics",
            detail: consented
                ? "Sharing is currently enabled. You can stop sharing at any time."
                : "Sharing is currently disabled. You can help improve Zag Loader by sharing anonymous usage statistics.",
            symbol: "hand.raised", primary: "Share Statistics", secondary: "Don't Share",
            defaultPrimary: false).choice
        if response == 0 {
            defaults.set("allowed", forKey: consentKey)
            await start()

        } else if response == 1 {
            defaults.set("declined", forKey: consentKey)

            if let queue {
                let files = (
                    try? FileManager.default.contentsOfDirectory(
                        at: queue,
                        includingPropertiesForKeys: nil
                    )
                ) ?? []

                for file in files where file.pathExtension == "json" {
                    try? FileManager.default.removeItem(at: file)
                }
            }

            defaults.removeObject(
                forKey: "zagLoader.analytics.queued.loader_first_launch"
            )

            defaults.removeObject(
                forKey: "zagLoader.analytics.queued.loader_installed"
            )
        }
    }

    static var available: Bool { enabled }

    // END ZAG ANALYTICS PRIVACY CONTROL

    static func start() async {
        guard enabled else { return }

        if defaults.string(forKey: consentKey) == nil {
            let response = await RefractionModal.ask(title: "Share anonymous usage statistics?",
                detail: "Help improve Zag Loader by sharing anonymous download, installation and activation statistics. Apple IDs, device identifiers, credentials and pairing files are never collected.",
                symbol: "hand.raised", primary: "Share Statistics", secondary: "Don't Share",
                cancel: nil, defaultPrimary: false).choice
            guard response == 0 || response == 1 else { return }

            defaults.set(
                response == 0 ? "allowed" : "declined",
                forKey: consentKey
            )
        }

        guard consented else { return }

        enqueueMilestone("loader_first_launch")

        if observedInApplications() {
            enqueueMilestone("loader_installed")
        }

        guard worker == nil else { return }

        worker = Task { @MainActor in
            while !Task.isCancelled {
                await flush()

                try? await Task.sleep(
                    nanoseconds: 30_000_000_000
                )
            }

            worker = nil
        }
    }

    private static func flush() async {
        guard enabled, consented, let queue,
              let endpoint = URL(
                string: "https://zagstore.app/wp-json/zag-analytics/v1/loader"
              )
        else { return }

        let files = (
            try? FileManager.default.contentsOfDirectory(
                at: queue,
                includingPropertiesForKeys: nil
            )
        ) ?? []

        for file in files.sorted(
            by: { $0.lastPathComponent < $1.lastPathComponent }
        ).prefix(10) {
            guard consented, !Task.isCancelled else { return }
            guard file.pathExtension == "json" else { continue }

            guard let data = try? Data(contentsOf: file),
                  data.count <= 2048
            else {
                try? FileManager.default.removeItem(at: file)
                continue
            }

            var request = URLRequest(url: endpoint)

            request.httpMethod = "POST"
            request.httpBody = data

            request.setValue(
                "application/json",
                forHTTPHeaderField: "Content-Type"
            )

            do {
                let (body, response) = try await session.data(
                    for: request
                )

                if let http = response as? HTTPURLResponse,
                   [400, 413, 422].contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: file)
                    continue
                }

                guard let http = response as? HTTPURLResponse,
                      http.statusCode == 200,
                      let object = try? JSONSerialization
                          .jsonObject(with: body) as? [String: Any],
                      object["accepted"] as? Bool == true
                else { return }

                try? FileManager.default.removeItem(at: file)
            } catch {
                // Preserve the queue for a subsequent retry.
                return
            }
        }
    }
}
// END ZAG LOADER ANALYTICS

@MainActor
private final class DesktopAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !fullUpdateTest else { return }
        Task { @MainActor in
            await ZagLoaderAnalytics.start()
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let review = UNNotificationAction(identifier: "REVIEW_EXPIRATIONS", title: DesktopLanguage.copy("Review & Refresh"), options: [.foreground])
        center.setNotificationCategories([UNNotificationCategory(identifier: "ZLOADER_EXPIRY", actions: [review], intentIdentifiers: [])])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           didReceive response: UNNotificationResponse) async {
        let isExpiry = response.notification.request.content.categoryIdentifier == "ZLOADER_EXPIRY"
        let review = response.actionIdentifier == "REVIEW_EXPIRATIONS" || response.actionIdentifier == UNNotificationDefaultActionIdentifier
        guard isExpiry, review else { return }
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            DesktopNotificationRouter.shared.review()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if DesktopNotificationRouter.shared.operationActive?() == true { return .terminateCancel }
        return .terminateNow
    }
}

private struct DesktopMaintenanceMenu: View {
    @ObservedObject var maintenance: DesktopMaintenance
    @ObservedObject var installer: InstallerController
    @Environment(\.openWindow) private var openWindow

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Button(DesktopLanguage.copy("Open Zag Loader")) {
            NSApp.activate(ignoringOtherApps: true)
            DesktopNotificationRouter.shared.review()
        }
        Divider()
        Text(verbatim: DesktopLanguage.engineMessage(maintenance.status))
        if maintenance.devices.isEmpty {
            Text(DesktopLanguage.copy("No checked devices"))
        }
        ForEach(maintenance.devices) { item in
            Menu(item.device.title) {
                Text(item.available ? DesktopLanguage.copy("{0} expiring within 48 hours", arguments: [String(describing: item.expiring)]) : DesktopLanguage.copy("Expiry inventory unavailable"))
                Button(DesktopLanguage.copy("Refresh All ({0})", arguments: [String(describing: item.renewable.count)])) { maintenance.refresh(item) }
                    .disabled(maintenance.blocked || item.renewable.isEmpty)
            }
        }
        Button(DesktopLanguage.copy("Check Devices Now")) { maintenance.check(automatic: false) }
            .disabled(maintenance.blocked || !DesktopMaintenance.supported)
        Divider()
        Button(DesktopLanguage.copy("Activity…")) { NSApp.activate(ignoringOtherApps: true); openWindow(id: "zloader-activity") }
        if #available(macOS 14, *) {
            SettingsLink { Text(DesktopLanguage.copy("Settings…")) }
        } else {
            Button(DesktopLanguage.copy("Settings…")) {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        }
        Button(DesktopLanguage.copy("Quit Zag Loader")) { NSApp.terminate(nil) }.disabled(installer.busy || installer.externalDeviceOperation)
    }
}

private struct InstallerBackgroundSettingsView: View {
    // Share the scene's one visibility binding; do not independently observe
    // UserDefaults from both the scene and its Settings view.
    var menuVisibility: Binding<Bool>? = nil
    @AppStorage("zLoader.backgroundInventory.v1") private var backgroundInventory = false
    @AppStorage("zLoader.automaticRefresh.v2") private var automaticRefresh = false
    @AppStorage("zLoader.expiryNotifications.v2") private var expiryNotifications = false
    @AppStorage("zLoader.refreshHours.v2") private var refreshHours = 24
    @AppStorage("zLoader.menuBar") private var menuBar = false
    @State private var loginMessage: String?
    @State private var loginStatus = SMAppService.Status.notRegistered
    @State private var loginChanging = false
    private var installed: Bool {
        !fullUpdateTest && Bundle.main.bundleURL.standardizedFileURL.path == "/Applications/zLoader.app"
    }

    @MainActor private func changeLogin() async {
        guard installed, !loginChanging else { return }
        loginChanging = true
        defer { loginChanging = false; loginStatus = SMAppService.mainApp.status }
        do {
            if loginStatus == .enabled || loginStatus == .requiresApproval {
                try await SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            loginMessage = nil
        } catch {
            loginMessage = "Could not change login item (code \((error as NSError).code))."
        }
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Form {
            Section(DesktopLanguage.copy("App Refresh")) {
                Toggle(DesktopLanguage.copy("Keep menu-bar app inventory up to date"), isOn: $backgroundInventory)
                    .disabled(!DesktopMaintenance.supported)
                Toggle(DesktopLanguage.copy("Automatically refresh expiring apps"), isOn: $automaticRefresh)
                    .disabled(!DesktopMaintenance.supported)
                Picker(DesktopLanguage.copy("Refresh before expiry"), selection: $refreshHours) {
                    Text(DesktopLanguage.copy("12 hours")).tag(12)
                    Text(DesktopLanguage.copy("24 hours")).tag(24)
                    Text(DesktopLanguage.copy("48 hours")).tag(48)
                }.disabled(!automaticRefresh || !DesktopMaintenance.supported)
                Text(DesktopLanguage.copy("Checks every 15 minutes while Zag Loader is running in the background. Only verified apps with their original saved Apple ID session are eligible. No password prompts or reinstallations."))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(DesktopLanguage.copy("Notify before apps expire"), isOn: $expiryNotifications)
                    .disabled(!DesktopMaintenance.supported)
                    .onChange(of: expiryNotifications) { enabled in
                        guard enabled, DesktopMaintenance.supported else { return }
                        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) }
                    }
            }
            Section(DesktopLanguage.copy("System Integration")) {
                #if ZLOADER_EXPERIMENTAL_COMPANION
                Toggle(DesktopLanguage.copy("Show Zag Loader in the menu bar"), isOn: $menuBar).disabled(fullUpdateTest)
                #else
                if let menuVisibility {
                    Toggle(DesktopLanguage.copy("Show Zag Loader in the menu bar"), isOn: menuVisibility).disabled(fullUpdateTest)
                    Text(DesktopLanguage.copy("Background refresh can continue while Zag Loader is running, even if its menu icon is hidden."))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(DesktopLanguage.copy("The SwiftUI menu bar is always visible in this stability candidate."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                #endif
                LabeledContent(DesktopLanguage.copy("Launch at Login"), value: loginStatus == .enabled ? DesktopLanguage.copy("Enabled") : loginStatus == .requiresApproval ? DesktopLanguage.copy("Approval required") : DesktopLanguage.copy("Disabled"))
                Button(loginStatus == .enabled || loginStatus == .requiresApproval ? DesktopLanguage.copy("Remove Login Item") : DesktopLanguage.copy("Enable Launch at Login")) {
                    Task { await changeLogin() }
                }.disabled(!installed || loginChanging)
                if !installed {
                    Text(DesktopLanguage.copy("Install zLoader at /Applications/zLoader.app to enable its login item. Temporary candidates are not registered."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if loginStatus == .requiresApproval {
                    Button(DesktopLanguage.copy("Open Login Items Settings")) { SMAppService.openSystemSettingsLoginItems() }
                }
                if let loginMessage { Text(verbatim: DesktopLanguage.copy(loginMessage)).font(.caption).foregroundStyle(.secondary) }
            }
        }.formStyle(.grouped)
        .onAppear { if installed { loginStatus = SMAppService.mainApp.status } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if installed { loginStatus = SMAppService.mainApp.status }
        }
    }
}

private struct InstallerGeneralSettingsView: View {
    @AppStorage("zLoader.completionNotifications") private var notifications = false
    @State private var requesting = false
    @State private var authorization: UNAuthorizationStatus?
    @State private var notificationMessage: String?
    @State private var alertEnabled = false

    private var permitted: Bool {
        authorization == .authorized || authorization == .provisional
    }

    @MainActor private func refreshPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorization = settings.authorizationStatus
        alertEnabled = settings.alertSetting == .enabled
    }

    @MainActor private func requestPermission() async {
        requesting = true
        defer { requesting = false }
        notificationMessage = nil
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            await refreshPermission()
            if !permitted {
                notificationMessage = "macOS has not granted notification permission."
            } else if !alertEnabled {
                notificationMessage = "Enable notification alerts for Zag Loader in System Settings."
            }
        } catch {
            let failure = error as NSError
            // Report a safe diagnostic code, never account information or raw logs.
            notificationMessage = "Permission request failed (code \(failure.code)). This development build may need a stable signed application identity."
            await refreshPermission()
        }
    }

    @MainActor private func sendTest() async {
        let content = UNMutableNotificationContent()
        content.title = DesktopLanguage.copy("Zag Loader")
        content.body = DesktopLanguage.copy("Completion notifications are working.")
        let request = UNNotificationRequest(identifier: "zloader-notification-test",
            content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false))
        do {
            try await UNUserNotificationCenter.current().add(request)
            notificationMessage = "Test scheduled for five seconds from now. Switch to another app."
        } catch {
            notificationMessage = "Could not schedule test notification (code \((error as NSError).code))."
        }
    }

    private var permissionTitle: String {
        guard let authorization else { return "Checking…" }
        switch authorization {
        case .notDetermined: return "Not requested"
        case .denied: return "Denied by macOS"
        case .authorized: return alertEnabled ? "Allowed" : "Alerts disabled"
        case .provisional: return "Quiet delivery"
        default: return "Unavailable"
        }
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Form {
            DesktopLanguageSettings()
            Section(DesktopLanguage.copy("Notifications")) {
                Toggle(DesktopLanguage.copy("Notify when an operation finishes"), isOn: Binding(
                    get: { notifications }, set: { enabled in
                        // Store the user's preference independently of system authorization.
                        notifications = enabled
                        notificationMessage = nil
                        if enabled {
                            Task { await requestPermission() }
                        }
                    }))
                    .disabled(requesting || fullUpdateTest)
                LabeledContent(DesktopLanguage.copy("macOS permission"), value: fullUpdateTest ? DesktopLanguage.copy("Isolated test") : permissionTitle)
                if notifications && !permitted && !fullUpdateTest {
                    Button(DesktopLanguage.copy("Request Permission")) {
                        Task { await requestPermission() }
                    }.disabled(requesting)
                }
                if notifications && (!permitted || !alertEnabled) && !fullUpdateTest {
                    Button(DesktopLanguage.copy("Open Notification Settings")) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                }
                if notifications && permitted && !fullUpdateTest {
                    Button(DesktopLanguage.copy("Send Test Notification")) {
                        Task { await sendTest() }
                    }.disabled(requesting)
                }
                Text(DesktopLanguage.copy("Only when Zag Loader is in the background. No Apple ID or device details are shown. macOS permission is required for delivery."))
                    .font(.caption).foregroundStyle(.secondary)
                if let notificationMessage {
                    Text(verbatim: DesktopLanguage.copy(notificationMessage)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section(DesktopLanguage.copy("Keyboard Shortcuts")) {
                LabeledContent(DesktopLanguage.copy("Import IPA"), value: "⌘O")
                LabeledContent(DesktopLanguage.copy("Refresh devices"), value: "⌘R")
                LabeledContent(DesktopLanguage.copy("Clear imported IPA"), value: "⇧⌘Delete")
                ForEach(DesktopDeviceCommand.allCases) { command in
                    if let hint = command.hint {
                        LabeledContent { Text(verbatim: hint) } label: { Text(verbatim: DesktopLanguage.copy(command.title)) }
                    }
                }
            }
            Section(DesktopLanguage.copy("About")) {
                LabeledContent(DesktopLanguage.copy("Product"), value: "Zag Loader")
                Link(DesktopLanguage.copy("Zag Store website"), destination: URL(string: "https://zagstore.app")!)
            }
        }.formStyle(.grouped)
        .task {
            guard !fullUpdateTest else { return }
            await refreshPermission()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard !fullUpdateTest else { return }
            Task { await refreshPermission() }
        }
    }
}

private struct InstallerAppearanceSettingsView: View {
    @AppStorage("zLoader.appearance") private var appearance = DesktopAppearance.system.rawValue

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Form {
            Section(DesktopLanguage.copy("Appearance")) {
                Picker(DesktopLanguage.copy("Theme"), selection: $appearance) {
                    ForEach(DesktopAppearance.allCases) { value in
                        Text(verbatim: DesktopLanguage.copy(value.title)).tag(value.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                Text(DesktopLanguage.copy("System follows your Mac’s appearance."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}

private struct InstallerAccountSettingsView: View {
    @AppStorage("rememberedAppleIDs") private var rememberedAppleIDs = "[]"

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Form {
            Section(DesktopLanguage.copy("Apple ID")) {
                let accounts = RememberedAccounts.decode(rememberedAppleIDs)
                Text(DesktopLanguage.copy("{0} remembered Apple IDs", arguments: [String(describing: accounts.count)]))
                Text(DesktopLanguage.copy("Manage saved developer sessions in the main Apple IDs panel. Use Sign Out or Sign Out & Forget to remove the local Keychain session. Signing certificates and installed apps are preserved."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}

private struct InstallerAdvancedSettingsView: View {

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Form {
            Section(DesktopLanguage.copy("Build and security")) {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
                Text(DesktopLanguage.copy("Zag Loader · Version {0} ({1})", arguments: [String(describing: version), String(describing: build)]))
                Link(DesktopLanguage.copy("Zag Store website"), destination: URL(string: "https://zagstore.app")!)
                Button(DesktopLanguage.copy("Third-party acknowledgements…")) {
                    if let resources = Bundle.main.resourceURL {
                        let notices = resources.appendingPathComponent("ThirdPartyNotices", isDirectory: true)
                        if FileManager.default.fileExists(atPath: notices.path) {
                            NSWorkspace.shared.open(notices)
                        }
                    }
                }
                Text(DesktopLanguage.copy("Development candidate: third-party licence review is not yet complete."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}

// The companion scene graph is deliberately excluded from recovery/launch builds
// until it passes an independent GUI responsiveness test. Preferences alone
// cannot remove a SwiftUI scene from the graph.
#if ZLOADER_EXPERIMENTAL_COMPANION
@main
struct ZagLoaderApp: App {
    @AppStorage(DesktopLanguage.preferenceKey) private var language = DesktopLanguage.en.rawValue
    @NSApplicationDelegateAdaptor(DesktopAppDelegate.self) private var appDelegate
    @StateObject private var installer = InstallerController()
    @StateObject private var updates = InstallerUpdates()
    @StateObject private var maintenance = DesktopMaintenance()
    @AppStorage("zLoader.menuBar") private var menuBar = false
    @AppStorage("zLoader.appearance") private var appearance = DesktopAppearance.system.rawValue
    @MainActor private func applyAppearance() {
        (DesktopAppearance(rawValue: appearance) ?? .system).apply()
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some Scene {
        let _ = translationLanguagePreference
        let _ = translationRevision
        WindowGroup(DesktopLanguage.copy("Zag Loader"), id: "zloader-main") {
            InstallerView(updates: updates, installer: installer)
                .task {
                    // Translation updates wait for signing, installation and pairing to finish.
                    DesktopTranslationUpdates.shared.operationActive = { [weak installer] in
                        installer?.busy == true || installer?.externalDeviceOperation == true
                    }
                    await DesktopTranslationUpdates.shared.checkOnLaunch()
                }
                .desktopInitialChange(of: appearance) { _ in applyAppearance() }
                .onAppear {
                    installer.updateOperationBlocked = { [weak updates] in updates?.blocksInstallerOperation == true }
                    updates.checkOnLaunchIfAllowed(installerBusy: installer.busy)
                    maintenance.start(installer: installer, updates: updates)
                    DesktopNotificationRouter.shared.operationActive = { [weak installer] in
                        installer?.busy == true || installer?.externalDeviceOperation == true
                    }

                }
                .onChange(of: installer.busy) { busy in
                    updates.setInstallerBusy(busy)
                    if !busy { updates.checkOnLaunchIfAllowed(installerBusy: false) }
                    if !busy { DesktopTranslationUpdates.shared.applyPendingIfIdle() }
                }
                .onChange(of: installer.externalDeviceOperation) { active in
                    if !active { DesktopTranslationUpdates.shared.applyPendingIfIdle() }
                }
                .onChange(of: updates.canCheckForUpdates) { ready in
                    if ready { updates.checkOnLaunchIfAllowed(installerBusy: installer.busy) }
                }
                .onChange(of: updates.updateSessionActive) { active in
                    if !active {
                        installer.clearNotice("update-in-progress")
                        updates.checkOnLaunchIfAllowed(installerBusy: installer.busy)
                    }
                }
                .sheet(isPresented: $updates.showingUnavailable) {
                    RefractionStandardDialog(title: "Desktop updates coming soon",
                        detail: "The Zag Loader update service is not configured in this development build. No update check was performed.",
                        symbol: "arrow.down.circle", primary: "OK", cancel: nil) { _, _ in updates.showingUnavailable = false }
                }
                .sheet(isPresented: $updates.showingPreviewUpdate) {
                    RefractionStandardDialog(title: "Update available · Preview",
                        detail: "This is a simulated update to version 0.2.1 (9). No archive will be downloaded or installed.",
                        symbol: "arrow.down.circle", primary: "OK", cancel: nil) { _, _ in updates.showingPreviewUpdate = false }
                }
                .environment(\.locale, DesktopLanguage.locale(for: language))
                .environment(\.layoutDirection, DesktopLanguage.layoutDirection(for: language))
        }
        .defaultSize(width: 1190, height: 800)
        .windowResizability(.contentMinSize)
        .commands {
            DesktopDeviceCommands()
            CommandGroup(after: .appSettings) {
                Button(DesktopLanguage.copy("Reload Translations")) { DesktopLanguage.reloadTranslations() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appInfo) {
                Button(DesktopLanguage.copy("About Zag Loader")) {
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
                    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
                    Task { @MainActor in
                        _ = await RefractionModal.ask(title: "Zag Loader",
                            detail: "Version \(version) (\(build))\n\nInstall Zag Store using your own Apple ID.\nhttps://zagstore.app",
                            symbol: "info.circle", cancel: nil)
                    }
                }
            }
            CommandGroup(after: .appInfo) {
                if ZagLoaderAnalytics.available {
                    Button(DesktopLanguage.copy("Analytics Privacy…")) {
                        Task { @MainActor in
                            await ZagLoaderAnalytics.configurePrivacy()
                        }
                    }
                    .disabled(installer.busy || installer.externalDeviceOperation)
                }
                Button(DesktopLanguage.copy("Activity…")) { DesktopNotificationRouter.shared.activity() }
                Button(DesktopLanguage.copy("Check for Updates…")) {
                    updates.checkNow(installerBusy: installer.busy)
                }
                .disabled(!updates.canRequestCheck(installerBusy: installer.busy))
            }
        }

        MenuBarExtra(isInserted: Binding(
            get: { menuBar && !fullUpdateTest }, set: { menuBar = $0 })) {
            DesktopMaintenanceMenu(maintenance: maintenance, installer: installer)
        } label: {
            Image(nsImage: RefractionZagMenuBarMark.image())
                .renderingMode(.template)
                .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("Zag Loader")))
        }

        Window(DesktopLanguage.copy("Zag Loader Activity"), id: "zloader-activity") {
            DesktopActivityWindow()
                .environment(\.locale, DesktopLanguage.locale(for: language))
                .environment(\.layoutDirection, DesktopLanguage.layoutDirection(for: language))
        }
        .defaultSize(width: 560, height: 460)

        Window(DesktopLanguage.copy("Zag Loader Diagnostics"), id: "installer-diagnostics") {
            InstallerDiagnosticsWindow(installer: installer)
                .environment(\.locale, DesktopLanguage.locale(for: language))
                .environment(\.layoutDirection, DesktopLanguage.layoutDirection(for: language))
        }
        .defaultSize(width: 760, height: 500)

        Settings {
            TabView {
                InstallerGeneralSettingsView()
                    .tabItem { Label(DesktopLanguage.copy("General"), systemImage: "gearshape") }
                InstallerAppearanceSettingsView()
                    .tabItem { Label(DesktopLanguage.copy("Appearance"), systemImage: "circle.lefthalf.filled") }
                InstallerBackgroundSettingsView()
                    .tabItem { Label(DesktopLanguage.copy("Background"), systemImage: "clock.arrow.circlepath") }
                InstallerAccountSettingsView()
                    .tabItem { Label(DesktopLanguage.copy("Apple IDs"), systemImage: "person.crop.circle") }
                InstallerUpdateSettingsView(updates: updates, installer: installer)
                    .tabItem { Label(DesktopLanguage.copy("Updates"), systemImage: "arrow.triangle.2.circlepath") }
                InstallerAdvancedSettingsView()
                    .tabItem { Label(DesktopLanguage.copy("Advanced"), systemImage: "slider.horizontal.3") }
            }
            .frame(width: 600, height: 460)
            .environment(\.locale, DesktopLanguage.locale(for: language))
            .environment(\.layoutDirection, DesktopLanguage.layoutDirection(for: language))
            .desktopInitialChange(of: appearance) { _ in applyAppearance() }
        }
    }
}

#else
#if ZLOADER_SWIFTUI_MENU_TEST
// The manual preview adds only a local menu observer. Do not observe the
// installer or updater from the scene graph, start timers, or use modal alerts
// from a tracking menu.
#if ZLOADER_SWIFTUI_MENU_MANUAL
private struct DesktopManualMenu: View {
    @ObservedObject var maintenance: DesktopMaintenance
    @Environment(\.openWindow) private var openWindow

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Button(DesktopLanguage.copy("Open Zag Loader")) {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "zloader-main")
        }
        Divider()
        Text(verbatim: DesktopLanguage.engineMessage(maintenance.status))
        if maintenance.devices.isEmpty {
            Text(DesktopLanguage.copy("No checked devices"))
        }
        ForEach(maintenance.devices) { item in
            Menu {
                Text(item.available ? DesktopLanguage.copy("{0} verified apps · {1} expiring within 48 hours", arguments: [String(describing: item.verifiedCount), String(describing: item.expiring)]) : DesktopLanguage.copy("Expiry inventory unavailable"))
                if let expiry = item.nextExpiry {
                    Text(DesktopLanguage.copy("Next expiry: ") + DesktopLanguage.technical(expiry.formatted(date: .abbreviated, time: .shortened)))
                }
                Text(DesktopLanguage.copy("{0} eligible for renewal", arguments: [String(describing: item.renewable.count)]))
                Button(DesktopLanguage.copy("Refresh All ({0})", arguments: [String(describing: item.renewable.count)])) {
                    // Leave AppKit menu tracking before presenting confirmation.
                    DispatchQueue.main.async {
                        NSApp.activate(ignoringOtherApps: true)
                        maintenance.refresh(item)
                    }
                }
                .disabled(maintenance.running || !item.eligible)
            } label: {
                Label(item.device.title + (item.available ? DesktopLanguage.copy(" · {0} apps", arguments: [String(describing: item.verifiedCount)]) : ""),
                      systemImage: item.device.modelIdentifier?.hasPrefix("iPad") == true ? "ipad" : "iphone")
            }
        }
        Button {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                maintenance.refreshAll()
            }
        } label: {
            Label(DesktopLanguage.copy("Refresh All Devices"), systemImage: "arrow.clockwise")
        }
        .disabled(maintenance.running || !maintenance.devices.contains(where: \.eligible))
        Button(DesktopLanguage.copy("Check Devices Now")) {
            // Return from menu tracking before publishing operation state.
            DispatchQueue.main.async { maintenance.check(automatic: false) }
        }
        .disabled(maintenance.running || !DesktopMaintenance.supported)
        Divider()
        Button(DesktopLanguage.copy("Activity…")) {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "zloader-activity")
            }
        }
        Button(DesktopLanguage.copy("Diagnostics…")) {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "installer-diagnostics")
        }
    }
}

#endif

private struct DesktopIsolatedMenu: View {
    @Environment(\.openWindow) private var openWindow

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Button(DesktopLanguage.copy("Open Zag Loader")) {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "zloader-main")
        }
        Divider()
        Button(DesktopLanguage.copy("Diagnostics…")) {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "installer-diagnostics")
        }
        Text(DesktopLanguage.copy("Menu bar compatibility test"))
    }
}
#endif
@main
struct ZagLoaderApp: App {
    @AppStorage(DesktopLanguage.preferenceKey) private var language = DesktopLanguage.en.rawValue
    #if ZLOADER_SWIFTUI_MENU_BACKGROUND
    @NSApplicationDelegateAdaptor(DesktopAppDelegate.self) private var appDelegate
    #endif
    @StateObject private var installer = InstallerController()
    @StateObject private var updates = InstallerUpdates()
    @AppStorage("zLoader.appearance") private var appearance = DesktopAppearance.system.rawValue
    #if ZLOADER_SWIFTUI_MENU_VISIBILITY
    @State private var menuVisible = UserDefaults.standard.object(forKey: "zLoader.menuBar.visibility.v2") as? Bool ?? true

    private var menuVisibility: Binding<Bool> {
        Binding(get: { menuVisible }, set: { visible in
            guard menuVisible != visible else { return }
            menuVisible = visible
            UserDefaults.standard.set(visible, forKey: "zLoader.menuBar.visibility.v2")
        })
    }
    #endif
    @MainActor private func applyAppearance() {
        (DesktopAppearance(rawValue: appearance) ?? .system).apply()
    }

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some Scene {
        let _ = translationLanguagePreference
        let _ = translationRevision
        WindowGroup(DesktopLanguage.copy("Zag Loader"), id: "zloader-main") {
            InstallerView(updates: updates, installer: installer)
                .task {
                    // Translation updates wait for signing, installation and pairing to finish.
                    DesktopTranslationUpdates.shared.operationActive = { [weak installer] in
                        installer?.busy == true || installer?.externalDeviceOperation == true
                    }
                    await DesktopTranslationUpdates.shared.checkOnLaunch()
                }
                .desktopInitialChange(of: appearance) { _ in applyAppearance() }
                .onAppear {
                    installer.updateOperationBlocked = { [weak updates] in updates?.blocksInstallerOperation == true }
                    #if ZLOADER_SWIFTUI_MENU_BACKGROUND
                    DesktopMaintenance.manualPreview.start(installer: installer, updates: updates)
                    DesktopNotificationRouter.shared.operationActive = { [weak installer] in
                        installer?.busy == true || installer?.externalDeviceOperation == true
                    }
                    #elseif ZLOADER_SWIFTUI_MENU_MANUAL
                    DesktopMaintenance.manualPreview.connect(installer: installer, updates: updates)
                    #endif
                    updates.checkOnLaunchIfAllowed(installerBusy: installer.busy)
                }
                .onChange(of: installer.busy) { busy in
                    updates.setInstallerBusy(busy)
                    if !busy { updates.checkOnLaunchIfAllowed(installerBusy: false) }
                    if !busy { DesktopTranslationUpdates.shared.applyPendingIfIdle() }
                }
                .onChange(of: installer.externalDeviceOperation) { active in
                    if !active { DesktopTranslationUpdates.shared.applyPendingIfIdle() }
                }
                .onChange(of: updates.canCheckForUpdates) { ready in
                    if ready { updates.checkOnLaunchIfAllowed(installerBusy: installer.busy) }
                }
                .onChange(of: updates.updateSessionActive) { active in
                    if !active {
                        installer.clearNotice("update-in-progress")
                        updates.checkOnLaunchIfAllowed(installerBusy: installer.busy)
                    }
                }
                .sheet(isPresented: $updates.showingUnavailable) {
                    RefractionStandardDialog(title: "Desktop updates coming soon",
                        detail: "The Zag Loader update service is not configured in this development build. No update check was performed.",
                        symbol: "arrow.down.circle", primary: "OK", cancel: nil) { _, _ in updates.showingUnavailable = false }
                }
                .sheet(isPresented: $updates.showingPreviewUpdate) {
                    RefractionStandardDialog(title: "Update available · Preview",
                        detail: "This is a simulated update to version 0.2.1 (9). No archive will be downloaded or installed.",
                        symbol: "arrow.down.circle", primary: "OK", cancel: nil) { _, _ in updates.showingPreviewUpdate = false }
                }
                .environment(\.locale, DesktopLanguage.locale(for: language))
                .environment(\.layoutDirection, DesktopLanguage.layoutDirection(for: language))
        }
        .defaultSize(width: 1190, height: 800)
        .windowResizability(.contentMinSize)
        .commands {
            DesktopDeviceCommands()
            CommandGroup(after: .appSettings) {
                Button(DesktopLanguage.copy("Reload Translations")) { DesktopLanguage.reloadTranslations() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appInfo) {
                Button(DesktopLanguage.copy("About Zag Loader")) {
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
                    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
                    Task { @MainActor in
                        _ = await RefractionModal.ask(title: "Zag Loader",
                            detail: "Version \(version) (\(build))\n\nInstall Zag Store using your own Apple ID.\nhttps://zagstore.app",
                            symbol: "info.circle", cancel: nil)
                    }
                }
            }
            CommandGroup(after: .appInfo) {
                if ZagLoaderAnalytics.available {
                    Button(DesktopLanguage.copy("Analytics Privacy…")) {
                        Task { @MainActor in
                            await ZagLoaderAnalytics.configurePrivacy()
                        }
                    }
                    .disabled(installer.busy || installer.externalDeviceOperation)
                }
                Button(DesktopLanguage.copy("Check for Updates…")) {
                    updates.checkNow(installerBusy: installer.busy)
                }
                .disabled(!updates.canRequestCheck(installerBusy: installer.busy))
            }
        }

        #if ZLOADER_SWIFTUI_MENU_VISIBILITY
        MenuBarExtra(isInserted: menuVisibility) {
            DesktopManualMenu(maintenance: DesktopMaintenance.manualPreview)
        } label: {
            Image(nsImage: RefractionZagMenuBarMark.image())
                .renderingMode(.template)
                .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("Zag Loader")))
        }
        .menuBarExtraStyle(.menu)
        #elseif ZLOADER_SWIFTUI_MENU_MANUAL
        // Keep the same static insertion used in the responsive isolation
        // candidate. Test the observer independently of AppStorage/scene updates.
        MenuBarExtra {
            DesktopManualMenu(maintenance: DesktopMaintenance.manualPreview)
        } label: {
            Image(nsImage: RefractionZagMenuBarMark.image())
                .renderingMode(.template)
                .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("Zag Loader")))
        }
        .menuBarExtraStyle(.menu)
        #elseif ZLOADER_SWIFTUI_MENU_TEST
        MenuBarExtra {
            DesktopIsolatedMenu()
        } label: {
            Image(nsImage: RefractionZagMenuBarMark.image())
                .renderingMode(.template)
                .accessibilityLabel(Text(verbatim: DesktopLanguage.copy("Zag Loader")))
        }
        .menuBarExtraStyle(.menu)
        #endif

        #if ZLOADER_SWIFTUI_MENU_MANUAL
        Window(DesktopLanguage.copy("Zag Loader Activity"), id: "zloader-activity") {
            DesktopActivityWindow()
                .environment(\.locale, DesktopLanguage.locale(for: language))
                .environment(\.layoutDirection, DesktopLanguage.layoutDirection(for: language))
        }
        .defaultSize(width: 560, height: 460)
        #endif

        Window(DesktopLanguage.copy("Zag Loader Diagnostics"), id: "installer-diagnostics") {
            InstallerDiagnosticsWindow(installer: installer)
                .environment(\.locale, DesktopLanguage.locale(for: language))
                .environment(\.layoutDirection, DesktopLanguage.layoutDirection(for: language))
        }
        .defaultSize(width: 760, height: 500)

        Settings {
            TabView {
                InstallerGeneralSettingsView()
                    .tabItem { Label(DesktopLanguage.copy("General"), systemImage: "gearshape") }
                InstallerAppearanceSettingsView()
                    .tabItem { Label(DesktopLanguage.copy("Appearance"), systemImage: "circle.lefthalf.filled") }
                #if ZLOADER_SWIFTUI_MENU_VISIBILITY
                InstallerBackgroundSettingsView(menuVisibility: menuVisibility)
                    .tabItem { Label(DesktopLanguage.copy("Background"), systemImage: "clock.arrow.circlepath") }
                #elseif ZLOADER_SWIFTUI_MENU_BACKGROUND
                InstallerBackgroundSettingsView()
                    .tabItem { Label(DesktopLanguage.copy("Background"), systemImage: "clock.arrow.circlepath") }
                #endif
                InstallerAccountSettingsView()
                    .tabItem { Label(DesktopLanguage.copy("Apple IDs"), systemImage: "person.crop.circle") }
                InstallerUpdateSettingsView(updates: updates, installer: installer)
                    .tabItem { Label(DesktopLanguage.copy("Updates"), systemImage: "arrow.triangle.2.circlepath") }
                InstallerAdvancedSettingsView()
                    .tabItem { Label(DesktopLanguage.copy("Advanced"), systemImage: "slider.horizontal.3") }
            }
            .frame(width: 540, height: 390)
            .environment(\.locale, DesktopLanguage.locale(for: language))
            .environment(\.layoutDirection, DesktopLanguage.layoutDirection(for: language))
            .desktopInitialChange(of: appearance) { _ in applyAppearance() }
        }
    }
}

#endif
