import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

enum ZagAppLanguage: String, CaseIterable, Identifiable {

    case system = "system"
    case englishUK = "en-GB"
    case englishUS = "en-US"
    case bulgarian = "bg"
    case arabic = "ar"
    case czech = "cs"
    case german = "de"
    case spanish = "es"
    case french = "fr"
    case indonesian = "id"
    case italian = "it"
    case korean = "ko"
    case polish = "pl"
    case russian = "ru"
    case turkish = "tr"
    case vietnamese = "vi"
    case simplifiedChinese = "zh-Hans"

    static let preferenceKey = "ZagStore.appLanguage"
    static let defaultLanguage: Self = .englishUK
    static let translationSchema: String? = {
        #if canImport(CryptoKit)
        guard let data = try? ZagPersonalTranslations.shared.schemaData() else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        return nil
        #endif
    }()
    static let auditKey = "ZagStore.translationAudit"
    private static func audit(_ value: String, key: String) -> String {
        #if DEBUG || ZAG_LOCALISATION_AUDIT
        if UserDefaults.standard.bool(forKey: auditKey), !key.contains("%") {
            return "⟦" + value + "⟧"
        }
        #endif
        return value
    }

    // Enable additional languages only after catalogue and
    // actual interface validation.
    static let releaseReady: [Self] = [
        .englishUK, .englishUS
    ]

    static var previewLanguages: [Self] {
        #if os(iOS)
        return [.bulgarian, .korean]
        #else
        return []
        #endif
    }

    var id: String { rawValue }

    var nativeName: String {
        switch self {
        case .system: return "System Default"
        case .englishUK: return "English (UK)"
        case .englishUS: return "English (US)"
        case .bulgarian: return "Български"
        case .arabic: return "العربية"
        case .czech: return "Čeština"
        case .german: return "Deutsch"
        case .spanish: return "Español"
        case .french: return "Français"
        case .indonesian: return "Bahasa Indonesia"
        case .italian: return "Italiano"
        case .korean: return "한국어"
        case .polish: return "Polski"
        case .russian: return "Русский"
        case .turkish: return "Türkçe"
        case .vietnamese: return "Tiếng Việt"
        case .simplifiedChinese: return "中文（简体）"
        }
    }

    var isRightToLeft: Bool {
        self == .arabic
    }

    static var available: [Self] {
        [.system] + releaseReady + previewLanguages
    }

    static func preference(
        defaults: UserDefaults = .standard
    ) -> Self {
        guard let value = defaults.string(
            forKey: preferenceKey
        ),
        let language = Self(rawValue: value),
        available.contains(language)
        else {
            return defaultLanguage
        }

        return language
    }

    static func select(
        _ language: Self,
        defaults: UserDefaults = .standard
    ) {
        guard available.contains(language) else { return }

        defaults.set(
            language.rawValue,
            forKey: preferenceKey
        )
    }

    static func resolve(
        _ preference: Self,
        preferredLanguages: [String] = Locale.preferredLanguages,
        enabled: [Self] = releaseReady
    ) -> Self {

        if preference != .system {
            return enabled.contains(preference)
                ? preference
                : defaultLanguage
        }

        for identifier in preferredLanguages {
            let value = identifier
                .replacingOccurrences(of: "_", with: "-")
                .lowercased()

            if let exact = enabled.first(where: {
                $0.rawValue.lowercased() == value
            }) {
                return exact
            }

            let parts = value.split(separator: "-")
            guard let base = parts.first else { continue }

            if base == "zh" {
                let simplified =
                    parts.contains("hans") ||
                    parts.contains("cn") ||
                    parts.contains("sg")

                let traditional =
                    parts.contains("hant") ||
                    parts.contains("tw") ||
                    parts.contains("hk") ||
                    parts.contains("mo")

                if simplified,
                   !traditional,
                   enabled.contains(.simplifiedChinese) {
                    return .simplifiedChinese
                }

                continue
            }

            if base == "en" {
                if enabled.contains(.englishUK) {
                    return .englishUK
                }

                continue
            }

            if let match = enabled.first(where: {
                $0 != .system &&
                $0.rawValue.lowercased() == String(base)
            }) {
                return match
            }
        }

        return defaultLanguage
    }

    static func effective(_ preference: Self) -> Self {
        // Incomplete languages may be manually previewed
        // in debug builds, but are never selected automatically.
        if previewLanguages.contains(preference) {
            return preference
        }

        return resolve(preference)
    }

    static var current: Self {
        effective(preference())
    }

    var locale: Locale {
        Locale(
            identifier: self == .system
                ? Self.resolve(.system).rawValue
                : rawValue
        )
    }

    var resourceIdentifiers: [String] {
        switch self {
        case .system:
            return Self.resolve(.system).resourceIdentifiers
        case .englishUK:
            return ["en-GB", "en_GB", "en"]
        case .englishUS:
            return ["en-US", "en_US", "en"]
        default:
            return [rawValue]
        }
    }

    /// Preserve Foundation's typed interpolation and plural rules.
    /// The explicitly selected resource bundle takes precedence over
    /// the operating system's preferred application language.
    static func formatted(
        _ value: String.LocalizationValue,
        language: Self = current,
        bundle: Bundle = .main
    ) -> String {
        let selected = language == .system
            ? resolve(.system)
            : language

        let identifiers = selected.resourceIdentifiers
            + defaultLanguage.resourceIdentifiers

        if let root = bundle.resourceURL {
            for identifier in identifiers {
                let url = root.appendingPathComponent(
                    identifier + ".lproj",
                    isDirectory: true
                )

                if let resources = Bundle(url: url) {
                    return String(
                        localized: value,
                        bundle: resources,
                        locale: selected.locale
                    )
                }
            }
        }

        return String(
            localized: value,
            bundle: bundle,
            locale: selected.locale
        )
    }

    static func localized(
        _ key: String,
        fallback: String? = nil,
        table: String? = nil,
        language: Self = current,
        bundle: Bundle = .main
    ) -> String {

        let selected = language == .system
            ? resolve(.system)
            : language

        if bundle.bundleURL == Bundle.main.bundleURL,
           (table == nil || table == "Localizable"),
           let value = ZagPersonalTranslations.shared.resolved(key, language: selected.rawValue, schema: translationSchema) {
            return audit(value, key: key)
        }

        // JSON is authoritative for ordinary app strings. Missing wording
        // falls back to bundled English, never another selected language.
        if bundle.bundleURL == Bundle.main.bundleURL,
           (table == nil || table == "Localizable"),
           let value = ZagPersonalTranslations.shared.bundled(key, language: defaultLanguage.rawValue) {
            return audit(value, key: key)
        }

        var identifiers = selected.resourceIdentifiers

        identifiers += defaultLanguage.resourceIdentifiers

        var visited = Set<String>()

        let missing = "__ZAG_MISSING_LOCALISATION__"

        for identifier in identifiers {
            guard visited.insert(identifier).inserted,
                  let resourceURL = bundle.resourceURL,
                  let localizedBundle = Bundle(
                    url: resourceURL.appendingPathComponent(
                        identifier + ".lproj",
                        isDirectory: true
                    )
                  )
            else { continue }

            let value = localizedBundle.localizedString(
                forKey: key,
                value: missing,
                table: table
            )

            if value != missing {
                return audit(value, key: key)
            }
        }
        if bundle.bundleURL == Bundle.main.bundleURL,
           (table == nil || table == "Localizable"),
           let value = ZagPersonalTranslations.shared.bundled(key, language: defaultLanguage.rawValue) {
            return audit(value, key: key)
        }
        return fallback ?? key
    }
}

#if os(iOS)

import SwiftUI

struct ZagAppLanguageSettingsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision) private var translationRevision

    @AppStorage(ZagAppLanguage.preferenceKey)
    private var selection = ZagAppLanguage.defaultLanguage.rawValue

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = translationRevision
        List {
            Section {
                ForEach(ZagAppLanguage.available) { language in
                    Button {
                        guard selection != language.rawValue else { return }
                        selection = language.rawValue
                        // Existing environment observers must refresh too.
                        zagLiveWordingRevision = zagLiveWordingRevision == Int.max ? 0 : zagLiveWordingRevision + 1
                    } label: {
                        HStack {
                            if language == .system {
                                Text(verbatim: ZagAppLanguage.localized("System Default"))
                            } else {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: language.nativeName)

                                    if ZagAppLanguage.previewLanguages.contains(language) {
                                        Text(verbatim: ZagAppLanguage.localized("Preview — incomplete translation"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }

                            Spacer()

                            if selection == language.rawValue {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                                    .font(.body.weight(.semibold))
                            }
                        }
                        .foregroundStyle(.primary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(
                        selection == language.rawValue
                            ? .isSelected : []
                    )
                }
            } footer: {
                Text(verbatim: ZagAppLanguage.localized(
                    "Choose the language used in Zag Store independently of your device language."
                ))
            }
            ZagOfficialTranslationsSection(language: ZagAppLanguage.current)
            ZagPersonalTranslationsSection(language: ZagAppLanguage.current)
            #if DEBUG || ZAG_LOCALISATION_AUDIT
            ZagTranslationAuditToggle()
            #endif
        }
        .navigationTitle(ZagAppLanguage.localized("Language"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

#endif

extension ZagAppLanguage {
    static func template(_ key: String, arguments: [String]) -> String {
        ZagTranslationTemplate.render(key, translation: localized(key), arguments: arguments)
    }

    static func argument<T>(_ value: T) -> String { String(describing: value) }
    static func argument(_ value: Int) -> String { value.formatted(.number.locale(current.locale)) }
    static func argument(_ value: Int64) -> String { value.formatted(.number.locale(current.locale)) }

    /// Only explicit numbered templates enter this formatter. The previous
    /// typed native expression is retained as a lazy fallback for absent data.
    static func dynamic(_ key: String, arguments: [String], fallback: @autoclosure () -> String) -> String {
        guard let value = ZagPersonalTranslations.shared.resolved(key, language: current.rawValue, schema: translationSchema),
              ZagTranslationTemplate.compatible(key, value) else { return fallback() }
        return audit(ZagTranslationTemplate.render(key, translation: value, arguments: arguments), key: key)
    }
    static func counted(_ key: String, count: Int, fallback: @autoclosure () -> String) -> String {
        let category = ZagTranslationPlural.category(count, language: current.rawValue)
        let alias = key + " [plural:" + category + "]"
        guard let value = ZagPersonalTranslations.shared.resolved(alias, language: current.rawValue, schema: translationSchema),
              ZagTranslationTemplate.compatible(key, value) else { return fallback() }
        return audit(ZagTranslationTemplate.render(key, translation: value, arguments: [argument(count)]), key: key)
    }
}
