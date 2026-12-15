// Draws Spotter's app icon: a camera viewfinder locked onto a person, on a dark tile.
// Run: swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

let outDir = CommandLine.arguments[1]
func draw(_ size: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024
    let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let path = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(starting: NSColor(red: 0.16, green: 0.17, blue: 0.21, alpha: 1),
               ending: NSColor(red: 0.06, green: 0.065, blue: 0.08, alpha: 1))!.draw(in: path, angle: -90)
    let amber = NSColor(red: 0.96, green: 0.70, blue: 0.29, alpha: 1)
    // Person: head and shoulders.
    NSColor(white: 0.92, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 452 * s, y: 520 * s, width: 120 * s, height: 120 * s)).fill()
    NSBezierPath(roundedRect: NSRect(x: 392 * s, y: 330 * s, width: 240 * s, height: 190 * s), xRadius: 100 * s, yRadius: 100 * s).fill()
    // Viewfinder corners.
    amber.setStroke()
    let c = NSBezierPath()
    c.lineWidth = 40 * s
    c.lineCapStyle = .round
    let (l, r, b, t, k) = (262 * s, 762 * s, 262 * s, 762 * s, 110 * s)
    for (x, y, dx, dy) in [(l, t, 1.0, -1.0), (r, t, -1.0, -1.0), (l, b, 1.0, 1.0), (r, b, -1.0, 1.0)] {
        c.move(to: NSPoint(x: x, y: y + dy * k)); c.line(to: NSPoint(x: x, y: y)); c.line(to: NSPoint(x: x + dx * k, y: y))
    }
    c.stroke()
    // A small red "on air" dot.
    NSColor(red: 0.90, green: 0.25, blue: 0.27, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 690 * s, y: 690 * s, width: 56 * s, height: 56 * s)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        try! draw(CGFloat(base * scale)).write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(base)x\(base)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: URL(fileURLWithPath: outDir).appendingPathComponent("Contents.json"))
print("icon written")
