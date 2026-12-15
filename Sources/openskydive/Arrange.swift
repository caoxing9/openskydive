import AppKit
import ApplicationServices

/// Lays items out in a shape by dragging each one there with the real mouse:
/// desktop icons into a heart, windows into a grid. The model names the shape
/// and the tool does the geometry, so a dozen drags take one call.
extension Toolbox {
    static let shapes = ["heart", "circle", "grid", "row", "restore"]

    func arrange(_ args: JSON) throws -> String {
        let shape = (args["shape"] as? String ?? "heart").lowercased()
        guard Toolbox.shapes.contains(shape) else {
            throw ToolError("shape is one of \(Toolbox.shapes.joined(separator: ", ")).")
        }
        if shape == "restore" { return try Toolbox.restoreDesktop() }
        var items: [(label: String, point: CGPoint)] = []
        if let targets = args["items"] as? [Any], !targets.isEmpty {
            for target in targets {
                let r = try resolve(target)
                guard let point = r.point else { throw ToolError("\(r.label) has no position on screen.") }
                items.append((r.label, point))
            }
        } else {
            items = Toolbox.desktopIcons()
            guard !items.isEmpty else { throw ToolError("There are no icons on the desktop.") }
            Toolbox.remember(items)
            Toolbox.clearDesktop()
        }

        // On the display the person is looking at (where the pointer is).
        let display = Toolbox.displayUnderPointer()
        let side = min(display.width, display.height)
        let size = (Double(int(args["size"]) ?? 0) > 0 ? CGFloat(int(args["size"])!) / Screen.scale : side * 0.6)
        let center = CGPoint(x: display.midX, y: display.midY + (shape == "heart" ? -side * 0.03 : 0))
        let spots = Toolbox.layout(shape, count: items.count, center: center, size: size)

        // Nearest spot first keeps the hand's path short and natural.
        var free = Array(spots.indices)
        var moved = 0
        for item in items {
            if Takeover.consume() {
                throw ToolError("The person pressed Esc after \(moved) of \(items.count). Stop, and ask them.")
            }
            let best = free.min { hypot(spots[$0].x - item.point.x, spots[$0].y - item.point.y)
                < hypot(spots[$1].x - item.point.x, spots[$1].y - item.point.y) }!
            free.removeAll { $0 == best }
            Overlay.shared.point(item.point, click: true)
            Input.drag(from: item.point, to: spots[best])
            moved += 1
            usleep(120_000)
        }
        return "arranged \(moved) \(args["items"] == nil ? "desktop icons" : "items") into a \(shape)"
    }

    static let saved = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/OpenSkydive/desktop-before.json")

    /// Where each icon was before the first arrangement, for `restore`.
    static func remember(_ icons: [(label: String, point: CGPoint)]) {
        guard !FileManager.default.fileExists(atPath: saved.path) else { return }
        let rows = icons.map { ["name": $0.label, "x": $0.point.x, "y": $0.point.y] as [String: Any] }
        try? FileManager.default.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: rows).write(to: saved)
    }

    static func restoreDesktop() throws -> String {
        guard let data = try? Data(contentsOf: saved),
            let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { throw ToolError("Nothing to restore: the desktop hasn't been arranged.") }
        clearDesktop()
        var moved = 0
        for icon in desktopIcons() {
            if Takeover.consume() { throw ToolError("The person pressed Esc. Stop, and ask them.") }
            guard let row = rows.first(where: { $0["name"] as? String == icon.label }),
                let x = row["x"] as? Double, let y = row["y"] as? Double
            else { continue }
            Input.drag(from: icon.point, to: CGPoint(x: x, y: y))
            moved += 1
            usleep(120_000)
        }
        try? FileManager.default.removeItem(at: saved)
        return "put \(moved) desktop icons back where they were"
    }

    static func layout(_ shape: String, count n: Int, center c: CGPoint, size: CGFloat) -> [CGPoint] {
        switch shape {
        case "heart":
            // The classic heart curve, sampled evenly along its length.
            var curve: [CGPoint] = []
            for i in 0..<1000 {
                let t = Double(i) / 1000 * 2 * .pi
                let x = 16 * pow(sin(t), 3)
                let y = -(13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t))
                curve.append(CGPoint(x: x, y: y))
            }
            // Spans x -16…16, y about -12…17: scale the height to size.
            let k = size / 29
            let mid = CGPoint(x: 0, y: 2.5)
            return evenly(curve, n).map { CGPoint(x: c.x + ($0.x - mid.x) * k, y: c.y + ($0.y - mid.y) * k) }
        case "circle":
            return (0..<n).map {
                let a = Double($0) / Double(n) * 2 * .pi - .pi / 2
                return CGPoint(x: c.x + cos(a) * size / 2, y: c.y + sin(a) * size / 2)
            }
        case "grid":
            let cols = Int(ceil(sqrt(Double(n))))
            let rows = Int(ceil(Double(n) / Double(cols)))
            let step: CGFloat = 110
            return (0..<n).map {
                CGPoint(x: c.x + (CGFloat($0 % cols) - CGFloat(cols - 1) / 2) * step,
                        y: c.y + (CGFloat($0 / cols) - CGFloat(rows - 1) / 2) * step)
            }
        default:
            let step: CGFloat = 110
            return (0..<n).map { CGPoint(x: c.x + (CGFloat($0) - CGFloat(n - 1) / 2) * step, y: c.y) }
        }
    }

    private static func evenly(_ curve: [CGPoint], _ n: Int) -> [CGPoint] {
        var lengths: [CGFloat] = [0]
        for i in 1..<curve.count {
            lengths.append(lengths[i - 1] + hypot(curve[i].x - curve[i - 1].x, curve[i].y - curve[i - 1].y))
        }
        let total = lengths.last! + hypot(curve[0].x - curve.last!.x, curve[0].y - curve.last!.y)
        var out: [CGPoint] = []
        var j = 0
        for i in 0..<n {
            let want = total * CGFloat(i) / CGFloat(n)
            while j < lengths.count - 1 && lengths[j + 1] < want { j += 1 }
            out.append(curve[j])
        }
        return out
    }

    /// Desktop icons as Finder shows them, centers in global points.
    static func desktopIcons() -> [(label: String, point: CGPoint)] {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        else { return [] }
        func value(_ e: AXUIElement, _ n: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil
        }
        func kids(_ e: AXUIElement) -> [AXUIElement] { value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        let app = AXUIElementCreateApplication(finder.processIdentifier)
        guard let desktop = kids(app).first(where: {
            (value($0, kAXRoleAttribute) as? String) == kAXScrollAreaRole
        }) else { return [] }
        var icons: [(String, CGPoint)] = []
        for group in kids(desktop) {
            for icon in kids(group) {
                guard let frame = AX.frame(icon) else { continue }
                let name = value(icon, kAXTitleAttribute) as? String ?? value(icon, kAXDescriptionAttribute) as? String ?? "icon"
                icons.append((name, CGPoint(x: frame.midX, y: frame.midY)))
            }
        }
        return icons
    }

    /// Windows out of the way so every icon can be grabbed (Finder and we stay).
    static func clearDesktop() {
        let mine = NSRunningApplication.current.processIdentifier
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular
            && app.processIdentifier != mine && app.bundleIdentifier != "com.apple.finder" && !app.isHidden
        {
            app.hide()
        }
        usleep(500_000)
    }

    static func displayUnderPointer() -> CGRect {
        let p = Input.location
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return ids.prefix(Int(count)).map(CGDisplayBounds).first { $0.contains(p) } ?? CGDisplayBounds(CGMainDisplayID())
    }
}
