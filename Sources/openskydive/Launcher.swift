import AppKit
import ApplicationServices

/// Opens apps visibly: clicks the Dock icon when there is one, otherwise
/// types the name into Spotlight. Returns nil when neither worked, so the
/// caller can fall back to `open`.
enum Launcher {
    static func launch(_ app: String) -> String? {
        let target = resolve(app)
        if let item = dockItem(target) {
            var frame = AX.frame(item)
            if frame.map(onScreen) != true || dockHides {
                revealDock()
                frame = AX.frame(item)
            }
            if let frame, onScreen(frame) {
                let point = CGPoint(x: frame.midX, y: frame.midY)
                Overlay.shared.point(point, click: true)
                Input.click(at: point)
                if waitFront(target) { return "from the Dock" }
            }
        }
        guard let name = target.names.first(where: { !$0.contains(".") || $0.contains(" ") }) else { return nil }
        do {
            try Input.press("cmd+space")
            usleep(350_000)
            if name.allSatisfy(\.isASCII) { Input.type(name) } else { Input.paste(name) }
            usleep(700_000)
            try Input.press("return")
        } catch { return nil }
        return waitFront(target) ? "with Spotlight" : nil
    }

    struct Target {
        var url: URL?
        var bundleID: String?
        var names: [String]
    }

    static func resolve(_ app: String) -> Target {
        let bare = app.hasSuffix(".app") ? String(app.dropLast(4)) : app
        let looksBundle = bare.contains(".") && !bare.contains(" ")
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                    NSHomeDirectory() + "/Applications", "/Applications/Utilities"]
        var url: URL?
        if looksBundle {
            url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bare)
            // A guessed bundle id ("com.bytedance.lark.standalone"): try its words as names.
            if url == nil {
                let skip: Set<String> = ["com", "net", "org", "io", "app", "macos", "mac", "osx", "desktop", "standalone", "client"]
                let words = bare.split(separator: ".").dropFirst(2).map(String.init).filter { !skip.contains($0.lowercased()) }
                url = words.lazy.compactMap { installed(named: $0, in: dirs) }.first
            }
        } else {
            url = dirs.map { URL(fileURLWithPath: "\($0)/\(bare).app") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
            if url == nil { url = installed(named: bare, in: dirs) }
            if url == nil, let running = NSWorkspace.shared.runningApplications.first(where: {
                $0.localizedName?.lowercased() == bare.lowercased()
            }) { url = running.bundleURL }
        }
        var names = looksBundle ? [] : [bare]
        var bundleID = looksBundle ? bare : nil
        if let url {
            let display = FileManager.default.displayName(atPath: url.path)
            names.insert(display.hasSuffix(".app") ? String(display.dropLast(4)) : display, at: 0)
            names.append(url.deletingPathExtension().lastPathComponent)
            let info = Bundle(url: url)?.infoDictionary ?? [:]
            names += [info["CFBundleDisplayName"], info["CFBundleName"]].compactMap { $0 as? String }
            bundleID = Bundle(url: url)?.bundleIdentifier ?? bundleID
        }
        return Target(url: url, bundleID: bundleID, names: names)
    }

    /// Finds an app by any of its names: file, bundle name, display name,
    /// localized name ("WeChat" finds 微信.app).
    static func installed(named name: String, in dirs: [String]) -> URL? {
        let wanted = name.lowercased()
        for dir in dirs {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries where entry.hasSuffix(".app") {
                let url = URL(fileURLWithPath: "\(dir)/\(entry)")
                let info = Bundle(url: url)?.infoDictionary ?? [:]
                let names = [info["CFBundleName"], info["CFBundleDisplayName"], info["CFBundleExecutable"]]
                    .compactMap { ($0 as? String)?.lowercased() }
                    + [FileManager.default.displayName(atPath: url.path).lowercased()]
                if names.contains(wanted) || names.contains(wanted + ".app") { return url }
            }
        }
        return nil
    }

    static var dockHides: Bool { UserDefaults(suiteName: "com.apple.dock")?.bool(forKey: "autohide") ?? false }

    /// Brings an auto-hidden Dock up the way a person does: pointer to the edge.
    static func revealDock() {
        let main = CGDisplayBounds(CGMainDisplayID())
        let side = UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation") ?? "bottom"
        let edge: CGPoint
        switch side {
        case "left": edge = CGPoint(x: main.minX + 1, y: main.midY)
        case "right": edge = CGPoint(x: main.maxX - 1, y: main.midY)
        default: edge = CGPoint(x: main.midX, y: main.maxY - 1)
        }
        Input.glide(to: edge)
        usleep(900_000)
    }

    static func dockItem(_ target: Target) -> AXUIElement? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return nil }
        let wanted = Set(target.names.map { $0.lowercased() })
        for list in children(AXUIElementCreateApplication(dock.processIdentifier)) {
            for item in children(list) {
                if let path = target.url?.standardizedFileURL.path,
                    let raw = attribute(item, kAXURLAttribute), CFGetTypeID(raw) == CFURLGetTypeID(),
                    (raw as! URL).standardizedFileURL.path == path
                {
                    return item
                }
                if let title = attribute(item, kAXTitleAttribute) as? String, wanted.contains(title.lowercased()) {
                    return item
                }
            }
        }
        return nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    /// The Dock may hide itself; a frame off every screen can't be clicked.
    private static func onScreen(_ frame: CGRect) -> Bool {
        guard frame.width > 4 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return ids.prefix(Int(count)).contains { CGDisplayBounds($0).contains(center) }
    }

    private static func waitFront(_ target: Target) -> Bool {
        let names = Set(target.names.map { $0.lowercased() })
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if let front = NSWorkspace.shared.frontmostApplication {
                if let id = target.bundleID, front.bundleIdentifier == id { return true }
                if let name = front.localizedName?.lowercased(), names.contains(name) { return true }
                // Some apps run a process with another id from inside their bundle.
                if let url = target.url?.standardizedFileURL.path, let path = front.bundleURL?.standardizedFileURL.path,
                    path == url || path.hasPrefix(url + "/")
                {
                    return true
                }
            }
            usleep(100_000)
        }
        return false
    }
}
