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

    static let releaseReady: [Self] = [.englishUK, .englishUS]
    // Beta: every shipped JSON language is selectable, with English fallback.
    static var previewLanguages: [Self] { available.filter { !releaseReady.contains($0) } }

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

    static var available: [Self] { allCases.filter { $0 != .system } }

    // Migrate the old System Default preference once. Never follow subsequent
    // device-language changes after a concrete choice has been saved.
    @discardableResult
    static func initialize(defaults: UserDefaults = .standard,
                           preferredLanguages: [String] = Locale.preferredLanguages) -> Self {
        if let raw = defaults.string(forKey: preferenceKey),
           let saved = Self(rawValue: raw), available.contains(saved) {
            return saved
        }
        let selected = resolve(.system, preferredLanguages: preferredLanguages, enabled: available)
        defaults.set(selected.rawValue, forKey: preferenceKey)
        return selected
    }

    static func preference(defaults: UserDefaults = .standard) -> Self {
        initialize(defaults: defaults)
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
        enabled: [Self] = available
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
        resolve(preference)
    }

    static var current: Self { preference() }

    var locale: Locale { Locale(identifier: effectiveLanguage.rawValue) }
    private var effectiveLanguage: Self { Self.effective(self) }

    // Legacy interpolated call sites have an English source fallback until
    // migrated to numbered JSON templates. No native string lookup is made.
    static func formatted(_ value: String) -> String { value }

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

        return audit(fallback ?? key, key: key)
    }
}

#if os(iOS)

import SwiftUI

// Port of Zag Loader's DesktopLanguageFlag (26 × 17 points).
struct ZagAppLanguageFlag: View {
    let language: ZagAppLanguage
    private var extraFlag: String? {
        switch language {
        case .polish: return "🇵🇱"
        case .russian: return "🇷🇺"
        case .czech: return "🇨🇿"
        case .simplifiedChinese: return "🇨🇳"
        case .korean: return "🇰🇷"
        case .vietnamese: return "🇻🇳"
        case .indonesian: return "🇮🇩"
        case .arabic: return "🇸🇦"
        case .turkish: return "🇹🇷"
        default: return nil
        }
    }
    var body: some View {
        Group {
            if let extraFlag {
                Text(verbatim: extraFlag).font(.system(size: 18))
            } else if language == .system {
                Image(systemName: "globe.europe.africa.fill")
                    .font(.system(size: 17, weight: .medium)).foregroundStyle(.blue)
            } else {
                Canvas { context, size in
                    let w = size.width, h = size.height
                    func color(_ rgb: UInt32) -> Color {
                        Color(red: Double((rgb >> 16) & 255)/255, green: Double((rgb >> 8) & 255)/255, blue: Double(rgb & 255)/255)
                    }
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
                    switch language {
                    case .englishUK:
                        rect(0, 0, 1, 1, 0x012169)
                        diagonal([CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)], 0.20, 0xffffff)
                        diagonal([CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 0)], 0.20, 0xffffff)
                        diagonal([CGPoint(x: 0, y: 0.04), CGPoint(x: 0.5, y: 0.54)], 0.067, 0xc8102e)
                        diagonal([CGPoint(x: 0.5, y: 0.46), CGPoint(x: 1, y: 0.96)], 0.067, 0xc8102e)
                        diagonal([CGPoint(x: 0, y: 0.96), CGPoint(x: 0.5, y: 0.46)], 0.067, 0xc8102e)
                        diagonal([CGPoint(x: 0.5, y: 0.54), CGPoint(x: 1, y: 0.04)], 0.067, 0xc8102e)
                        rect(0, 0.33, 1, 0.34, 0xffffff)
                        rect(0.39, 0, 0.22, 1, 0xffffff)
                        rect(0, 0.40, 1, 0.20, 0xc8102e)
                        rect(0.435, 0, 0.13, 1, 0xc8102e)
                    case .englishUS:
                        stripes((0..<13).map { $0.isMultiple(of: 2) ? UInt32(0xb31942) : UInt32(0xffffff) }, vertical: false)
                        rect(0, 0, 0.40, 7.0/13.0, 0x0a3161)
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
                    case .german: stripes([0x111111, 0xdd0000, 0xffce00], vertical: false)
                    case .french: stripes([0x002395, 0xffffff, 0xed2939], vertical: true)
                    case .italian: stripes([0x009246, 0xffffff, 0xce2b37], vertical: true)
                    case .bulgarian: stripes([0xffffff, 0x00966e, 0xd62612], vertical: false)
                    case .spanish:
                        rect(0, 0, 1, 1, 0xaa151b)
                        rect(0, 0.25, 1, 0.5, 0xf1bf00)
                        rect(0.25, 0.40, 0.13, 0.23, 0xaa151b)
                        rect(0.265, 0.42, 0.10, 0.08, 0xffffff)
                        rect(0.265, 0.51, 0.10, 0.08, 0xf1bf00)
                        rect(0.24, 0.35, 0.15, 0.035, 0xaa151b)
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
            }
        }
        .frame(width: 26, height: 17)
        .accessibilityHidden(true)
    }
}

struct ZagAppLanguageSettingsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision) private var translationRevision

    @AppStorage(ZagAppLanguage.preferenceKey)
    private var selection = ZagAppLanguage.initialize().rawValue

    private var orderedLanguages: [ZagAppLanguage] {
        let chosen = ZagAppLanguage(rawValue: selection) ?? .defaultLanguage
        return [chosen] + ZagAppLanguage.available.filter { $0 != chosen }
    }

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = translationRevision
        List {
            Section {
                ForEach(orderedLanguages) { language in
                    Button {
                        guard selection != language.rawValue else { return }
                        selection = language.rawValue
                        // Existing environment observers must refresh too.
                        zagLiveWordingRevision = zagLiveWordingRevision == Int.max ? 0 : zagLiveWordingRevision + 1
                    } label: {
                        HStack {
                            ZagAppLanguageFlag(language: language)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: language.nativeName)
                                if ZagAppLanguage.previewLanguages.contains(language) {
                                    Text(verbatim: ZagAppLanguage.localized("Preview — incomplete translation"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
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
        guard let value = ZagPersonalTranslations.shared.resolved(key, language: current.rawValue, schema: translationSchema)
                ?? ZagPersonalTranslations.shared.bundled(key, language: defaultLanguage.rawValue),
              ZagTranslationTemplate.compatible(key, value) else { return fallback() }
        return audit(ZagTranslationTemplate.render(key, translation: value, arguments: arguments), key: key)
    }
    static func counted(_ key: String, count: Int, fallback: @autoclosure () -> String) -> String {
        let category = ZagTranslationPlural.category(count, language: current.rawValue)
        let alias = key + " [plural:" + category + "]"
        let englishAlias = key + " [plural:" + ZagTranslationPlural.category(count, language: defaultLanguage.rawValue) + "]"
        guard let value = ZagPersonalTranslations.shared.resolved(alias, language: current.rawValue, schema: translationSchema)
                ?? ZagPersonalTranslations.shared.bundled(englishAlias, language: defaultLanguage.rawValue),
              ZagTranslationTemplate.compatible(key, value) else { return fallback() }
        return audit(ZagTranslationTemplate.render(key, translation: value, arguments: [argument(count)]), key: key)
    }
}
