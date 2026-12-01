import AppKit

// Artwork is generated locally from vectors, with no external image/font dependency.
guard CommandLine.arguments.count == 2 else { fatalError("Specify PNG output") }
let width: CGFloat = 660
let height: CGFloat = 380
let image = NSImage(size: NSSize(width: width, height: height))
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
}
func text(_ string: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
    (string as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color
    ])
}
image.lockFocusFlipped(true)
let canvas = NSRect(x: 0, y: 0, width: width, height: height)
let ink = rgb(0.10, 0.16, 0.25)
let blue = rgb(0.10, 0.45, 0.95)
let subtle = rgb(0.35, 0.42, 0.52)
let background = NSGradient(starting: rgb(0.95, 0.97, 1), ending: rgb(0.87, 0.92, 0.98))!
background.draw(in: canvas, angle: 90)
let header = NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: 112))
NSGradient(starting: rgb(0.035, 0.075, 0.16), ending: rgb(0.075, 0.20, 0.38))!.draw(in: header, angle: 0)
text("z", x: 32, y: 20, size: 37, weight: .bold, color: rgb(0.35, 0.70, 1))
text("Loader", x: 52, y: 20, size: 37, weight: .bold, color: .white)
text("Your Device. Your Apps.", x: 35, y: 70, size: 15, weight: .medium, color: rgb(0.76, 0.85, 0.98))
text("macOS", x: 563, y: 36, size: 15, weight: .semibold, color: rgb(0.76, 0.85, 0.98))
// Native icons and their labels are rendered by Finder, not baked into the image.
for x: CGFloat in [85, 405] {
    let panel = NSBezierPath(roundedRect: NSRect(x: x, y: 136, width: 170, height: 159), xRadius: 24, yRadius: 24)
    NSColor.white.withAlphaComponent(0.40).setFill()
    panel.fill()
    NSColor.white.withAlphaComponent(0.75).setStroke()
    panel.lineWidth = 1
    panel.stroke()
}
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 286, y: 208))
arrow.line(to: NSPoint(x: 374, y: 208))
arrow.move(to: NSPoint(x: 357, y: 191))
arrow.line(to: NSPoint(x: 374, y: 208))
arrow.line(to: NSPoint(x: 357, y: 225))
arrow.lineWidth = 3
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
blue.setStroke()
arrow.stroke()
let instruction = "Drag zLoader into Applications"
let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: ink]
let tw = (instruction as NSString).size(withAttributes: attrs).width
(instruction as NSString).draw(at: NSPoint(x: (width - tw)/2, y: 316), withAttributes: attrs)
let notice = "PRIVATE DEVELOPMENT PREVIEW  ·  NOT FOR DISTRIBUTION"
let na: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: subtle]
let nw = (notice as NSString).size(withAttributes: na).width
(notice as NSString).draw(at: NSPoint(x: (width - nw)/2, y: 349), withAttributes: na)
image.unlockFocus()
guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else { fatalError("Could not render DMG artwork") }
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
