// Renders App/AppIcon.icns: the agent's arrow in its gradient, with the
// thinking orb, on a deep indigo tile. Run: swift scripts/make-icon.swift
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
    let bg = CGGradient(colorsSpace: space, colors: [
        NSColor(calibratedRed: 0.17, green: 0.13, blue: 0.36, alpha: 1).cgColor,
        NSColor(calibratedRed: 0.07, green: 0.06, blue: 0.16, alpha: 1).cgColor,
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 300, y: 924), end: CGPoint(x: 724, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // A soft violet glow behind the arrow.
    let glow = CGGradient(colorsSpace: space, colors: [
        NSColor(calibratedRed: 0.49, green: 0.30, blue: 0.98, alpha: 0.45).cgColor,
        NSColor(calibratedRed: 0.49, green: 0.30, blue: 0.98, alpha: 0).cgColor,
    ] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 470, y: 560), startRadius: 0,
                           endCenter: CGPoint(x: 470, y: 560), endRadius: 380, options: [])
    ctx.restoreGState()

    let colors = [
        NSColor(calibratedRed: 0.62, green: 0.45, blue: 1.00, alpha: 1).cgColor,
        NSColor(calibratedRed: 0.30, green: 0.58, blue: 1.00, alpha: 1).cgColor,
        NSColor(calibratedRed: 0.95, green: 0.45, blue: 0.84, alpha: 1).cgColor,
    ] as CFArray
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
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.45).cgColor)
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

    // The orb: a gradient ring round a white core, down and to the right.
    let c = CGPoint(x: 700, y: 305), r: CGFloat = 88, w: CGFloat = 30
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 0), blur: 40, color: NSColor(calibratedRed: 0.55, green: 0.4, blue: 1, alpha: 0.9).cgColor)
    ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.12).cgColor)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    let ring = CGMutablePath()
    ring.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    ctx.addPath(ring.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 1))
    ctx.clip()
    ctx.drawLinearGradient(brand, start: CGPoint(x: c.x - r, y: c.y + r), end: CGPoint(x: c.x + r, y: c.y - r), options: [])
    ctx.restoreGState()
    let core: CGFloat = r - w / 2 - 22
    ctx.addEllipse(in: CGRect(x: c.x - core, y: c.y - core, width: core * 2, height: core * 2))
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillPath()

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
