// Draws the app icon (two open-bottom rings on a dark rounded square) in every size macOS wants,
// into an .iconset folder. Only needed if you want to change the icon; AppIcon.icns in the repo
// is already built. Run scripts/make-icon.sh, which calls this and then `iconutil`.
import AppKit

guard CommandLine.arguments.count > 1 else { print("usage: swift make-icon.swift <folder.iconset>"); exit(1) }
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    // Everything below is laid out on a 1024-point canvas.
    let k = CGFloat(pixels) / 1024
    let t = NSAffineTransform(); t.scale(by: k); t.concat()

    let inset: CGFloat = 100   // macOS icons leave a margin around the rounded square
    NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.15, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: inset, y: inset, width: 1024 - 2 * inset, height: 1024 - 2 * inset), xRadius: 185, yRadius: 185).fill()

    let rings: [(NSColor, CGFloat)] = [(.systemGreen, 0.38), (.systemOrange, 0.78)]
    let d: CGFloat = 300, gap: CGFloat = 70, lw: CGFloat = 54
    var x = (1024 - (d * 2 + gap)) / 2
    for (color, frac) in rings {
        let center = NSPoint(x: x + d / 2, y: 1024 / 2 - 10)
        let track = NSBezierPath(); track.lineWidth = lw; track.lineCapStyle = .round
        track.appendArc(withCenter: center, radius: d / 2, startAngle: 225, endAngle: -45, clockwise: true)
        NSColor.white.withAlphaComponent(0.18).setStroke(); track.stroke()
        let fill = NSBezierPath(); fill.lineWidth = lw; fill.lineCapStyle = .round
        fill.appendArc(withCenter: center, radius: d / 2, startAngle: 225, endAngle: 225 - 270 * frac, clockwise: true)
        color.setStroke(); fill.stroke()
        x += d + gap
    }
    ctx.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

for n in [16, 32, 128, 256, 512] {
    try! draw(pixels: n).write(to: folder.appendingPathComponent("icon_\(n)x\(n).png"))
    try! draw(pixels: n * 2).write(to: folder.appendingPathComponent("icon_\(n)x\(n)@2x.png"))
}
