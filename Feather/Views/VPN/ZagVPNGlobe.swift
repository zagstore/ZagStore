import SwiftUI

/// Zag VPN's centrepiece: a wireframe globe drawn in a Canvas. Each state has
/// its own motion, not only its own colour:
/// - connected: the globe turns steadily, two surface nodes are joined by a
///   lit arc and packets travel out and are reflected back along it, inside
///   a calm breathing halo;
/// - limited: the globe turns slowly, a broken ring sweeps around it and
///   packets leave the first node but stop halfway and fade;
/// - disconnected: the globe rests in a dim, dashed outline, nodes hollow,
///   no arc and no packets.
/// With Reduce Motion each state is one still frame that keeps those cues
/// (arc and packets drawn in place, broken ring, dashed outline).
struct ZagVPNGlobe: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let visual: ZagVPNPresentation.Visual
	let tint: Color
	var size: CGFloat = 220
	var compact = false
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@Environment(\.colorScheme) private var colorScheme
	@Environment(\.scenePhase) private var scenePhase

	@State private var compactAnimationReady = false

	private var compactAnimationEnabled: Bool {
		compact && !reduceMotion && scenePhase == .active && visual != .disconnected
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		TimelineView(.animation(minimumInterval: 1.0 / (compact ? 20.0 : 60.0),
								paused: reduceMotion || scenePhase != .active || (compact && (!compactAnimationReady || visual == .disconnected)))) { context in
			let still = reduceMotion || (compact && (!compactAnimationReady || visual == .disconnected))
			let time = still ? 1.35 : context.date.timeIntervalSinceReferenceDate
			Canvas(rendersAsynchronously: compact) { canvas, area in
				draw(in: &canvas, size: area, time: time)
			}
		}
		.frame(width: size, height: size)
		.animation(reduceMotion ? nil : .smooth(duration: 0.6), value: visual)
		// Keep a complete still globe during the initial navigation transition.
		// A view-scoped task is cancelled when the toolbar disappears.
		.task(id: compactAnimationEnabled) {
			guard compact else { return }
			compactAnimationReady = false
			guard compactAnimationEnabled else { return }
			do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
			guard !Task.isCancelled else { return }
			compactAnimationReady = true
		}
		.onDisappear {
			if compact { compactAnimationReady = false }
		}
		.accessibilityHidden(true)
	}

	// MARK: Drawing

	private var accent: Color {
		switch visual {
		case .connected: return tint
		case .limited: return .orange
		case .disconnected: return .secondary
		}
	}

	private func draw(in canvas: inout GraphicsContext, size: CGSize, time: TimeInterval) {
		let centre = CGPoint(x: size.width / 2, y: size.height / 2)
		let radius = min(size.width, size.height) * (compact ? 0.39 : 0.34)
		let dark = colorScheme == .dark

		// Rotation speed is part of the state's language.
		let speed: Double
		switch visual {
		case .connected: speed = 0.32
		case .limited: speed = 0.12
		case .disconnected: speed = 0.03
		}
		let spin = time * speed

		drawHalo(in: &canvas, centre: centre, radius: radius, time: time)

		// Sphere body.
		let sphere = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
		let bodyOpacity: Double = visual == .disconnected ? (dark ? 0.10 : 0.05) : (dark ? 0.22 : 0.09)
		canvas.fill(sphere, with: .radialGradient(
			Gradient(colors: [accent.opacity(bodyOpacity * 1.6), accent.opacity(bodyOpacity * 0.4)]),
			center: CGPoint(x: centre.x - radius * 0.35, y: centre.y - radius * 0.4),
			startRadius: 0, endRadius: radius * 1.3))

		// Tilted wireframe.
		var globe = canvas
		globe.translateBy(x: centre.x, y: centre.y)
		globe.rotate(by: .degrees(-18))
		let lineOpacity: Double = visual == .disconnected ? 0.28 : 0.55
		let lineWidth: CGFloat = compact ? 0.42 : max(0.8, radius / 110)

		// Latitudes: ellipses foreshortened by the viewing angle.
		for index in (compact ? [1, 3, 5] : [1, 2, 3, 4, 5]) {
			let latitude = Double(index - 3) * .pi / 7.5
			let y = radius * sin(latitude)
			let width = radius * cos(latitude)
			let rect = CGRect(x: -width, y: y - width * 0.16, width: width * 2, height: width * 0.32)
			globe.stroke(Path(ellipseIn: rect), with: .color(accent.opacity(lineOpacity * 0.7)), lineWidth: lineWidth)
		}
		// Meridians: half-ellipses whose width follows the rotation; the
		// ones turning towards the viewer are brighter.
		let meridians = compact ? 5 : 8
		for index in 0..<meridians {
			let angle = spin + Double(index) * .pi / Double(meridians)
			let width = radius * cos(angle)
			let facing = sin(angle)
			var path = Path()
			path.addEllipse(in: CGRect(x: -abs(width), y: -radius, width: abs(width) * 2, height: radius * 2))
			let opacity = lineOpacity * (0.35 + 0.65 * (facing + 1) / 2)
			globe.stroke(path, with: .color(accent.opacity(opacity)), lineWidth: lineWidth)
		}

		// Outline: solid when the tunnel exists, dashed when at rest.
		let outlineStyle = visual == .disconnected
			? StrokeStyle(lineWidth: lineWidth * 1.6, dash: compact ? [1.5, 2] : [4, 5])
			: StrokeStyle(lineWidth: lineWidth * 1.6)
		canvas.stroke(sphere, with: .color(accent.opacity(visual == .disconnected ? 0.55 : 0.9)), style: outlineStyle)

		// Two surface nodes: this app (left) and the device's services (right).
		let a = CGPoint(x: centre.x - radius * 0.58, y: centre.y + radius * 0.22)
		let b = CGPoint(x: centre.x + radius * 0.6, y: centre.y - radius * 0.12)
		let control = CGPoint(x: centre.x, y: centre.y - radius * 1.25)

		if visual != .disconnected {
			drawArc(in: &canvas, from: a, to: b, control: control, lineWidth: lineWidth, time: time)
		}
		if visual == .limited {
			drawScanRing(in: &canvas, centre: centre, radius: radius * 1.18, lineWidth: lineWidth, time: time)
		}
		drawNode(in: &canvas, at: a, filled: visual != .disconnected, lineWidth: lineWidth, time: time)
		drawNode(in: &canvas, at: b, filled: visual == .connected, lineWidth: lineWidth, time: time + 0.5)
	}

	private func drawHalo(in canvas: inout GraphicsContext, centre: CGPoint, radius: CGFloat, time: TimeInterval) {
		guard visual != .disconnected else { return }
		let breath = visual == .connected ? (sin(time * 1.4) + 1) / 2 : (sin(time * 3.2) + 1) / 2
		let haloRadius = radius * (1.32 + 0.06 * breath)
		let rect = CGRect(x: centre.x - haloRadius, y: centre.y - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
		canvas.fill(Path(ellipseIn: rect), with: .radialGradient(
			Gradient(colors: [accent.opacity(0.28 + 0.12 * breath), accent.opacity(0)]),
			center: centre, startRadius: radius * 0.85, endRadius: haloRadius))
	}

	private func drawArc(in canvas: inout GraphicsContext, from a: CGPoint, to b: CGPoint, control: CGPoint,
						 lineWidth: CGFloat, time: TimeInterval) {
		var arc = Path()
		arc.move(to: a)
		arc.addQuadCurve(to: b, control: control)
		if visual == .connected {
			canvas.stroke(arc, with: .linearGradient(Gradient(colors: [accent.opacity(0.35), accent, accent.opacity(0.35)]),
													 startPoint: a, endPoint: b),
						  style: StrokeStyle(lineWidth: lineWidth * 2, lineCap: .round))
		} else {
			canvas.stroke(arc, with: .color(accent.opacity(0.4)),
						  style: StrokeStyle(lineWidth: lineWidth * 1.4, lineCap: .round, dash: compact ? [1, 2] : [2, 6]))
		}

		// Packets: out and reflected back when connected; out and stalled
		// halfway when limited.
		let count = compact ? 2 : (visual == .connected ? 4 : 3)
		for index in 0..<count {
			let offset = Double(index) / Double(count)
			var phase = (time * (visual == .connected ? 0.42 : 0.3) + offset).truncatingRemainder(dividingBy: 1)
			if phase < 0 { phase += 1 }
			if visual == .connected {
				let outward = point(on: a, control, b, t: phase)
				let back = point(on: a, control, b, t: 1 - phase)
				drawPacket(in: &canvas, at: outward, radius: lineWidth * 2.4, opacity: 1)
				drawPacket(in: &canvas, at: back, radius: lineWidth * 1.8, opacity: 0.6)
			} else {
				let t = min(phase, 0.5)
				let fade = phase < 0.5 ? 1 : max(0, 1 - (phase - 0.5) * 3)
				drawPacket(in: &canvas, at: point(on: a, control, b, t: t), radius: lineWidth * 2.2, opacity: fade)
			}
		}
	}

	private func drawScanRing(in canvas: inout GraphicsContext, centre: CGPoint, radius: CGFloat,
							  lineWidth: CGFloat, time: TimeInterval) {
		let start = Angle(radians: time * 1.1)
		for segment in 0..<3 {
			var path = Path()
			let from = start + .degrees(Double(segment) * 120)
			path.addArc(center: centre, radius: radius, startAngle: from, endAngle: from + .degrees(70), clockwise: false)
			canvas.stroke(path, with: .color(accent.opacity(0.75 - Double(segment) * 0.18)),
						  style: StrokeStyle(lineWidth: lineWidth * 2, lineCap: .round))
		}
	}

	private func drawNode(in canvas: inout GraphicsContext, at point: CGPoint, filled: Bool, lineWidth: CGFloat, time: TimeInterval) {
		let r = lineWidth * 4
		let rect = CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2)
		if filled {
			let pulse = visual == .connected ? (sin(time * 2.2) + 1) / 2 : 0
			let ringR = r * (1.6 + pulse * 0.9)
			canvas.stroke(Path(ellipseIn: CGRect(x: point.x - ringR, y: point.y - ringR, width: ringR * 2, height: ringR * 2)),
						  with: .color(accent.opacity(0.45 * (1 - pulse * 0.7))), lineWidth: lineWidth)
			canvas.fill(Path(ellipseIn: rect), with: .color(accent))
		} else {
			canvas.stroke(Path(ellipseIn: rect), with: .color(accent.opacity(0.7)), lineWidth: lineWidth * 1.4)
		}
	}

	private func drawPacket(in canvas: inout GraphicsContext, at point: CGPoint, radius: CGFloat, opacity: Double) {
		guard opacity > 0 else { return }
		let glow = radius * 2.4
		let glowPath = Path(ellipseIn: CGRect(x: point.x - glow, y: point.y - glow, width: glow * 2, height: glow * 2))
		if compact {
			// A sub-point packet halo does not need its own radial gradient.
			canvas.fill(glowPath, with: .color(accent.opacity(0.18 * opacity)))
		} else {
			canvas.fill(glowPath, with: .radialGradient(Gradient(colors: [accent.opacity(0.5 * opacity), accent.opacity(0)]),
											  center: point, startRadius: 0, endRadius: glow))
		}
		canvas.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
					with: .color(Color.white.opacity(0.95 * opacity)))
	}

	private func point(on a: CGPoint, _ c: CGPoint, _ b: CGPoint, t: Double) -> CGPoint {
		let u = 1 - t
		return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x,
					   y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
	}
}
