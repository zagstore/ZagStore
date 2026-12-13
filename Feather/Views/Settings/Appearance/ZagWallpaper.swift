import SwiftUI
import UIKit
import ImageIO

enum ZagWallpaperStore {
	static let enabledKey = "zagStore.wallpaper.enabled"
	static let blurKey = "zagStore.wallpaper.blur"
	static let blurAmountKey = "zagStore.wallpaper.blurAmount"
	static let brightnessKey = "zagStore.wallpaper.brightness"
	static let brightnessAmountKey = "zagStore.wallpaper.brightnessAmount"

	static var url: URL {
		let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
		return base.appendingPathComponent("ZagStore", isDirectory: true)
			.appendingPathComponent("wallpaper.jpg")
	}

	static func save(_ image: UIImage) throws {
		let directory = url.deletingLastPathComponent()
		try FileManager.default.createDirectory(
			at: directory,
			withIntermediateDirectories: true
		)
		guard let data = image.jpegData(compressionQuality: 0.92) else {
			throw CocoaError(.fileWriteUnknown)
		}
		try data.write(to: url, options: .atomic)
		UserDefaults.standard.set(true, forKey: enabledKey)
		NotificationCenter.default.post(name: .zagWallpaperChanged, object: nil)
	}

	static func clear() {
		try? FileManager.default.removeItem(at: url)
		UserDefaults.standard.set(false, forKey: enabledKey)
		NotificationCenter.default.post(name: .zagWallpaperChanged, object: nil)
	}

}

/// The wallpaper every page draws, decoded once, off the main thread and at
/// screen size. Pages read it without disk access, so switching tabs does no
/// file I/O or JPEG decoding, and all pages share one bitmap.
@MainActor
final class ZagWallpaperCache: ObservableObject {
	static let shared = ZagWallpaperCache()

	@Published private(set) var image: UIImage?
	private var loadedRevision = -1
	private var revision = 0

	private init() {
		NotificationCenter.default.addObserver(forName: .zagWallpaperChanged, object: nil, queue: .main) { _ in
			MainActor.assumeIsolated {
				ZagWallpaperCache.shared.revision += 1
				ZagWallpaperCache.shared.loadIfNeeded()
			}
		}
	}

	func loadIfNeeded() {
		guard UserDefaults.standard.bool(forKey: ZagWallpaperStore.enabledKey) else {
			// Publish only a real change: every page's background observes this.
			if image != nil { image = nil }
			loadedRevision = -1
			return
		}
		guard loadedRevision != revision else { return }
		loadedRevision = revision
		let target = revision
		let screen = UIScreen.main
		let maxPixels = max(screen.nativeBounds.width, screen.nativeBounds.height)
		let url = ZagWallpaperStore.url
		Task.detached(priority: .userInitiated) {
			let decoded = Self.decode(url, maxPixelSize: maxPixels)
			await MainActor.run {
				guard ZagWallpaperCache.shared.revision == target else { return }
				ZagWallpaperCache.shared.image = decoded
			}
		}
	}

	nonisolated private static func decode(_ url: URL, maxPixelSize: CGFloat) -> UIImage? {
		guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
			  let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
				  kCGImageSourceCreateThumbnailFromImageAlways: true,
				  kCGImageSourceCreateThumbnailWithTransform: true,
				  kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
				  kCGImageSourceShouldCacheImmediately: true
			  ] as CFDictionary) else { return nil }
		return UIImage(cgImage: cgImage)
	}
}

extension Notification.Name {
	static let zagWallpaperChanged = Notification.Name("ZagStore.wallpaperChanged")
}

struct ZagWallpaperBackground: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@AppStorage(ZagWallpaperStore.enabledKey) private var enabled = false
	@AppStorage(ZagWallpaperStore.blurKey) private var blurred = false
	@AppStorage(ZagWallpaperStore.blurAmountKey) private var blurAmount: Double = 16
	@AppStorage(ZagWallpaperStore.brightnessKey) private var brightnessEnabled = false
	@AppStorage(ZagWallpaperStore.brightnessAmountKey) private var brightnessAmount: Double = 1
	@ObservedObject private var cache = ZagWallpaperCache.shared

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		GeometryReader { proxy in
			if enabled, let image = cache.image {
				Image(uiImage: image)
					.resizable()
					.scaledToFill()
					.frame(width: proxy.size.width, height: proxy.size.height)
					.clipped()
					.blur(radius: blurred ? blurAmount : 0)
					.scaleEffect(blurred ? 1 + min(blurAmount, 30) * 0.005 : 1)
					.overlay {
						if brightnessEnabled {
							Color.black
								.opacity(1 - brightnessAmount)
						}
					}
					.compositingGroup()
			}
		}
		.ignoresSafeArea()
		.allowsHitTesting(false)
		.onAppear { cache.loadIfNeeded() }
		.onChange(of: enabled) { _ in cache.loadIfNeeded() }
	}
}

struct ZagWallpaperPicker: UIViewControllerRepresentable {
	let onPick: (UIImage) -> Void
	@Environment(\.dismiss) private var dismiss

	func makeUIViewController(context: Context) -> UIImagePickerController {
		let picker = UIImagePickerController()
		picker.sourceType = .photoLibrary
		picker.delegate = context.coordinator
		return picker
	}

	func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

	func makeCoordinator() -> Coordinator {
		Coordinator(parent: self)
	}

	final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
		let parent: ZagWallpaperPicker

		init(parent: ZagWallpaperPicker) {
			self.parent = parent
		}

		func imagePickerController(
			_ picker: UIImagePickerController,
			didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
		) {
			if let image = info[.originalImage] as? UIImage {
				parent.onPick(image)
			}
			picker.dismiss(animated: true)
		}

		func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
			picker.dismiss(animated: true)
		}
	}
}


private struct ZagWallpaperListBackgroundModifier: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@AppStorage(ZagWallpaperStore.enabledKey) private var enabled = false

	@ViewBuilder
	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if enabled {
			content
				.scrollContentBackground(.hidden)
				.background(Color.clear)
		} else {
			content
		}
	}
}

extension View {
	func zagWallpaperListBackground() -> some View {
		modifier(ZagWallpaperListBackgroundModifier())
	}

	/// Places the wallpaper immediately behind the page's own scroll surface.
	/// This deliberately avoids relying on transparency through TabView /
	/// NavigationStack, whose system backgrounds can otherwise hide the root wallpaper.
	func zagWallpaperSurface() -> some View {
		self
			.zagWallpaperListBackground()
			.background {
				ZagWallpaperBackground()
			}
	}
}
