// DMG background: a dark ember canvas with a soft lava glow behind the drag
// path, a faint arch watermark (the app crosses it to /Applications) and an
// arrow between the two icons. Output: dmg/dmg-bg.png at 2x (620x420 points).
// Dark only: Finder doesn't swap a DMG background by appearance.
// Run by make-dmg.sh from the macos folder.
import AppKit

let W = 620.0, H = 420.0
let LAVA = NSColor(calibratedRed: 0xEF / 255, green: 0x7A / 255, blue: 0x3B / 255, alpha: 1)

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * 2), pixelsHigh: Int(H * 2),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: W, height: H)
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!

let top = NSColor(calibratedRed: 0.13, green: 0.10, blue: 0.09, alpha: 1)
let bottom = NSColor(calibratedRed: 0.08, green: 0.06, blue: 0.06, alpha: 1)
NSGradient(starting: bottom, ending: top)!.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: 90)

NSGradient(colors: [LAVA.withAlphaComponent(0.14), .clear])!
    .draw(fromCenter: NSPoint(x: W / 2, y: 190), radius: 0, toCenter: NSPoint(x: W / 2, y: 190), radius: 250, options: [])

if let arch = NSImage(contentsOfFile: "../AppIcon.icon/Assets/glyph.png") {
    let s = 260.0
    arch.draw(in: NSRect(x: W / 2 - s / 2, y: 185 - s / 2, width: s, height: s),
              from: .zero, operation: .sourceOver, fraction: 0.07)
}

// Arrow from the app (x 150) to Applications (x 470), at icon height.
let y = H - 240.0
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 240, y: y))
arrow.line(to: NSPoint(x: 372, y: y))
arrow.move(to: NSPoint(x: 360, y: y + 10))
arrow.line(to: NSPoint(x: 374, y: y))
arrow.line(to: NSPoint(x: 360, y: y - 10))
arrow.lineWidth = 3
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
LAVA.withAlphaComponent(0.75).setStroke()
arrow.stroke()

let caption = "Drag Lavaduct to Applications" as NSString
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 13, weight: .medium),
    .foregroundColor: NSColor(white: 1, alpha: 0.55),
]
let size = caption.size(withAttributes: attrs)
caption.draw(at: NSPoint(x: W / 2 - size.width / 2, y: 70), withAttributes: attrs)

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "dmg/dmg-bg.png"))
