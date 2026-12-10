import Foundation

/// Article HTML for the reader and Today blocks. The server already sanitises
/// it; this is a second, independent pass, and the page it builds forbids
/// scripts, frames, forms and every non-HTTPS resource through its Content
/// Security Policy.
enum ZagNewsHTML {
	private static func regex(_ pattern: String) -> NSRegularExpression? {
		try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
	}

	private static func replace(_ pattern: String, in text: String, with template: String = "") -> String {
		guard let regex = regex(pattern) else { return text }
		return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
	}

	/// Removes anything executable or embedded, event handlers, ids and any
	/// link or image that is not absolute HTTPS. Inline styles are kept only
	/// as far as `cleanCSS` allows, classes only as far as `motionClasses`.
	/// The version of this sanitiser and its document runtime. Raise it with
	/// any change to what `defended` keeps or how `document` renders, so
	/// articles saved by an earlier build are fetched and sanitised again.
	/// 2: Zag Motion 2 (article stylesheets, author classes, zag-story).
	static let renderer = 2

	static func defended(_ html: String) -> String {
		var text = html
		text = replace("<!--.*?-->", in: text)
		// The article's stylesheets, checked on their own and put back first.
		var sheets: [String] = []
		if let pattern = regex("<style\\b[^>]*>(.*?)</style\\s*>") {
			for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
				if let range = Range(match.range(at: 1), in: text) { sheets.append(decodeEntities(String(text[range]))) }
			}
		}
		let sheet = cleanStylesheet(sheets.joined(separator: "\n"))
		text = replace("<(script|style|iframe|frame|frameset|object|embed|applet|form|input|button|select|textarea|template|noscript|svg|math|video|audio|canvas|source|track|portal)\\b[^>]*>.*?</\\1\\s*>", in: text)
		text = replace("<(script|style|iframe|frame|object|embed|applet|form|input|button|select|textarea|meta|link|base|source|track|portal|svg|math)\\b[^>]*/?>", in: text)
		text = replace("</(script|style|iframe|frame|object|embed|applet|form|button|select|textarea|svg|math)\\s*>", in: text)
		text = classes(in: text)
		text = replace("\\s(on[a-z]+|id|srcset|formaction|action|background|ping|target|data-[a-z0-9-]*)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", in: text)
		text = styles(in: text)
		// Links and images: keep the attribute only when it is plain https://.
		text = replace("\\s(href|src)\\s*=\\s*(\"|')\\s*(?!https://)[^\"']*\\2", in: text)
		text = replace("\\s(href|src)\\s*=\\s*(?![\"'])[^\\s>]+", in: text)
		text = replace("<img(?![^>]*\\ssrc=)[^>]*>", in: text)
		return sheet.isEmpty ? text : "<style>\(sheet)</style>\n" + text
	}

	// MARK: Motion (keep identical to the plugin's zag_news_motion_classes)

	/// Zag Motion 1: ready-made motion the app defines itself (see motionCSS).
	/// Zag Motion 2 adds the article's own stylesheet (cleanStylesheet).
	static let motionClasses: Set<String> = [
		"zag-rise", "zag-fade", "zag-scale", "zag-shimmer", "zag-glow", "zag-pulse", "zag-float", "zag-draw",
		"zag-delay-1", "zag-delay-2", "zag-delay-3", "zag-delay-4", "zag-delay-5", "zag-delay-6",
	]

	/// Whether an article may use a class: the motion classes, or the
	/// author's own names for the stylesheet. Other "zag-" names are the
	/// app's (zag-story, zag-paused) and stay reserved.
	static func classAllowed(_ name: String) -> Bool {
		if motionClasses.contains(name) { return true }
		return !name.hasPrefix("zag-") && name.range(of: "^[a-z_][a-z0-9_-]{0,39}$", options: .regularExpression) != nil
	}

	/// Keeps only allowed classes (at most eight, lowercased), in a canonical
	/// quoted attribute; an unquoted or empty class attribute is dropped.
	private static func classes(in html: String) -> String {
		guard let pattern = regex("\\sclass\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|[^\\s>]+)") else { return html }
		var result = ""
		var last = html.startIndex
		for match in pattern.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
			guard let range = Range(match.range, in: html) else { continue }
			result += html[last..<range.lowerBound]
			let raw = [1, 2].compactMap { Range(match.range(at: $0), in: html).map { String(html[$0]) } }.first ?? ""
			var seen = Set<String>()
			let kept = raw.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
				.filter { classAllowed($0) && seen.insert($0).inserted }
				.prefix(8)
			if !kept.isEmpty { result += " class=\"\(kept.joined(separator: " "))\"" }
			last = range.upperBound
		}
		return result + html[last...]
	}

	/// Rewrites every style attribute through `cleanCSS`; unquoted ones are dropped.
	private static func styles(in html: String) -> String {
		guard let pattern = regex("\\sstyle\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|[^\\s>]+)") else { return html }
		var result = ""
		var last = html.startIndex
		for match in pattern.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
			guard let range = Range(match.range, in: html) else { continue }
			result += html[last..<range.lowerBound]
			let raw = [1, 2].compactMap { Range(match.range(at: $0), in: html).map { String(html[$0]) } }.first ?? ""
			let css = cleanCSS(decodeEntities(raw))
			if !css.isEmpty { result += " style=\"\(escapeAttribute(css))\"" }
			last = range.upperBound
		}
		return result + html[last...]
	}

	// MARK: CSS (keep identical to the plugin's inc/css.php)

	static let cssProperties: Set<String> = [
		"color", "background", "background-color", "background-image", "background-size", "background-position",
		"background-repeat", "background-clip", "-webkit-background-clip", "-webkit-text-fill-color",
		"border", "border-top", "border-right", "border-bottom", "border-left", "border-color", "border-width",
		"border-style", "border-radius", "border-top-left-radius", "border-top-right-radius",
		"border-bottom-left-radius", "border-bottom-right-radius", "box-shadow", "opacity",
		"padding", "padding-top", "padding-right", "padding-bottom", "padding-left", "padding-inline", "padding-block",
		"margin", "margin-top", "margin-right", "margin-bottom", "margin-left", "margin-inline", "margin-block",
		"width", "min-width", "max-width", "height", "min-height", "max-height", "box-sizing", "aspect-ratio",
		"display", "position", "flex", "flex-direction", "flex-wrap", "flex-flow", "flex-grow", "flex-shrink",
		"flex-basis", "justify-content", "align-items", "align-self", "align-content", "place-items", "place-content",
		"gap", "row-gap", "column-gap", "order", "grid-template-columns", "grid-template-rows", "grid-column", "grid-row",
		"overflow", "overflow-x", "overflow-y",
		"font", "font-family", "font-size", "font-weight", "font-style", "font-variant-numeric", "line-height",
		"letter-spacing", "text-align", "text-transform", "text-decoration", "text-shadow", "text-wrap", "white-space",
		"word-break", "overflow-wrap", "vertical-align", "list-style", "list-style-type", "list-style-position",
		"object-fit", "backdrop-filter", "-webkit-backdrop-filter",
		// Zag Motion 2: animation, transforms and layered artwork.
		"animation", "animation-name", "animation-duration", "animation-timing-function", "animation-delay",
		"animation-iteration-count", "animation-direction", "animation-fill-mode", "animation-play-state",
		"transform", "transform-origin", "transform-style", "perspective", "perspective-origin",
		"backface-visibility", "-webkit-backface-visibility", "filter", "mix-blend-mode", "isolation", "will-change",
		"top", "right", "bottom", "left", "inset", "z-index", "mask-image", "-webkit-mask-image", "content", "pointer-events",
	]
	private static let cssFunctions: Set<String> = [
		"rgb", "rgba", "hsl", "hsla", "linear-gradient", "radial-gradient", "conic-gradient",
		"repeating-linear-gradient", "repeating-radial-gradient", "calc", "min", "max", "clamp",
		"blur", "saturate", "brightness",
		"translate", "translatex", "translatey", "translatez", "translate3d", "rotate", "rotatex", "rotatey", "rotatez",
		"rotate3d", "scale", "scalex", "scaley", "scale3d", "skew", "skewx", "skewy", "perspective", "cubic-bezier", "steps",
		"drop-shadow", "contrast", "hue-rotate", "grayscale", "sepia", "invert", "opacity",
	]
	private static let cssChoices: [String: Set<String>] = [
		// Absolute and sticky stay inside the article's own document; fixed never.
		"position": ["static", "relative", "absolute", "sticky"],
		"content": ["\"\"", "''", "none"],
		"pointer-events": ["none", "auto"],
		"will-change": ["auto", "transform", "opacity", "transform, opacity", "opacity, transform"],
		"display": ["block", "inline", "inline-block", "flex", "inline-flex", "grid", "inline-grid", "none"],
		"overflow": ["visible", "hidden", "clip", "auto", "scroll"],
		"overflow-x": ["visible", "hidden", "clip", "auto", "scroll"],
		"overflow-y": ["visible", "hidden", "clip", "auto", "scroll"],
	]

	private static func cssValueAllowed(_ property: String, _ value: String) -> Bool {
		guard !value.isEmpty, value.utf8.count <= 300,
			  value.range(of: "^[a-zA-Z0-9\\s#%.,\\-+'\"()/*]*$", options: .regularExpression) != nil,
			  value.range(of: "/\\*|url\\s*\\(|expression|javascript|attr\\s*\\(|var\\s*\\(|env\\s*\\(|image|element\\s*\\(|binding|behaviou?r",
						  options: [.regularExpression, .caseInsensitive]) == nil else { return false }
		if property == "z-index", value.range(of: "^-?[0-9]{1,2}$", options: .regularExpression) == nil { return false }
		if let calls = regex("([a-zA-Z0-9-]*)\\s*\\(") {
			for match in calls.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
				guard let range = Range(match.range(at: 1), in: value), cssFunctions.contains(value[range].lowercased()) else { return false }
			}
		}
		var depth = 0
		for character in value {
			depth += character == "(" ? 1 : character == ")" ? -1 : 0
			if depth < 0 { return false }
		}
		guard depth == 0 else { return false }
		return cssChoices[property].map { $0.contains(value.lowercased()) } ?? true
	}

	/// Allowed declarations only, as "property: value; property: value".
	static func cleanCSS(_ css: String) -> String {
		guard css.utf8.count <= 6000 else { return "" }
		var kept: [String] = []
		for declaration in css.split(separator: ";", omittingEmptySubsequences: false) {
			let parts = declaration.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
			guard parts.count == 2 else { continue }
			let property = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
			var value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
			value = value.replacingOccurrences(of: "!\\s*important\\s*$", with: "", options: [.regularExpression, .caseInsensitive])
			value = value.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
				.trimmingCharacters(in: .whitespacesAndNewlines)
			if cssProperties.contains(property), cssValueAllowed(property, value) {
				kept.append("\(property): \(value)")
			}
			if kept.count >= 40 { break }
		}
		return kept.joined(separator: "; ")
	}

	// MARK: Stylesheets (Zag Motion 2; keep identical to zag_news_clean_stylesheet)

	/// Elements a stylesheet selector may name (the article's own elements).
	static let selectorElements: Set<String> = [
		"div", "section", "header", "footer", "span", "time", "p", "hr", "h2", "h3", "h4", "strong", "b", "em", "i", "u", "s",
		"small", "mark", "sub", "sup", "code", "pre", "a", "ul", "ol", "li", "blockquote", "cite", "figure", "figcaption",
		"img", "table", "thead", "tbody", "tfoot", "tr", "th", "td", "caption",
	]
	private static let mediaConditions: Set<String> = [
		"(prefers-reduced-motion:reduce)", "(prefers-reduced-motion:no-preference)",
		"(prefers-color-scheme:dark)", "(prefers-color-scheme:light)",
	]
	private static let compoundPattern = "^(?:[a-z][a-z0-9]*|\\*)?(?:\\.[a-zA-Z_][a-zA-Z0-9_-]{0,39})*"
		+ "(?::(?:first-child|last-child|only-child|first-of-type|last-of-type|"
		+ "(?:nth-child|nth-of-type)\\((?:odd|even|[0-9]{1,3}|[0-9]{0,3}n(?:[+-][0-9]{1,3})?)\\)))*"
		+ "(?:::(?:before|after))?$"

	/// The article's stylesheet (from the Custom HTML block's CSS tab):
	/// @keyframes, rules on the article's own elements and classes, and
	/// @media for reduced motion or colour scheme. Every selector is scoped
	/// to the article (.zag-story); declarations pass `cleanCSS`. Anything
	/// else (other at-rules, attribute selectors, escapes, URLs) is dropped.
	static func cleanStylesheet(_ raw: String) -> String {
		guard raw.utf8.count <= 40_000 else { return "" }
		var css = replace("/\\*.*?\\*/", in: raw)
		guard !css.contains("/*"), !css.contains("\\"), !css.contains("<") else { return "" }
		css = css.replacingOccurrences(of: "\r", with: "")
		var output: [String] = []
		var rules = 0
		for (prelude, body) in blocks(in: css) {
			guard rules < 400 else { break }
			if prelude.hasPrefix("@") {
				let parts = prelude.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
				let keyword = parts.first?.lowercased() ?? ""
				let argument = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
				if keyword == "keyframes" || keyword == "-webkit-keyframes" {
					guard argument.range(of: "^[a-zA-Z][a-zA-Z0-9_-]{0,63}$", options: .regularExpression) != nil else { continue }
					var frames: [String] = []
					for (selector, declarations) in blocks(in: body) {
						let stops = selector.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
						guard !stops.isEmpty, stops.allSatisfy({ $0 == "from" || $0 == "to"
							|| $0.range(of: "^[0-9]{1,3}(\\.[0-9]{1,3})?%$", options: .regularExpression) != nil }) else { continue }
						let clean = cleanCSS(declarations)
						if !clean.isEmpty { frames.append("\(stops.joined(separator: ",")){\(clean)}") }
					}
					if !frames.isEmpty {
						output.append("@keyframes \(argument){\(frames.joined())}")
						rules += 1
					}
				} else if keyword == "media" {
					let condition = argument.lowercased().replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
					guard mediaConditions.contains(condition) else { continue }
					let inner = blocks(in: body).compactMap { styleRule($0.0, $0.1) }
					if !inner.isEmpty {
						output.append("@media \(condition){\(inner.joined())}")
						rules += inner.count
					}
				}
			} else if let rule = styleRule(prelude, body) {
				output.append(rule)
				rules += 1
			}
		}
		return output.joined(separator: "\n")
	}

	/// Top-level "prelude { body }" pairs; a statement without a block is skipped.
	private static func blocks(in css: String) -> [(String, String)] {
		var result: [(String, String)] = []
		let characters = Array(css)
		var index = 0
		var start = 0
		while index < characters.count {
			let character = characters[index]
			if character == ";" {
				start = index + 1
			} else if character == "}" {
				start = index + 1
			} else if character == "{" {
				var depth = 1
				var end = index + 1
				while end < characters.count, depth > 0 {
					if characters[end] == "{" { depth += 1 } else if characters[end] == "}" { depth -= 1 }
					end += 1
				}
				guard depth == 0 else { break }
				let prelude = String(characters[start..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
				let body = String(characters[(index + 1)..<(end - 1)])
				result.append((prelude, body))
				index = end
				start = end
				continue
			}
			index += 1
		}
		return result
	}

	/// One rule, its selectors scoped to the article; nil when any selector
	/// is not allowed or no declaration survives.
	private static func styleRule(_ prelude: String, _ body: String) -> String? {
		guard !prelude.hasPrefix("@"), !body.contains("{") else { return nil }
		var scoped: [String] = []
		for selector in prelude.split(separator: ",", omittingEmptySubsequences: false) {
			// Combinators spaced out; inside parentheses (nth-child(2n+1)) nothing is.
			var spaced = ""
			var depth = 0
			for character in selector {
				if character == "(" { depth += 1 } else if character == ")" { depth -= 1 }
				if depth == 0, ">+~".contains(character) {
					spaced += " \(character) "
				} else if depth > 0, character.isWhitespace {
					continue
				} else {
					spaced.append(character)
				}
			}
			// Classes are lowercased in the HTML too (classes(in:)).
			var tokens = spaced.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
			// Already scoped (the server's output, checked again here): scope once.
			if tokens.count > 1, tokens[0] == ".zag-story" { tokens.removeFirst() }
			guard !tokens.isEmpty, tokens.count <= 23 else { return nil }
			for (position, token) in tokens.enumerated() {
				if [">", "+", "~"].contains(token) {
					guard position > 0, position < tokens.count - 1, ![">", "+", "~"].contains(tokens[position - 1]) else { return nil }
					continue
				}
				guard !token.isEmpty, token.range(of: compoundPattern, options: .regularExpression) != nil else { return nil }
				let element = token.prefix { $0.isLetter || $0.isNumber }
				if !element.isEmpty, !selectorElements.contains(String(element)) { return nil }
				if token.contains("::"), position != tokens.count - 1 { return nil }
			}
			scoped.append(".zag-story " + tokens.joined(separator: " "))
		}
		let declarations = cleanCSS(body)
		guard !scoped.isEmpty, !declarations.isEmpty else { return nil }
		return "\(scoped.joined(separator: ",")){\(declarations)}"
	}

	private static func decodeEntities(_ text: String) -> String {
		var decoded = text
		for (entity, character) in [("&quot;", "\""), ("&#039;", "'"), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
			decoded = decoded.replacingOccurrences(of: entity, with: character)
		}
		return decoded
	}

	private static func escapeAttribute(_ text: String) -> String {
		text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
			.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
	}

	// MARK: Documents

	struct Palette {
		var tint: String      // CSS colour, e.g. #0090FF
		var dark: Bool
	}

	enum Presentation {
		/// The reader: article typography with comfortable margins.
		case reader
		/// A Today block: the article's own design, edge to edge.
		case block
	}

	/// The document the app renders. Vertical scroll areas written into the
	/// article are opened out (the app provides one scroll region with gesture
	/// hand-off instead); everything else is presented as authored.
	static func document(body: String, palette: Palette, presentation: Presentation = .reader) -> String {
		let tint = palette.tint.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil ? palette.tint : "#0090FF"
		let container = presentation == .reader ? "zag-article zag-story" : "zag-block zag-story"
		return """
		<!doctype html><html lang="en"><head><meta charset="utf-8">
		<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=5">
		<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-src 'none'; script-src 'none'; object-src 'none'; media-src 'none'; font-src 'none'; connect-src 'none'">
		<meta name="referrer" content="no-referrer">
		<style>\(css(tint: tint, dark: palette.dark))\(presentation == .block ? blockCSS : "")\(motionCSS)</style></head>
		<body><main class="\(container)">\(body)</main></body></html>
		"""
	}

	/// Canonical declarations (see cleanCSS) make these selectors exact.
	private static let flattenCSS = """
		[style*="overflow-y: auto"],[style*="overflow-y: scroll"],[style*="overflow: auto"],[style*="overflow: scroll"]{overflow-y:visible!important;max-height:none!important;height:auto!important}
		"""

	/// The motion classes. Entrances play once; the few repeating effects
	/// animate only opacity or transform (composited, no repaint) except the
	/// shimmer, which runs a few slow passes and stops. Reduce Motion turns
	/// all of it off and shows everything in place.
	static let motionCSS = """
		@keyframes zag-rise{from{opacity:0;transform:translateY(14px)}to{opacity:1;transform:none}}
		@keyframes zag-fade{from{opacity:0}to{opacity:1}}
		@keyframes zag-scale{from{opacity:0;transform:scale(.92)}to{opacity:1;transform:none}}
		@keyframes zag-shimmer{from{background-position:0% 50%}to{background-position:100% 50%}}
		@keyframes zag-glow{0%,100%{opacity:1}50%{opacity:.72}}
		@keyframes zag-pulse{0%,100%{transform:scale(1);opacity:1}50%{transform:scale(1.35);opacity:.55}}
		@keyframes zag-float{0%,100%{transform:translateY(0)}50%{transform:translateY(-5px)}}
		@keyframes zag-draw{from{transform:scaleX(0)}to{transform:scaleX(1)}}
		.zag-rise{animation:zag-rise .7s cubic-bezier(.2,.8,.2,1) both}
		.zag-fade{animation:zag-fade .8s ease-out both}
		.zag-scale{animation:zag-scale .7s cubic-bezier(.2,.8,.2,1) both}
		.zag-draw{transform-origin:left center;animation:zag-draw .9s cubic-bezier(.2,.8,.2,1) both}
		.zag-shimmer{background-size:220% 100%!important;animation:zag-shimmer 3.2s ease-in-out .5s 4 alternate both}
		.zag-rise.zag-shimmer{animation:zag-rise .7s cubic-bezier(.2,.8,.2,1) both,zag-shimmer 3.2s ease-in-out .5s 4 alternate both}
		.zag-glow{animation:zag-glow 3.6s ease-in-out infinite}
		.zag-pulse{animation:zag-pulse 2.4s ease-in-out infinite}
		.zag-float{animation:zag-float 4.8s ease-in-out infinite}
		.zag-delay-1{animation-delay:.12s}.zag-delay-2{animation-delay:.24s}.zag-delay-3{animation-delay:.36s}
		.zag-delay-4{animation-delay:.48s}.zag-delay-5{animation-delay:.6s}.zag-delay-6{animation-delay:.72s}
		.zag-paused *,.zag-paused *::before,.zag-paused *::after{animation-play-state:paused!important}
		@media (prefers-reduced-motion:reduce){*,*::before,*::after{animation:none!important;transition:none!important}}
		"""

	private static let blockCSS = """
		html,body{overflow:hidden}
		.zag-block{margin:0;padding:0;line-height:1.4}
		.zag-block img{max-width:100%;height:auto}
		.zag-block a{color:inherit}
		.zag-block>*:first-child{margin-top:0}.zag-block>*:last-child{margin-bottom:0}
		"""

	static func css(tint: String, dark: Bool) -> String {
		let text = dark ? "#F2F4F8" : "#111318"
		let secondary = dark ? "#9AA3B2" : "#5D6472"
		let rule = dark ? "rgba(255,255,255,.12)" : "rgba(17,19,24,.10)"
		let wash = dark ? "rgba(255,255,255,.06)" : "rgba(17,19,24,.045)"
		return """
		:root{color-scheme:\(dark ? "dark" : "light");--tint:\(tint);--text:\(text);--secondary:\(secondary);--rule:\(rule);--wash:\(wash)}
		html{-webkit-text-size-adjust:100%;background:transparent}
		body{margin:0;background:transparent;color:var(--text);font:-apple-system-body;-webkit-font-smoothing:antialiased;word-wrap:break-word}
		.zag-article{max-width:640px;margin:0 auto;padding:4px 22px 56px;line-height:1.58}
		.zag-article p{margin:0 0 1.05em}
		.zag-article h2{font:-apple-system-title2;font-weight:700;letter-spacing:-.01em;line-height:1.22;margin:1.7em 0 .45em}
		.zag-article h3{font:-apple-system-title3;font-weight:650;line-height:1.25;margin:1.5em 0 .4em}
		.zag-article h4{font:-apple-system-footnote;font-weight:700;text-transform:uppercase;letter-spacing:.09em;color:var(--secondary);margin:1.6em 0 .5em}
		.zag-article a{color:var(--tint);text-decoration:none;font-weight:600}
		.zag-article img{display:block;max-width:100%;height:auto;border-radius:18px;margin:1.5em 0;background:var(--wash)}
		.zag-article figure{margin:1.6em 0}.zag-article figure img{margin:0 0 .6em}
		.zag-article figcaption{font:-apple-system-footnote;color:var(--secondary)}
		.zag-article blockquote{margin:1.8em 0;padding:0 0 0 1.05em;border-left:3px solid var(--tint);font:-apple-system-title3;font-weight:500;line-height:1.4;letter-spacing:-.005em}
		.zag-article blockquote p{margin:0 0 .4em}
		.zag-article blockquote cite{display:block;font:-apple-system-footnote;font-style:normal;color:var(--secondary);margin-top:.6em}
		.zag-article ul,.zag-article ol{padding-left:1.25em;margin:0 0 1.15em}.zag-article li{margin:.38em 0}
		.zag-article li::marker{color:var(--tint)}
		.zag-article hr{border:0;height:1px;background:var(--rule);margin:2.2em 0}
		.zag-article table{display:block;overflow-x:auto;-webkit-overflow-scrolling:touch;border-collapse:collapse;font:-apple-system-subheadline;margin:1.5em 0;max-width:100%}
		.zag-article th,.zag-article td{padding:.6em .85em;border-bottom:1px solid var(--rule);text-align:left;vertical-align:top}
		.zag-article th{font-weight:700;color:var(--secondary);text-transform:uppercase;font-size:.78em;letter-spacing:.06em}
		.zag-article code{font-family:ui-monospace,Menlo,monospace;font-size:.88em;background:var(--wash);padding:.12em .38em;border-radius:6px}
		.zag-article pre{overflow-x:auto;background:var(--wash);padding:1em 1.1em;border-radius:16px;line-height:1.45}
		.zag-article pre code{background:none;padding:0}
		.zag-article mark{background:var(--wash);color:inherit;padding:0 .15em;border-radius:4px}
		.zag-article>*:first-child{margin-top:0}
		\(flattenCSS)
		"""
	}
}
