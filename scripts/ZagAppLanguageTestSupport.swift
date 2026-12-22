/// The pure native-account test targets do not compile the SwiftUI localization
/// catalogue. Preserve English test output while satisfying model diagnostics.
enum ZagAppLanguage {
	static func localized(_ value: String, fallback: String? = nil, table: String? = nil) -> String {
		fallback ?? value
	}
	static func template(_ value: String, arguments: [String]) -> String { value }
	static func argument<T>(_ value: T) -> String { String(describing: value) }
}
