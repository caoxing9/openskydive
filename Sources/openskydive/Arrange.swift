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
        // Icons are dragged with the real pointer; it goes back where it was after.
        let back = Input.location
        defer { if Input.ownPointer { Input.move(to: back) } }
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
        let size = (Double(int(args["size"]) ?? 0) > 0 ? CGFloat(int(args["size"])!) / Screen.scale : side * 0.78)
        let center = CGPoint(x: display.midX, y: display.midY + (shape == "heart" ? -side * 0.03 : 0))
        let spots = Toolbox.layout(shape, count: items.count, center: center, size: size)

        // Nearest spot first keeps the hand's path short and natural.
        var free = Array(spots.indices)
        var moved = 0
        let useFinder = args["items"] == nil && Input.ownPointer && Toolbox.canAutomateFinder()
        for item in items {
            if Takeover.consume() {
                throw ToolError("The person pressed Esc after \(moved) of \(items.count). Stop, and ask them.")
            }
            let best = free.min { hypot(spots[$0].x - item.point.x, spots[$0].y - item.point.y)
                < hypot(spots[$1].x - item.point.x, spots[$1].y - item.point.y) }!
            free.removeAll { $0 == best }
            // Desktop icons: Finder puts them there itself, and the agent's
            // pointer carries each one over, so the person's mouse stays put.
            if useFinder, Toolbox.place(item.label, from: item.point, at: spots[best]) {
                moved += 1
                continue
            }
            // Not the middle: video icons show a play button there that eats the press.
            let grab = CGVector(dx: -14, dy: -14)
            Input.drag(from: CGPoint(x: item.point.x + grab.dx, y: item.point.y + grab.dy),
                       to: CGPoint(x: spots[best].x + grab.dx, y: spots[best].y + grab.dy), restore: false)
            moved += 1
            usleep(120_000)
        }
        return "arranged \(moved) \(args["items"] == nil ? "desktop icons" : "items") into a \(shape)"
    }

    /// Checks Finder Automation permission off the main thread before running
    /// per-icon AppleScripts, so a TCC consent prompt never blocks the main
    /// thread and a denied permission avoids N wasted main-thread hops.
    private static func canAutomateFinder() -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        guard let aeDesc = target.aeDesc else { return false }
        let status = AEDeterminePermissionToAutomateTarget(
            aeDesc, AEEventClass(typeWildCard), AEEventID(typeWildCard), !Thread.isMainThread)
        if status != noErr {
            warn("Finder automation unavailable (\(status)); falling back to dragging")
            return false
        }
        return true
    }

    /// Moves a desktop icon by asking Finder (its centre, in screen points),
    /// with the agent's pointer going to it and over to where it lands.
    /// False when Finder won't (no Automation permission): drag it instead.
    static func place(_ name: String, from: CGPoint, at spot: CGPoint) -> Bool {
        Overlay.shared.point(from, click: true)
        let quoted = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "tell application \"Finder\" to set desktop position of item \"\(quoted)\" of desktop to {\(Int(spot.x.rounded())), \(Int(spot.y.rounded()))}"
        var failure: NSDictionary?
        let run = { _ = NSAppleScript(source: source)?.executeAndReturnError(&failure) }
        if Thread.isMainThread { run() } else { DispatchQueue.main.sync(execute: run) }
        if let failure {
            warn("Finder couldn't place \(name): \(failure[NSAppleScript.errorMessage] ?? failure)")
            return false
        }
        Overlay.shared.point(spot, click: true)
        usleep(60_000)
        return true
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
        let useFinder = Input.ownPointer && canAutomateFinder()
        for icon in desktopIcons() {
            if Takeover.consume() { throw ToolError("The person pressed Esc. Stop, and ask them.") }
            guard let row = rows.first(where: { $0["name"] as? String == icon.label }),
                let x = row["x"] as? Double, let y = row["y"] as? Double
            else { continue }
            if useFinder, place(icon.label, from: icon.point, at: CGPoint(x: x, y: y)) {
                moved += 1
                continue
            }
            Input.drag(from: CGPoint(x: icon.point.x - 14, y: icon.point.y - 14), to: CGPoint(x: x - 14, y: y - 14), restore: false)
            moved += 1
            usleep(120_000)
        }
        try? FileManager.default.removeItem(at: saved)
        return "put \(moved) desktop icons back where they were"
    }

    static func layout(_ shape: String, count n: Int, center c: CGPoint, size: CGFloat) -> [CGPoint] {
        switch shape {
        case "heart":
            // The classic heart curve. With few icons, even spacing misses what
            // makes it a heart, so the dip and the tip are always placed and
            // the two sides mirror each other.
            func at(_ t: Double) -> CGPoint {
                CGPoint(x: 16 * pow(sin(t), 3), y: -(13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)))
            }
            let half = (0...500).map { at(Double($0) / 500 * .pi) }  // dip → right side → tip
            var points: [CGPoint] = []
            if n < 4 {
                points = evenly((0..<1000).map { at(Double($0) / 1000 * 2 * .pi) }, n)
            } else {
                let sides = n - 2
                let right = (sides + 1) / 2
                let left = sides / 2
                points = [half.first!, half.last!]
                points += along(half, right)
                points += along(half, left).map { CGPoint(x: -$0.x, y: $0.y) }
            }
            // Spans x -16…16, y -12…17: scale the height to size.
            let k = size / 29
            let mid = CGPoint(x: 0, y: 2.5)
            return points.map { CGPoint(x: c.x + ($0.x - mid.x) * k, y: c.y + ($0.y - mid.y) * k) }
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

    /// k points spread evenly along an open path, its ends excluded.
    private static func along(_ path: [CGPoint], _ k: Int) -> [CGPoint] {
        guard k > 0 else { return [] }
        var lengths: [CGFloat] = [0]
        for i in 1..<path.count {
            lengths.append(lengths[i - 1] + hypot(path[i].x - path[i - 1].x, path[i].y - path[i - 1].y))
        }
        let total = lengths.last!
        var out: [CGPoint] = []
        var j = 0
        for i in 1...k {
            let want = total * CGFloat(i) / CGFloat(k + 1)
            while j < lengths.count - 1 && lengths[j + 1] < want { j += 1 }
            out.append(path[j])
        }
        return out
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
