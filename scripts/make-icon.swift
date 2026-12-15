// Renders App/AppIcon.icns in Aries's look (its icon's night tile and neon):
// the agent's arrow, pointing into Aries's magic circle in small. Run: swift scripts/make-icon.swift
import AppKit

func render(_ size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024
    ctx.scaleBy(x: s, y: s)

    // The tile: macOS icon grid, 824 pt square inset 100, corner 185.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(tilePath)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let space = CGColorSpaceCreateDeviceRGB()
    // Aries's tile: #121838 at the heart to #04050d at the edge.
    let bg = CGGradient(colorsSpace: space, colors: [
        NSColor(srgbRed: 0.071, green: 0.094, blue: 0.220, alpha: 1).cgColor,
        NSColor(srgbRed: 0.035, green: 0.047, blue: 0.122, alpha: 1).cgColor,
        NSColor(srgbRed: 0.016, green: 0.020, blue: 0.051, alpha: 1).cgColor,
    ] as CFArray, locations: [0, 0.6, 1])!
    ctx.drawRadialGradient(bg, startCenter: CGPoint(x: 512, y: 560), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 560), endRadius: 700, options: [.drawsAfterEndLocation])
    ctx.restoreGState()

    // Aries's neon: #ff4fc8 → #ff6fae → #38e1ff.
    let colors = [
        NSColor(srgbRed: 1.00, green: 0.31, blue: 0.78, alpha: 1).cgColor,
        NSColor(srgbRed: 1.00, green: 0.44, blue: 0.68, alpha: 1).cgColor,
        NSColor(srgbRed: 0.22, green: 0.88, blue: 1.00, alpha: 1).cgColor,
    ] as CFArray
    let pinkGlow = NSColor(srgbRed: 1.00, green: 0.31, blue: 0.78, alpha: 0.9).cgColor
    let brand = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.55, 1])!

    // The arrow (same shape as the pointer), tip up and left.
    let k: CGFloat = 20, ox: CGFloat = 330, oy: CGFloat = 800
    let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, -21), (4.8, -16.4), (8.3, -24.2), (11.7, -22.7), (8.3, -15.1), (14.8, -15.1)]
    let arrow = CGMutablePath()
    for (i, p) in pts.enumerated() {
        let q = CGPoint(x: ox + p.0 * k, y: oy + p.1 * k)
        if i == 0 { arrow.move(to: q) } else { arrow.addLine(to: q) }
    }
    arrow.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 60, color: pinkGlow)
    ctx.addPath(arrow)
    ctx.setLineWidth(34)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.drawPath(using: .fillStroke)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(arrow)
    ctx.clip()
    let box = arrow.boundingBoxOfPath
    ctx.drawLinearGradient(brand, start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: [])
    ctx.restoreGState()

    // Aries's magic circle in small: two rings and the {8/3} star, in neon, glowing.
    let c = CGPoint(x: 712, y: 300), r: CGFloat = 112
    let circle = CGMutablePath()
    circle.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    circle.addEllipse(in: CGRect(x: c.x - r * 0.86, y: c.y - r * 0.86, width: r * 1.72, height: r * 1.72))
    let sr = r * 0.74
    for i in 0...8 {
        let a = (90 - CGFloat((i * 3) % 8) * 45) * .pi / 180
        let q = CGPoint(x: c.x + cos(a) * sr, y: c.y + sin(a) * sr)
        if i == 0 { circle.move(to: q) } else { circle.addLine(to: q) }
    }
    let lines = circle.copy(strokingWithWidth: 13, lineCap: .round, lineJoin: .round, miterLimit: 2)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 40, color: pinkGlow)
    ctx.addPath(lines)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.6).cgColor)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(lines)
    ctx.clip()
    ctx.drawLinearGradient(brand, start: CGPoint(x: c.x - r, y: c.y + r), end: CGPoint(x: c.x + r, y: c.y - r), options: [])
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "App/AppIcon.icns"
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! render(px).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
try! render(1024).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "/tmp/osd-test/icon-1024.png"))
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", set.path, "-o", out]
try! task.run()
task.waitUntilExit()
print("wrote \(out)")
