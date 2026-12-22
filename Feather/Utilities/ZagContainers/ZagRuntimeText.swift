import Foundation
#if canImport(LiveContainerSwiftUI)
import LiveContainerSwiftUI
#endif

/// Routes the embedded Containers runtime's user-facing wording (window menus,
/// alerts, errors and prompts shown inside apps) through Zag Store's own
/// translations. The runtime keeps its internal identifiers; only text changes.
///
/// The runtime formats with printf (`%@`). Zag Store's catalogue and its signed
/// translation update packs use numbered `{0}` markers and refuse `%`, so a
/// runtime format is looked up under its `{0}` form and the translation is
/// turned back into positional `%1$@` arguments. Every language Zag Store can
/// serve, bundled or installed later from a signed pack, translates the runtime
/// the same way.
enum ZagRuntimeText {
	static func install() {
#if canImport(LiveContainerSwiftUI)
		ZagRuntimeTextBridge.install { english in translate(english) }
#endif
	}

#if ZAG_RUNTIME_SECURITY_LAB || ZAG_RUNTIME_LAB_LEGACY_IMPORT
	/// Laboratory builds only: runtime stage names, the presentation-check
	/// alert and Files-visible launch reports.
	static func enableLaboratoryPresentation() {
#if canImport(LiveContainerSwiftUI)
		ZagContainerDiagnostics.enableLaboratoryPresentation()
#endif
	}
#endif

	/// `Open in %@` → `Open in {0}`. Nil for anything but `%@` arguments.
	static func catalogueKey(_ english: String) -> String? {
		var key = "", index = 0
		var characters = english.makeIterator()
		while let c = characters.next() {
			guard c == "%" else { key.append(c); continue }
			guard characters.next() == "@" else { return nil }
			key += "{\(index)}"
			index += 1
		}
		return key
	}

	/// `In {0} öffnen` → `In %1$@ öffnen`; a literal `%` becomes `%%`.
	static func runtimeFormat(_ template: String) -> String {
		let escaped = template.replacingOccurrences(of: "%", with: "%%")
		let pattern = try! NSRegularExpression(pattern: #"\{([0-9]+)\}"#)
		let ns = escaped as NSString
		var output = "", cursor = 0
		for match in pattern.matches(in: escaped, range: NSRange(location: 0, length: ns.length)) {
			output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
			output += "%\(Int(ns.substring(with: match.range(at: 1)))! + 1)$@"
			cursor = match.range.location + match.range.length
		}
		return output + ns.substring(from: cursor)
	}

	static func translate(_ english: String, lookup: (String) -> String = { ZagAppLanguage.localized($0) }) -> String {
		guard english.contains("%") else { return lookup(english) }
		guard let key = catalogueKey(english) else { return english }
		let translation = lookup(key)
		// The runtime checks the result's arguments again before using it.
		guard ZagTranslationTemplate.compatible(key, translation) else { return english }
		return translation == key ? english : runtimeFormat(translation)
	}
}
