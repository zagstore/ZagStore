import SwiftUI
import Nuke
import NukeUI

/// Editorial artwork for Today: downsampled to the size it is shown at (and
/// optionally blurred) by Nuke off the main thread, cached in memory and on
/// disk. Until it arrives, and if it never does, the placeholder shows.
struct ZagTodayArtwork<Placeholder: View>: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	enum Source: Hashable {
		case url(URL?)
		case asset(String)
	}

	let source: Source
	let size: CGSize
	var blur: Bool = false
	@ViewBuilder var placeholder: () -> Placeholder

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		switch source {
		case .asset(let name):
			Image(name).resizable().aspectRatio(contentMode: .fill)
				.frame(width: size.width, height: size.height).clipped()
		case .url(let url):
			LazyImage(request: request(url)) { state in
				if let image = state.image {
					image.resizable().aspectRatio(contentMode: .fill)
				} else {
					placeholder()
				}
			}
			.frame(width: size.width, height: size.height)
			.clipped()
		}
	}

	private func request(_ url: URL?) -> ImageRequest? {
		guard let url else { return nil }
		var processors: [any ImageProcessing] = []
		if blur {
			// A small, softened copy is all a backdrop needs.
			processors = [.resize(size: CGSize(width: 96, height: 96), contentMode: .aspectFill), .gaussianBlur(radius: 12)]
		} else if size.width > 0, size.height > 0 {
			processors = [.resize(size: size, contentMode: .aspectFill)]
		}
		return ImageRequest(url: url, processors: processors, priority: blur ? .low : .normal)
	}
}
