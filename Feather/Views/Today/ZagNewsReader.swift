import SwiftUI
import WebKit

/// The article reader: a native cover, headline and metadata, the sanitised
/// body in a locked-down web view sized to its content (one scroll view, no
/// nesting), then the article's button and sharing. The renderer is created
/// only when an article opens.
struct ZagNewsReader: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let article: ZagNews.Article
	/// Loads the body; injected so previews can supply fixtures.
	var load: (ZagNews.Article) async throws -> ZagNews.Document

	@Environment(\.colorScheme) private var colorScheme
	@Environment(\.dynamicTypeSize) private var dynamicTypeSize
	@Environment(\.zagTodayTint) private var tint
	@Environment(\.openURL) private var openURL
	@State private var document: ZagNews.Document?
	@State private var failed = false
	@State private var bodyHeight: CGFloat = 0
	@State private var attempt = 0

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		GeometryReader { proxy in
			let regular = proxy.size.width >= 700
			let coverHeight = article.cover == nil ? 0 : min(regular ? 520 : proxy.size.width * 1.08, 560, proxy.size.height * 0.56)
			ScrollView {
				VStack(alignment: .leading, spacing: 0) {
					if article.cover != nil {
						cover(width: proxy.size.width, height: coverHeight, topInset: proxy.safeAreaInsets.top)
					}
					header(regular: regular)
						.padding(.top, article.cover == nil ? 12 : 26)
					content(width: proxy.size.width)
					footer
				}
				.frame(maxWidth: .infinity)
			}
			.ignoresSafeArea(edges: article.cover == nil ? [] : .top)
		}
		.navigationTitle(article.title)
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			// The headline is on the page; the bar stays clear over the cover.
			ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
			ToolbarItem(placement: .topBarTrailing) {
				ShareLink(item: article.cta?.url ?? URL(string: "https://zagstore.app")!,
						  subject: Text(article.title),
						  message: Text(article.title)) {
					Image(systemName: "square.and.arrow.up")
				}
				.accessibilityLabel(ZagAppLanguage.localized("Share"))
			}
		}
		.task(id: attempt) {
			guard document == nil else { return }
			failed = false
			do {
				document = try await load(article)
			} catch {
				failed = true
			}
		}
	}

	private func cover(width: CGFloat, height: CGFloat, topInset: CGFloat) -> some View {
		GeometryReader { geometry in
			// Pulling down stretches the cover rather than revealing a gap.
			let pull = max(0, geometry.frame(in: .global).minY)
			ZagTodayArtwork(source: .url(article.cover?.url), size: CGSize(width: width, height: height + pull)) {
				ZagTodayTypographicField(colors: ZagTodayPalette(tint: tint).colors(for: article.category))
			}
			.overlay(alignment: .top) {
				LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
					.frame(height: topInset + 70)
			}
			.offset(y: -pull)
		}
		.frame(width: width, height: height)
		.accessibilityLabel(article.cover?.alt.isEmpty == false ? article.cover!.alt : ZagAppLanguage.localized("Cover image"))
		.accessibilityAddTraits(.isImage)
	}

	private func header(regular: Bool) -> some View {
		VStack(alignment: .leading, spacing: 10) {
			ZagTodayEyebrow(text: article.category.title, color: ZagTodayPalette(tint: tint).colors(for: article.category)[0])
			Text(article.title)
				.font(.system(regular ? .largeTitle : .title, weight: .bold))
				.tracking(-0.4)
				.fixedSize(horizontal: false, vertical: true)
				.accessibilityAddTraits(.isHeader)
			if let subtitle = article.subtitle {
				Text(subtitle)
					.font(.title3)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
			HStack(spacing: 6) {
				Image("ZagSplashFull").resizable().scaledToFill()
					.frame(width: 22, height: 22).clipShape(Circle())
					.accessibilityHidden(true)
				Text(verbatim: ZagAppLanguage.localized("Zag Store"))
					.fontWeight(.semibold)
				Text("·")
				Text(ZagTodayDate.long(article.published))
				Text("·")
				Text(verbatim: ZagAppLanguage.template("{0} min read", arguments: [String(describing: article.readingMinutes)]))
			}
			.font(.footnote)
			.foregroundStyle(.secondary)
			.padding(.top, 6)
			.accessibilityElement(children: .combine)
			Divider().padding(.top, 14)
		}
		.padding(.horizontal, 22)
		.frame(maxWidth: 640 + 44, alignment: .leading)
		.frame(maxWidth: .infinity)
	}

	@ViewBuilder
	private func content(width: CGFloat) -> some View {
		if let document {
			ZagNewsBodyView(html: document.html, palette: palette, contentSize: dynamicTypeSize,
							height: $bodyHeight, openLink: open)
				// Space is held while the renderer starts, so nothing jumps.
				.frame(width: width, height: bodyHeight > 0 ? bodyHeight : 220, alignment: .top)
				.padding(.top, 20)
				.opacity(bodyHeight > 0 ? 1 : 0)
				.overlay(alignment: .top) {
					if bodyHeight == 0 { ProgressView().padding(.top, 60) }
				}
		} else if failed {
			VStack(spacing: 12) {
				Image(systemName: "wifi.exclamationmark")
					.font(.system(size: 28, weight: .medium))
					.foregroundStyle(.secondary)
				Text(verbatim: ZagAppLanguage.localized("This story couldn't be loaded"))
					.font(.headline)
				Text(verbatim: ZagAppLanguage.localized("Check your connection and try again."))
					.font(.subheadline)
					.foregroundStyle(.secondary)
				Button(ZagAppLanguage.localized("Try Again")) { attempt += 1 }
					.buttonStyle(.bordered)
			}
			.frame(maxWidth: .infinity)
			.padding(.vertical, 48)
		} else {
			VStack(alignment: .leading, spacing: 12) {
				if let excerpt = article.excerpt {
					Text(excerpt).font(.body).foregroundStyle(.secondary)
				}
				ProgressView().frame(maxWidth: .infinity).padding(.top, 24)
			}
			.padding(.horizontal, 22)
			.padding(.top, 20)
		}
	}

	@ViewBuilder
	private var footer: some View {
		if let cta = article.cta, bodyHeight > 0 {
			Button { open(cta.url) } label: {
				Text(cta.label)
					.font(.body.weight(.semibold))
					.foregroundStyle(.white)
					.frame(maxWidth: 420)
					.frame(height: 52)
					.background(tint, in: Capsule())
			}
			.buttonStyle(ZagTodayPressStyle())
			.frame(maxWidth: .infinity)
			.padding(.horizontal, 22)
			.padding(.bottom, 48)
			.accessibilityHint(ZagAppLanguage.template("Opens {0} in Safari", arguments: [ZagAppLanguage.argument(cta.url.host ?? "the link")]))
		}
	}

	private var palette: ZagNewsHTML.Palette {
		ZagNewsHTML.Palette(tint: UIColor(tint).zagHex, dark: colorScheme == .dark)
	}

	private func open(_ url: URL) {
		guard ZagNews.httpsURL(url.absoluteString) != nil else { return }
		openURL(url)
	}
}

extension UIColor {
	var zagHex: String {
		var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
		getRed(&r, green: &g, blue: &b, alpha: &a)
		func c(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
		return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
	}
}

/// The article body. No content JavaScript, no script message handlers, no
/// persistent storage, no new windows, no link previews; the only
/// navigation allowed is the initial render. HTTPS links open in Safari.
///
/// Reader: the page is sized to its content inside the reader's scroll view.
/// Block (Today): the page sits in its own scroll view, at most `maxHeight`
/// tall, which hands a gesture to the Today page when it starts at an edge.
struct ZagNewsBodyView: UIViewRepresentable {
	let html: String
	let palette: ZagNewsHTML.Palette
	let contentSize: DynamicTypeSize
	var presentation: ZagNewsHTML.Presentation = .reader
	/// False pauses the article's motion where it is (off screen, another
	/// page shown, app inactive); true resumes it from the same frame.
	var animating = true
	@Binding var height: CGFloat
	let openLink: (URL) -> Void

	func makeCoordinator() -> Coordinator { Coordinator(self) }

	func makeUIView(context: Context) -> ZagNewsWebHost {
		let configuration = WKWebViewConfiguration()
		configuration.websiteDataStore = .nonPersistent()
		configuration.defaultWebpagePreferences.allowsContentJavaScript = false
		configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
		configuration.allowsInlineMediaPlayback = false
		configuration.mediaTypesRequiringUserActionForPlayback = .all
		configuration.dataDetectorTypes = []
		configuration.suppressesIncrementalRendering = true
		if #available(iOS 17.0, *) { configuration.allowsInlinePredictions = false }
		let webView = WKWebView(frame: .zero, configuration: configuration)
		webView.isOpaque = false
		webView.backgroundColor = .clear
		webView.scrollView.backgroundColor = .clear
		webView.scrollView.isScrollEnabled = false
		webView.scrollView.scrollsToTop = false
		webView.scrollView.bounces = false
		webView.scrollView.contentInsetAdjustmentBehavior = .never
		webView.allowsLinkPreview = false
		webView.allowsBackForwardNavigationGestures = false
		webView.navigationDelegate = context.coordinator
		webView.uiDelegate = context.coordinator
		let host = ZagNewsWebHost(webView: webView, scrolls: presentation == .block)
		host.widthChanged = { [weak coordinator = context.coordinator, weak webView] in
			if let webView { coordinator?.measure(webView) }
		}
		return host
	}

	func updateUIView(_ host: ZagNewsWebHost, context: Context) {
		context.coordinator.parent = self
		context.coordinator.host = host
		context.coordinator.setAnimating(animating, in: host.webView)
		let page = ZagNewsHTML.document(body: html, palette: palette, presentation: presentation)
		guard context.coordinator.rendered != page || context.coordinator.renderedSize != contentSize else { return }
		context.coordinator.loaded = false
		context.coordinator.rendered = page
		context.coordinator.renderedSize = contentSize
		context.coordinator.allowNextLoad = true
		host.webView.loadHTMLString(page, baseURL: nil)
	}

	static func dismantleUIView(_ host: ZagNewsWebHost, coordinator: Coordinator) {
		host.webView.stopLoading()
		host.webView.navigationDelegate = nil
		host.webView.uiDelegate = nil
	}

	final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
		var parent: ZagNewsBodyView
		weak var host: ZagNewsWebHost?
		var rendered: String?
		var renderedSize: DynamicTypeSize?
		var allowNextLoad = false
		var loaded = false
		private var animating = true
		/// What the page currently has applied; nil before it has loaded.
		private var applied: Bool?

		/// Pauses or resumes every animation by a class on the root element
		/// (ZagNewsHTML.motionCSS). The app's own script; pages run none.
		func setAnimating(_ value: Bool, in webView: WKWebView) {
			animating = value
			guard loaded, applied != value else { return }
			applied = value
			webView.evaluateJavaScript("document.documentElement.classList.toggle('zag-paused', \(value ? "false" : "true")); 0", completionHandler: nil)
		}

		init(_ parent: ZagNewsBodyView) { self.parent = parent }

		/// The rendered content's height, read by the app (pages run no script).
		/// The container's bottom, not the document's scroll height, which
		/// never reports less than the view's current height.
		func measure(_ webView: WKWebView) {
			webView.evaluateJavaScript("Math.ceil(document.querySelector('main').getBoundingClientRect().bottom + window.scrollY)") { [weak self] value, _ in
				guard let self, let number = value as? NSNumber else { return }
				let height = CGFloat(truncating: number)
				guard height > 1 else { return }
				self.host?.contentHeight = height
				if abs(self.parent.height - height) > 0.5 { self.parent.height = height }
			}
		}

		func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
					 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
			// The page we render ourselves (about:blank with no base URL).
			if allowNextLoad, action.navigationType == .other, action.targetFrame?.isMainFrame == true,
			   action.request.url?.absoluteString == "about:blank" {
				allowNextLoad = false
				return decisionHandler(.allow)
			}
			if action.navigationType == .linkActivated, let url = action.request.url,
			   let safe = ZagNews.httpsURL(url.absoluteString) {
				parent.openLink(safe)
			}
			decisionHandler(.cancel)
		}

		func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
			loaded = true
			applied = nil
			setAnimating(animating, in: webView)
			measure(webView)
		}

		func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
					 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
			nil
		}

		func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
			loaded = false
			if let rendered {
				allowNextLoad = true
				webView.loadHTMLString(rendered, baseURL: nil)
			}
		}
	}
}

/// Holds the article web view: directly (reader), or inside a hand-off
/// scroll view (Today block) whose content is the full-height page.
final class ZagNewsWebHost: UIView, UIScrollViewDelegate {
	let webView: WKWebView
	private let scrollView: ZagHandoffScrollView?
	/// A frosted fade over the bottom edge while more of the block lies
	/// below; it clears as the end is reached. Never takes touches.
	private let frost = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
	private let frostMask = CAGradientLayer()
	private static let frostHeight: CGFloat = 64
	var widthChanged: (() -> Void)?
	private var lastWidth: CGFloat = 0
	var contentHeight: CGFloat = 1 { didSet { if contentHeight != oldValue { setNeedsLayout() } } }

	init(webView: WKWebView, scrolls: Bool) {
		self.webView = webView
		scrollView = scrolls ? ZagHandoffScrollView() : nil
		super.init(frame: .zero)
		backgroundColor = .clear
		if let scrollView {
			scrollView.backgroundColor = .clear
			scrollView.bounces = false
			scrollView.scrollsToTop = false
			scrollView.contentInsetAdjustmentBehavior = .never
			scrollView.showsHorizontalScrollIndicator = false
			scrollView.delegate = self
			scrollView.addSubview(webView)
			addSubview(scrollView)
			frost.isUserInteractionEnabled = false
			frost.alpha = 0
			frostMask.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.75).cgColor, UIColor.black.cgColor]
			frostMask.locations = [0, 0.6, 1]
			frost.layer.mask = frostMask
			addSubview(frost)
		} else {
			addSubview(webView)
		}
	}

	required init?(coder: NSCoder) { nil }

	override func layoutSubviews() {
		super.layoutSubviews()
		if let scrollView {
			scrollView.frame = bounds
			webView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(contentHeight, 1))
			scrollView.contentSize = webView.frame.size
			let frame = CGRect(x: 0, y: bounds.height - Self.frostHeight, width: bounds.width, height: Self.frostHeight)
			if frost.frame != frame {
				frost.frame = frame
				CATransaction.begin()
				CATransaction.setDisableActions(true)
				frostMask.frame = frost.bounds
				CATransaction.commit()
			}
			updateFrost()
		} else {
			webView.frame = bounds
		}
		if abs(bounds.width - lastWidth) > 0.5 {
			lastWidth = bounds.width
			if bounds.width > 0 { widthChanged?() }
		}
	}

	func scrollViewDidScroll(_ scrollView: UIScrollView) { updateFrost() }

	private func updateFrost() {
		guard let scrollView else { return }
		let remaining = scrollView.contentSize.height - scrollView.bounds.height - scrollView.contentOffset.y
		let alpha = max(0, min(1, remaining / Self.frostHeight))
		if abs(frost.alpha - alpha) > 0.01 { frost.alpha = alpha }
	}
}

/// A vertical scroll view inside the vertically scrolling Today page. A drag
/// that starts toward an edge it has already reached (or sideways) is left to
/// the page, so the page never gets stuck behind the block.
final class ZagHandoffScrollView: UIScrollView {
	override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
		guard gesture === panGestureRecognizer else { return super.gestureRecognizerShouldBegin(gesture) }
		guard contentSize.height > bounds.height + 0.5 else { return false }
		var motion = panGestureRecognizer.velocity(in: self)
		if motion == .zero { motion = panGestureRecognizer.translation(in: self) }
		if abs(motion.x) > abs(motion.y) { return false }
		let atTop = contentOffset.y <= 0.5
		let atBottom = contentOffset.y >= contentSize.height - bounds.height - 0.5
		if motion.y > 0 && atTop { return false }
		if motion.y < 0 && atBottom { return false }
		return super.gestureRecognizerShouldBegin(gesture)
	}
}

/// An HTML announcement on Today: the article's own design, loaded when it
/// comes into view, at most `maxHeight` tall with its own scrolling, and no
/// taller than its content.
struct ZagNewsHTMLBlock: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let article: ZagNews.Article
	let width: CGFloat
	var maxHeight: CGFloat = 420
	/// False while Today is not the page shown.
	var isActive = true
	var load: (ZagNews.Article) async throws -> ZagNews.Document

	/// Measured heights by article revision and width, so a block that is
	/// built again (a theme change, Today rebuilt) starts at its real height
	/// instead of the skeleton's and nothing below it moves.
	@MainActor private static var measured: [String: CGFloat] = [:]
	private var measureKey: String {
		"\(article.id)-\(article.modified.timeIntervalSince1970)-\(article.revision ?? "")-\(Int(width))-\(dynamicTypeSize)"
	}

	@Environment(\.colorScheme) private var colorScheme
	@Environment(\.dynamicTypeSize) private var dynamicTypeSize
	@Environment(\.zagTodayTint) private var tint
	@Environment(\.openURL) private var openURL
	@Environment(\.scenePhase) private var scenePhase
	@State private var document: ZagNews.Document?
	@State private var height: CGFloat = 0
	@State private var failed = false
	/// Whether any of the block is on screen.
	@State private var onScreen = true

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let shape = RoundedRectangle(cornerRadius: ZagTodayMetrics.cardRadius, style: .continuous)
		// A block that cannot load (offline, removed) leaves no space behind.
		if !failed {
			block(shape)
		}
	}

	private func block(_ shape: RoundedRectangle) -> some View {
		let known = height > 0 ? height : (Self.measured[measureKey] ?? 0)
		return ZStack(alignment: .top) {
			if let document {
				ZagNewsBodyView(html: document.html,
								palette: ZagNewsHTML.Palette(tint: UIColor(tint).zagHex, dark: colorScheme == .dark),
								contentSize: dynamicTypeSize, presentation: .block,
								animating: isActive && onScreen && scenePhase == .active, height: $height) { url in
					if ZagNews.httpsURL(url.absoluteString) != nil { openURL(url) }
				}
				.opacity(height > 0 ? 1 : 0)
			}
			if height == 0 {
				ZagTodaySkeleton(size: CGSize(width: width, height: known > 0 ? min(known, maxHeight) : 180), radius: ZagTodayMetrics.cardRadius)
			}
		}
		.frame(width: width, height: known > 0 ? min(known, maxHeight) : 180, alignment: .top)
		.onChange(of: height) { value in
			if value > 0 { Self.measured[measureKey] = value }
		}
		.onGeometryChange(for: Bool.self) { proxy in
			let frame = proxy.frame(in: .global)
			return frame.maxY > 0 && frame.minY < UIScreen.main.bounds.height
		} action: { visible in
			onScreen = visible
		}
		.clipShape(shape)
		.accessibilityElement(children: .contain)
		.accessibilityLabel(article.title)
		// Runs again whenever the feed brings a newer revision (pull to
		// refresh, a revalidated launch). The current document stays on screen
		// until the new one arrives; a result for an article that is no longer
		// current is dropped; a failure keeps what is already shown.
		.task(id: article) {
			if let document, document.isCurrent(for: article) { return }
			let requested = article
			do {
				let next = try await load(requested)
				guard !Task.isCancelled, requested == article else { return }
				document = next
				failed = false
			} catch {
				guard !Task.isCancelled, requested == article else { return }
				if document == nil { failed = true }
			}
		}
	}
}

/// Every story, newest first (pinned stories lead).
struct ZagAllNewsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let articles: [ZagNews.Article]
	let namespace: Namespace.ID

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		List {
			ForEach(articles) { article in
				NavigationLink(value: ZagTodayRoute.article(article)) {
					ZagNewsRow(article: article)
				}
				.listRowBackground(Color.clear)
				.padding(.vertical, 6)
			}
		}
		.listStyle(.plain)
		.scrollContentBackground(.hidden)
		.navigationTitle(ZagAppLanguage.localized("News"))
	}
}
