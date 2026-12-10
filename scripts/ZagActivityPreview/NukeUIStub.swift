import SwiftUI
import UIKit

// Preview stand-in for NukeUI's LazyImage. Nothing is fetched: file URLs load
// directly, and an https URL loads the generated file of the same name from
// the harness's ZagPreviewRemote folder.
public struct LazyImageState {
	public let image: Image?
}

public struct LazyImage<Content: View>: View {
	let url: URL?
	let content: (LazyImageState) -> Content

	public init(url: URL?, @ViewBuilder content: @escaping (LazyImageState) -> Content) {
		self.url = url
		self.content = content
	}

	public var body: some View {
		content(LazyImageState(image: load().map { Image(uiImage: $0) }))
	}

	private func load() -> UIImage? {
		guard let url else { return nil }
		if url.isFileURL { return UIImage(contentsOfFile: url.path) }
		let local = FileManager.default.temporaryDirectory
			.appendingPathComponent("ZagPreviewRemote", isDirectory: true)
			.appendingPathComponent(url.lastPathComponent)
		return UIImage(contentsOfFile: local.path)
	}
}
