// Test harnesses compile single app files without the localisation runtime.
// The app resolves wording through ZagAppLanguage; harnesses assert English.
enum ZagAppLanguage {
	static func argument<T>(_ value: T) -> String { String(describing: value) }
	static func template(_ key: String, arguments: [String]) -> String { key }
	static func localized(_ key: String, fallback: String? = nil, table: String? = nil) -> String { fallback ?? key }
}
