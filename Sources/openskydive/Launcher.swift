import AppKit
import ApplicationServices

/// Opens apps visibly: clicks the Dock icon when there is one, otherwise
/// types the name into Spotlight. Returns nil when neither worked, so the
/// caller can fall back to `open`.
enum Launcher {
    static func launch(_ app: String) -> String? {
        let target = resolve(app)
        // Already running: bring it forward, as clicking it in the Dock would.
        if let running = runningApp(target) {
            if let item = dockItem(target), let frame = AX.frame(item), onScreen(frame) {
                Input.click(at: CGPoint(x: frame.midX, y: frame.midY))
                if waitFront(target, from: nil) { return "from the Dock" }
            }
            running.activate()
            if waitFront(target, from: nil) {
                // In front with no window to see (closed to the menu bar,
                // minimized): reopen it, which is what a Dock click does.
                if !hasVisibleWindow(running.processIdentifier), let url = running.bundleURL {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: config)
                    for _ in 0..<15 where !hasVisibleWindow(running.processIdentifier) { usleep(100_000) }
                    return "(it was already open; its window brought back)"
                }
                return "(it was already open)"
            }
        }
        // An auto-hidden Dock needs the real pointer at the edge: not with a pointer of our own.
        if let item = dockItem(target), !(Input.ownPointer && dockHides) {
            var frame = AX.frame(item)
            if frame.map(onScreen) != true || dockHides {
                revealDock()
                frame = AX.frame(item)
            }
            if let frame, onScreen(frame) {
                let point = CGPoint(x: frame.midX, y: frame.midY)
                Overlay.shared.point(point, click: true)
                Input.click(at: point)
                if waitFront(target, from: nil) { return "from the Dock" }
            }
        }
        let before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let name = target.names.first(where: { !$0.contains(".") || $0.contains(" ") }) else { return nil }
        do {
            try Input.press("cmd+space")
            usleep(350_000)
            if name.allSatisfy(\.isASCII) { Input.type(name) } else { Input.paste(name) }
            usleep(700_000)
            try Input.press("return")
        } catch { return nil }
        // Spotlight's top hit can be another app: only a change to this one counts.
        return waitFront(target, from: before) ? "with Spotlight" : nil
    }

    /// Whether the app has a window on screen that is not minimized.
    static func hasVisibleWindow(_ pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
            let windows = value as? [AXUIElement]
        else { return true }  // Can't tell: don't reopen.
        return windows.contains { window in
            var minimized: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
            return (minimized as? Bool) != true
        }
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
        } else if let used = inUse(named: bare) {
            // Several installs can answer to one name (飞书.app and Lark.app,
            // both "Feishu"): the one the person has been running wins.
            url = used.bundleURL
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

    /// The running app with this name, file name or bundle name; when
    /// several match, the one open longest (the one in use, not one a
    /// previous attempt just launched by mistake).
    static func inUse(named name: String) -> NSRunningApplication? {
        let wanted = name.lowercased()
        let matches = NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular, let url = app.bundleURL else { return false }
            let info = Bundle(url: url)?.infoDictionary ?? [:]
            let names = ([app.localizedName, info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String,
                          url.deletingPathExtension().lastPathComponent,
                          FileManager.default.displayName(atPath: url.path)].compactMap { $0 } + localizedNames(url))
                .map { $0.lowercased() }.map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
            return names.contains(wanted)
        }
        return matches.min { ($0.launchDate ?? .distantFuture) < ($1.launchDate ?? .distantFuture) }
    }

    /// The app's names in Chinese and Japanese, which people say even when
    /// the system runs in English (Lark.app is 飞书).
    static func localizedNames(_ url: URL) -> [String] {
        var names: [String] = []
        for lang in ["zh-Hans", "zh_CN", "zh-Hant", "zh_TW", "ja", "ko"] {
            let file = url.appendingPathComponent("Contents/Resources/\(lang).lproj/InfoPlist.strings")
            guard let dict = NSDictionary(contentsOf: file) as? [String: Any] else { continue }
            names += [dict["CFBundleDisplayName"], dict["CFBundleName"]].compactMap { $0 as? String }
        }
        return names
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
                    + localizedNames(url).map { $0.lowercased() }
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

    static func runningApp(_ target: Target) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { app in
            if let id = target.bundleID, app.bundleIdentifier == id { return true }
            if let url = target.url?.standardizedFileURL.path, let path = app.bundleURL?.standardizedFileURL.path,
                path == url
            {
                return true
            }
            return false
        }
    }

    private static func waitFront(_ target: Target, from before: pid_t?) -> Bool {
        let names = Set(target.names.map { $0.lowercased() })
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if let front = NSWorkspace.shared.frontmostApplication,
                before == nil || front.processIdentifier != before || target.bundleID == front.bundleIdentifier
            {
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
