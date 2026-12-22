// Run with Swift on macOS from ZagContainers/Host/Artwork.
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
	CGColor(colorSpace: space, components: [CGFloat(rgb >> 16)/255, CGFloat((rgb >> 8) & 255)/255, CGFloat(rgb & 255)/255, alpha])!
}

for mode in ["Light", "Dark", "Tinted"] {
	let tint = mode == "Tinted", dark = mode != "Light"
	let c = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 4096,
					  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
	c.translateBy(x: 0, y: 1024)
	c.scaleBy(x: 1, y: -1)
	func gradient(_ colors: [Int], from a: CGPoint, to b: CGPoint) {
		let g = CGGradient(colorsSpace: space, colors: colors.map { color($0) } as CFArray, locations: nil)!
		c.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
	}
	gradient(tint ? [0,0] : dark ? [0x15213b,0x080814,0x220f29] : [0xfaffff,0xe0f1ff,0xffecff],
			 from: .zero, to: CGPoint(x: 1000, y: 970))
	let palettes = [[0x28c4ff,0x3822f7,0xb12bea], [0x02f3ff,0x0961fa,0xfb24dd], [0x55ffff,0x019cff,0x5328fb,0xff55ec]]
	for index in 0..<3 {
		let y = CGFloat(649 - index * 145)
		let transform = CGAffineTransform(a: 0.707, b: 0.412, c: -0.707, d: 0.412, tx: 512, ty: y)
		let tile = CGPath(roundedRect: CGRect(x: -302,y: -302,width: 604,height: 604), cornerWidth: 91, cornerHeight: 91, transform: nil).copy(using: [transform])!
		c.saveGState()
		c.setShadow(offset: CGSize(width: 0,height: -18), blur: 54, color: color(0x22078d, tint ? 0 : 0.39))
		c.addPath(tile)
		c.setFillColor(color(tint ? 0x111111 : 0x3919af))
		c.fillPath()
		c.restoreGState()
		c.saveGState()
		c.addPath(tile)
		c.clip()
		gradient(tint ? [0xffffff,0x686868,0xdcdcdc] : palettes[index], from: CGPoint(x: 166,y: y-99), to: CGPoint(x: 866,y: y+99))
		c.addPath(tile)
		c.setLineWidth(20)
		c.setStrokeColor(color(0xffffff,0.49))
		c.strokePath()
		c.restoreGState()
	}
	c.setLineJoin(.round)
	c.setLineCap(.round)
	c.setLineWidth(58)
	c.setShadow(offset: CGSize(width: 0,height: -7), blur: 16, color: color(0x180668,0.42))
	c.setStrokeColor(color(tint ? 0x111111 : 0xffffff))
	c.addLines(between: [CGPoint(x: 403,y: 271), CGPoint(x: 628,y: 271), CGPoint(x: 396,y: 447), CGPoint(x: 621,y: 447)])
	c.strokePath()
	let png = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
	try png.write(to: URL(fileURLWithPath: "Containers" + mode + ".png"))
}
