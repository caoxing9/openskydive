import AppKit
import ApplicationServices

/// One element's attributes, read in a single round trip.
struct AXInfo {
    var role = ""
    var subrole = ""
    var title = ""
    var description = ""
    var value = ""
    var placeholder = ""
    var identifier = ""
    var frame: CGRect?
    var enabled = true
    var children: [AXUIElement] = []

    /// `button`, `textfield`, `searchfield`… — the AX role without its prefix.
    var kind: String {
        let special = ["AXSearchField", "AXSecureTextField", "AXTabButton", "AXDialog", "AXSwitch", "AXToggle"]
        let base = special.contains(subrole) ? subrole : role
        return base.hasPrefix("AX") ? String(base.dropFirst(2)).lowercased() : base.lowercased()
    }

    /// What a person would call it.
    var label: String {
        for candidate in [title, description, placeholder] where !candidate.isEmpty {
            return candidate
        }
        if kind == "statictext" || kind == "heading" { return value }
        // Window buttons and the like are named only by their subrole.
        if subrole.hasPrefix("AX") && subrole.hasSuffix("Button") && subrole != "AXTabButton" {
            return String(subrole.dropFirst(2).dropLast(6)).lowercased()
        }
        return ""
    }
}

enum AX {
    static let attributeNames: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXValueAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute,
        kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXChildrenAttribute,
    ]

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func info(_ element: AXUIElement) -> AXInfo {
        var values: CFArray?
        var info = AXInfo()
        guard
            AXUIElementCopyMultipleAttributeValues(
                element, attributeNames as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
            let array = values as? [AnyObject], array.count == attributeNames.count
        else { return info }

        func string(_ i: Int) -> String {
            let v = array[i]
            if let s = v as? String { return s }
            if let n = v as? NSNumber, CFGetTypeID(v) != AXValueGetTypeID() { return n.stringValue }
            return ""
        }
        info.role = string(0)
        info.subrole = string(1)
        info.title = string(2)
        info.description = string(3)
        // A password field's content is never read: not into the outline, not
        // to the model, not into the log.
        info.value = info.subrole == "AXSecureTextField" ? "" : string(4)
        info.placeholder = string(5)
        info.identifier = string(6)
        if let p = point(array[7]), let s = size(array[8]) {
            info.frame = CGRect(origin: p, size: s)
        }
        if let n = array[9] as? NSNumber, CFGetTypeID(array[9]) != AXValueGetTypeID() {
            info.enabled = n.boolValue
        }
        if let children = array[10] as? [AXUIElement] {
            info.children = children
        }
        return info
    }

    private static func point(_ value: AnyObject) -> CGPoint? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let v = value as! AXValue
        var p = CGPoint.zero
        return AXValueGetType(v) == .cgPoint && AXValueGetValue(v, .cgPoint, &p) ? p : nil
    }

    private static func size(_ value: AnyObject) -> CGSize? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let v = value as! AXValue
        var s = CGSize.zero
        return AXValueGetType(v) == .cgSize && AXValueGetValue(v, .cgSize, &s) ? s : nil
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = attribute(element, kAXPositionAttribute).flatMap(point),
            let s = attribute(element, kAXSizeAttribute).flatMap(size)
        else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    // MARK: The frontmost app

    private static var prepared = Set<pid_t>()
    private static let preparedLock = NSLock()

    static var frontmost: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }

    /// The app's root element, with Chromium/Electron's tree switched on
    /// (they build it only when asked) and a short messaging timeout so a
    /// hung app cannot hang us.
    static func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        let needsPrepare = preparedLock.withLock { prepared.insert(pid).inserted }
        if needsPrepare {
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        return app
    }

    static func focusedWindow(_ app: AXUIElement) -> AXUIElement? {
        element(app, kAXFocusedWindowAttribute) ?? windows(app).first
    }

    static func windows(_ app: AXUIElement) -> [AXUIElement] {
        attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    static func focusedElement(_ app: AXUIElement) -> AXUIElement? {
        element(app, kAXFocusedUIElementAttribute)
    }
}

// MARK: - Snapshots

/// Ids handed out by the latest `observe`, so agents can say "click e12".
enum Registry {
    private static var elements: [String: AXUIElement] = [:]
    private static let lock = NSLock()

    static func reset() {
        lock.lock()
        elements = [:]
        lock.unlock()
    }

    static func add(_ element: AXUIElement, as id: String) {
        lock.lock()
        elements[id] = element
        lock.unlock()
    }

    static func get(_ id: String) -> AXUIElement? {
        lock.lock()
        defer { lock.unlock() }
        return elements[id]
    }
}

/// A pruned, readable outline of what is on screen: the controls and text a
/// person would notice, with ids and frames, groups and wrappers folded away.
struct Outline {
    enum Scope: String {
        case window, app, menubar
    }

    var lines: [String] = []
    var count = 0
    var truncated = false
    let maxNodes: Int
    let deadline: Date
    let focused: AXUIElement?
    let clip: CGRect

    static let interactive: Set<String> = [
        "button", "textfield", "textarea", "searchfield", "securetextfield", "checkbox", "radiobutton",
        "popupbutton", "menubutton", "combobox", "link", "menuitem", "menubaritem", "slider", "incrementor",
        "disclosuretriangle", "tabbutton", "colorwell", "datefield", "switch", "toggle", "stepper",
    ]
    static let textual: Set<String> = ["statictext", "heading", "image"]
    static let headers: Set<String> = ["window", "sheet", "dialog", "popover", "menu", "webarea", "menubar", "tabgroup"]
    /// Controls whose text children only repeat their own label.
    static let labelled: Set<String> = [
        "button", "link", "menuitem", "menubaritem", "checkbox", "radiobutton", "popupbutton", "menubutton", "tabbutton",
    ]

    init(maxNodes: Int, focused: AXUIElement?, clip: CGRect, budget: TimeInterval = 1.5) {
        self.maxNodes = maxNodes
        self.focused = focused
        self.clip = clip
        self.deadline = Date().addingTimeInterval(budget)
    }

    mutating func walk(
        _ element: AXUIElement, depth: Int = 0, insideLabelled: Bool = false, level: Int = 0, within: CGRect? = nil
    ) {
        let clip = within ?? self.clip
        if count >= maxNodes || Date() > deadline {
            truncated = true
            return
        }
        guard level < 60 else { return }
        let info = AX.info(element)
        let kind = info.kind

        // Off-screen containers: what is inside is off screen too.
        if let frame = info.frame, frame.width > 0, frame.height > 0, !frame.intersects(clip),
            !Outline.headers.contains(kind)
        {
            return
        }

        var printed = false
        let visible = info.frame.map { $0.width > 0 && $0.height > 0 } ?? true
        if visible {
            if Outline.interactive.contains(kind) {
                var label = info.label
                if label.isEmpty && Outline.labelled.contains(kind) {
                    label = Outline.text(in: info.children, budget: 3)
                }
                emit(element, info, kind: kind, label: label, depth: depth)
                printed = true
            } else if Outline.textual.contains(kind) && !insideLabelled {
                let label = info.label
                if !label.isEmpty {
                    emit(element, info, kind: kind, label: label, depth: depth)
                    printed = true
                }
            } else if Outline.headers.contains(kind) {
                emit(element, info, kind: kind, label: info.label, depth: depth)
                printed = true
            }
        }

        let childInside = insideLabelled || Outline.labelled.contains(kind)
        // What a scroll view or web page has scrolled away is not on screen.
        var childClip = clip
        if kind == "scrollarea" || kind == "webarea", let frame = info.frame, frame.width > 0, frame.height > 0 {
            childClip = clip.intersection(frame)
        }
        for child in info.children {
            walk(
                child, depth: printed ? depth + 1 : depth, insideLabelled: childInside, level: level + 1,
                within: childClip)
            if truncated { return }
        }
    }

    private mutating func emit(_ element: AXUIElement, _ info: AXInfo, kind: String, label: String, depth: Int) {
        count += 1
        let id = "e\(count)"
        Registry.add(element, as: id)
        var line = String(repeating: "  ", count: min(depth, 12)) + "\(id) \(kind)"
        if !label.isEmpty { line += " \"\(Outline.clean(label, 90))\"" }
        let isText = ["textfield", "textarea", "searchfield", "combobox"].contains(kind)
        if isText || kind == "checkbox" || kind == "radiobutton" || kind == "slider" || kind == "switch" {
            if !info.value.isEmpty && info.value != label {
                line += " = \"\(Outline.clean(info.value, 90))\""
            }
        }
        if let frame = info.frame {
            let px = Screen.toPixels(frame)
            line += " [\(Int(px.minX)),\(Int(px.minY)) \(Int(px.width))x\(Int(px.height))]"
        }
        if !info.enabled { line += " disabled" }
        if let focused, CFEqual(focused, element) { line += " focused" }
        lines.append(line)
    }

    static func text(in children: [AXUIElement], budget: Int) -> String {
        guard budget > 0 else { return "" }
        var parts: [String] = []
        for child in children.prefix(8) {
            let info = AX.info(child)
            let label = info.label
            if !label.isEmpty {
                parts.append(label)
            } else {
                let inner = text(in: info.children, budget: budget - 1)
                if !inner.isEmpty { parts.append(inner) }
            }
            if parts.joined(separator: " ").count > 80 { break }
        }
        return parts.joined(separator: " ")
    }

    static func clean(_ s: String, _ limit: Int) -> String {
        var t = s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "'")
        t = t.trimmingCharacters(in: .whitespaces)
        return t.count > limit ? String(t.prefix(limit)) + "…" : t
    }
}

// MARK: - Finding elements

struct Match {
    let element: AXUIElement
    let info: AXInfo
    let score: Int
    let order: Int
}

enum Finder {
    /// Elements of the frontmost app whose name, value or placeholder
    /// matches `text`, best first: exact, then prefix, then containing.
    static func find(text: String, kind: String?, limit: Int = 10, includeMenus: Bool = false) -> [Match] {
        guard let pid = AX.frontmost?.processIdentifier else { return [] }
        let app = AX.application(pid)
        let needle = text.lowercased().trimmingCharacters(in: .whitespaces)
        let wantedKind = kind.map { k -> String in
            let l = k.lowercased()
            return l.hasPrefix("ax") ? String(l.dropFirst(2)) : l
        }
        var roots = AX.windows(app)
        if roots.isEmpty, let w = AX.focusedWindow(app) { roots = [w] }
        if includeMenus || (wantedKind?.contains("menu") ?? false), let bar = AX.element(app, kAXMenuBarAttribute) {
            roots.append(bar)
        }

        var matches: [Match] = []
        var queue: [(AXUIElement, Int)] = roots.map { ($0, 0) }
        var visited = 0
        var order = 0
        let deadline = Date().addingTimeInterval(1.5)
        while !queue.isEmpty && visited < 5000 && Date() < deadline {
            let (element, level) = queue.removeFirst()
            visited += 1
            let info = AX.info(element)
            if level < 60 {
                queue.append(contentsOf: info.children.map { ($0, level + 1) })
            }
            if let wantedKind, info.kind != wantedKind { continue }
            var best = 0
            for field in [info.label, info.title, info.description, info.value, info.placeholder, info.identifier] {
                let f = field.lowercased().trimmingCharacters(in: .whitespaces)
                guard !f.isEmpty else { continue }
                if f == needle {
                    best = max(best, 3)
                } else if f.hasPrefix(needle) {
                    best = max(best, 2)
                } else if f.contains(needle) {
                    best = max(best, 1)
                }
            }
            guard best > 0 else { continue }
            // Prefer things you can act on, and that are visible and enabled.
            if Outline.interactive.contains(info.kind) { best += 1 }
            if !info.enabled { best -= 2 }
            if let frame = info.frame, frame.width <= 0 || frame.height <= 0 { best -= 2 }
            order += 1
            matches.append(Match(element: element, info: info, score: best, order: order))
        }
        matches.sort { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
        return Array(matches.prefix(limit))
    }
}

// MARK: - Where things stand

enum Status {
    /// One line on what is in front: app, window, focused control.
    static func summary() -> String {
        guard let running = AX.frontmost else { return "No app is in front." }
        let app = AX.application(running.processIdentifier)
        var parts = ["\(running.localizedName ?? "?") (\(running.bundleIdentifier ?? "?"))"]
        if let window = AX.focusedWindow(app) {
            let title = AX.info(window).title
            parts.append("window \"\(Outline.clean(title, 80))\"")
        }
        if let focused = AX.focusedElement(app) {
            let info = AX.info(focused)
            var f = "focused \(info.kind)"
            if !info.label.isEmpty { f += " \"\(Outline.clean(info.label, 60))\"" }
            if !info.value.isEmpty && info.value != info.label { f += " = \"\(Outline.clean(info.value, 60))\"" }
            parts.append(f)
        }
        return parts.joined(separator: " — ")
    }

    /// A cheap fingerprint of the front app's state, for telling when the UI
    /// has stopped changing.
    static func signature() -> String {
        guard let running = AX.frontmost else { return "" }
        let app = AX.application(running.processIdentifier)
        var parts = [String(running.processIdentifier)]
        if let window = AX.focusedWindow(app) {
            let info = AX.info(window)
            parts.append(info.title)
            parts.append(info.frame.map { "\($0)" } ?? "")
            parts.append(String(info.children.count))
            for child in info.children.prefix(30) {
                parts.append(String(AX.info(child).children.count))
            }
        }
        if let focused = AX.focusedElement(app) {
            let info = AX.info(focused)
            parts.append(info.role + info.value.prefix(200))
        }
        parts.append(String(AX.windows(app).count))
        return parts.joined(separator: "|")
    }
}
