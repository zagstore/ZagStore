import SwiftUI

/// The Apps Edit control: an open rounded square with a pencil across its
/// corner, drawn like the custom dock icons (one even stroke, round caps and
/// joins) and tinted by the surrounding foreground style.
struct ZagEditGlyph: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	var size: CGFloat = 24

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		ZagEditGlyphShape()
			.stroke(style: StrokeStyle(lineWidth: size * 0.074, lineCap: .round, lineJoin: .round))
			.frame(width: size, height: size)
			.accessibilityHidden(true)
	}
}

private struct ZagEditGlyphShape: Shape {
	func path(in rect: CGRect) -> Path {
		// Drawn on a 24-point grid, then scaled to the frame.
		let s = min(rect.width, rect.height) / 24
		func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
			CGPoint(x: rect.minX + x * s, y: rect.minY + y * s)
		}

		var path = Path()
		// Page, open at the top right where the pencil leaves it.
		path.move(to: p(11.6, 4.4))
		path.addLine(to: p(8.0, 4.4))
		path.addQuadCurve(to: p(4.4, 8.0), control: p(4.4, 4.4))
		path.addLine(to: p(4.4, 16.0))
		path.addQuadCurve(to: p(8.0, 19.6), control: p(4.4, 19.6))
		path.addLine(to: p(16.0, 19.6))
		path.addQuadCurve(to: p(19.6, 16.0), control: p(19.6, 19.6))
		path.addLine(to: p(19.6, 12.4))

		// Pencil along the diagonal: a slim body with a rounded end and a nib.
		let tip = CGPoint(x: 9.4, y: 14.6)
		let end = CGPoint(x: 19.2, y: 4.8)
		let along = CGPoint(x: 0.7071, y: -0.7071)
		let across = CGPoint(x: 0.7071, y: 0.7071)
		let half: CGFloat = 1.8
		let nib: CGFloat = 2.8
		func q(_ base: CGPoint, _ a: CGFloat, _ b: CGFloat) -> CGPoint {
			p(base.x + along.x * a + across.x * b, base.y + along.y * a + across.y * b)
		}
		path.move(to: q(tip, 0, 0))
		path.addLine(to: q(tip, nib, -half))
		path.addLine(to: q(end, 0, -half))
		path.addQuadCurve(to: q(end, 0, half), control: q(end, half * 1.4, 0))
		path.addLine(to: q(tip, nib, half))
		path.closeSubpath()
		// The ferrule line between the nib and the body.
		path.move(to: q(tip, nib, -half))
		path.addLine(to: q(tip, nib, half))
		return path
	}
}
