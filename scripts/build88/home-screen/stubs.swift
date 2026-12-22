// Stubs for the parts of the runtime ZagHomeScreenLink touches.
import Foundation
#if canImport(AppKit)
import AppKit
typealias UIImage = NSImage
extension NSImage { func pngData() -> Data? { nil } }
#endif
extension UserDefaults { static func lcAppUrlScheme() -> String { "zagstore-com.example.store" } }
enum ZagRuntimeTextBridge { static func text(_ s: String, _ a: String...) -> String { s } }
final class LCContainer { let folderName: String; let name: String; init(_ f: String, _ n: String) { folderName = f; name = n } }
final class AppInfo {
	var relativeBundlePath: String?; var id: String?
	init(_ p: String, _ i: String?) { relativeBundlePath = p; id = i }
	func bundleIdentifier() -> String? { id }
	func displayName() -> String? { relativeBundlePath }
	func iconIsDarkIcon(_ d: Bool) -> UIImage? { nil }
}
final class LCAppModel {
	let appInfo: AppInfo; var uiContainers: [LCContainer]
	var uiDefaultDataFolder: String? { uiContainers.first?.folderName }
	init(_ p: String, _ i: String?, _ c: [LCContainer]) { appInfo = AppInfo(p, i); uiContainers = c }
}
enum ZagHostLibrary { @MainActor static var guests: [LCAppModel] = [] }
