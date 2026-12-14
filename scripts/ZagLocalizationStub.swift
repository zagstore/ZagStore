// Test harnesses compile single app files without the localisation runtime.
// The app resolves wording through ZagAppLanguage; harnesses assert English.
enum ZagAppLanguage {
	static func localized(_ key: String, fallback: String? = nil, table: String? = nil) -> String { fallback ?? key }
}
