import AppKit
import ApplicationServices

/// An element, a point, or both, that an action is aimed at.
struct Resolved {
    var element: AXUIElement?
    var info: AXInfo?
    /// Global screen points.
    var point: CGPoint?
    var label: String
}

final class Toolbox {
    /// The app the last outline was read from.
    var seenApp: pid_t = 0
    static let instructions = """
        openskydive lets you see and drive this Mac. It is fast when you let it do several things per call:
        1. `observe` once to get the front app's controls as an outline with ids (e12) and frames.
           Add a screenshot only when the outline is not enough (canvas, images, games).
        2. Chain the steps you are sure of in one `act` call, aiming at ids, visible text ("Save"),
           role-qualified text ("button:Save") or "x,y" screenshot pixels. It waits for the UI to settle
           between steps by itself, stops at the first failure, and returns the new outline.
        3. Use `wait_for` inside `act` instead of guessing delays.
        Coordinates are always screenshot pixels. If a call answers that the person pressed Esc,
        they have taken over: stop and ask them before touching the screen again.
        """

    static let pressable: Set<String> = [
        "button", "link", "checkbox", "radiobutton", "menuitem", "menubaritem", "popupbutton", "menubutton",
        "tabbutton", "disclosuretriangle", "switch", "toggle",
    ]
    static let textInputs: Set<String> = ["textfield", "textarea", "searchfield", "securetextfield", "combobox"]
    static let knownKinds: Set<String> = Outline.interactive.union(Outline.textual).union(Outline.headers)
        .union(["row", "cell", "group", "list", "table", "outline", "toolbar", "scrollarea"])

    // MARK: Definitions

    private static let target: JSON = [
        "type": "string",
        "description":
            "What to aim at: an id from observe (\"e12\"), visible text (\"Save\"), role:text (\"button:Save\", \"textfield:Search\"), or \"x,y\" in screenshot pixels.",
    ]

    private static let stepProperties: JSON = [
        "action": [
            "type": "string",
            "enum": ["click", "type", "key", "scroll", "drag", "open", "wait", "wait_for"],
        ],
        "target": target,
        "text": ["type": "string", "description": "type: the text. wait_for: the text to wait for."],
        "keys": [
            "type": "string",
            "description": "key: a combination such as \"cmd+t\", \"return\", \"cmd+shift+4\"; several separated by spaces.",
        ],
        "button": ["type": "string", "enum": ["left", "right", "middle"]],
        "count": ["type": "integer", "description": "click: 2 for a double click."],
        "modifiers": ["type": "array", "items": ["type": "string"], "description": "click: held keys, e.g. [\"cmd\"]."],
        "replace": ["type": "boolean", "description": "type: select all first, replacing what is there."],
        "submit": ["type": "boolean", "description": "type: press Return afterwards."],
        "direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
        "amount": ["type": "integer", "description": "scroll: lines (default 5)."],
        "from": target,
        "to": target,
        "app": ["type": "string", "description": "open: the app's name as the person says it or as it shows on screen (飞书, 微信, Safari). Never guess a bundle id."],
        "url": ["type": "string", "description": "open: a URL or file path."],
        "ms": ["type": "integer", "description": "wait: milliseconds."],
        "role": ["type": "string", "description": "wait_for: only elements of this role."],
        "gone": ["type": "boolean", "description": "wait_for: wait for the text to disappear instead."],
        "timeout_ms": ["type": "integer", "description": "wait_for: give up after this long (default 5000)."],
    ]

    let definitions: [JSON] = {
        func tool(_ name: String, _ description: String, _ properties: JSON, _ required: [String] = []) -> JSON {
            ["name": name, "description": description, "inputSchema": ["type": "object", "properties": properties, "required": required]]
        }
        let observeProps: JSON = [
            "screenshot": ["type": "boolean", "description": "Attach a screenshot (default false)."],
            "scope": [
                "type": "string", "enum": ["window", "app", "menubar"],
                "description": "window (default): the focused window plus open menus and dialogs; app: every window; menubar: the app's menus.",
            ],
            "max_nodes": ["type": "integer", "description": "Most elements to list (default 300)."],
        ]
        let p = Toolbox.stepProperties
        func pick(_ keys: [String]) -> JSON { p.filter { keys.contains($0.key) } }
        let after: JSON = ["observe": ["type": "boolean", "description": "Return the outline afterwards (default false)."]]
        return [
            tool(
                "observe",
                "See what is on screen: the front app, its windows and an outline of its controls and text with ids and frames (screenshot pixels). Cheap; screenshot optional.",
                observeProps),
            tool(
                "act",
                "Do several steps in a row, fast: each waits for the UI to settle, the first failure stops the rest. Returns what each step did and the outline afterwards.",
                [
                    "steps": [
                        "type": "array",
                        "description": "Steps in order, each {action, …} with the same arguments as the single tools.",
                        "items": ["type": "object", "properties": p, "required": ["action"]],
                    ],
                    "observe": ["type": "boolean", "description": "Return the outline afterwards (default true)."],
                    "screenshot": ["type": "boolean", "description": "Attach a screenshot afterwards (default false)."],
                ], ["steps"]),
            tool("click", "Click an element or point with the mouse.",
                pick(["target", "button", "count", "modifiers"]).merging(after) { a, _ in a }, ["target"]),
            tool("type", "Type text, into a target if given (focusing it first), else wherever the focus is.",
                pick(["text", "target", "replace", "submit"]).merging(after) { a, _ in a }, ["text"]),
            tool("key", "Press keys: \"cmd+t\", \"return\", \"escape\", \"cmd+shift+4\"; several separated by spaces.",
                pick(["keys"]).merging(after) { a, _ in a }, ["keys"]),
            tool("scroll", "Scroll at a target (default: the focused window).",
                pick(["target", "direction", "amount"]).merging(after) { a, _ in a }, ["direction"]),
            tool("drag", "Drag from one target to another.", pick(["from", "to"]).merging(after) { a, _ in a }, ["from", "to"]),
            tool("open", "Open an app by its name (clicks its Dock icon, else Spotlight), a URL or a file, and bring it to the front.",
                pick(["app", "url"]).merging(after) { a, _ in a }),
            tool(
                "arrange",
                "Lay items out in a shape by dragging each with the mouse, in one call. Without items it arranges every desktop icon (other apps are hidden first). Use it for requests like arranging the desktop into a heart.",
                [
                    "shape": ["type": "string", "enum": Toolbox.shapes],
                    "items": ["type": "array", "items": ["type": "string"], "description": "Targets to move; default every desktop icon."],
                    "size": ["type": "integer", "description": "Height in screenshot pixels; default 60% of the screen."],
                ], ["shape"]),
            tool(
                "find", "Find elements by text in the front app without a full observe; returns ids to aim at.",
                [
                    "text": ["type": "string"], "role": ["type": "string"],
                    "limit": ["type": "integer", "description": "Default 10."],
                ], ["text"]),
            tool(
                "permissions",
                "Check (and with request: true, ask for) the Accessibility and Screen Recording permissions this needs.",
                ["request": ["type": "boolean"]]),
        ]
    }()

    // MARK: Calls

    func call(_ name: String, _ args: JSON) -> ToolResult {
        if Takeover.consume() {
            return .error(
                "The person pressed Esc and took over the screen. Stop, and ask them before doing anything else on it.")
        }
        if name != "permissions" && !AX.isTrusted {
            return .error(
                "openskydive needs the Accessibility permission. Call `permissions` with request: true, then have the person allow the app that launched this server (System Settings → Privacy & Security → Accessibility) and restart it."
            )
        }
        Screen.refresh()
        do {
            switch name {
            case "observe":
                return try observe(args)
            case "act":
                return try act(args)
            case "find":
                return try find(args)
            case "arrange":
                Overlay.shared.active()
                return ToolResult(text: try arrange(args) + "\nNow: \(Status.summary())")
            case "permissions":
                return permissions(args)
            case "click", "type", "key", "scroll", "drag", "open":
                Overlay.shared.active()
                let done = try perform(name, args)
                settle()
                var text = "\(done)\nNow: \(Status.summary())"
                if bool(args["observe"]) {
                    text += "\n\n" + outline(scope: .window, maxNodes: 300)
                }
                return ToolResult(text: text)
            default:
                return .error("Unknown tool \(name).")
            }
        } catch let error as ToolError {
            return .error(error.description)
        } catch {
            return .error("\(error)")
        }
    }

    // MARK: Observe

    private func observe(_ args: JSON) throws -> ToolResult {
        let scope = Outline.Scope(rawValue: args["scope"] as? String ?? "window") ?? .window
        let maxNodes = int(args["max_nodes"]) ?? 300
        var result = ToolResult(text: outline(scope: scope, maxNodes: maxNodes))
        if bool(args["screenshot"]) {
            if Screen.canCapture {
                result.image = try Screen.screenshot()
            } else {
                result.text +=
                    "\n\n(No screenshot: the Screen Recording permission is missing. Call `permissions` with request: true.)"
            }
        }
        return result
    }

    func outline(scope: Outline.Scope, maxNodes: Int) -> String {
        guard let running = AX.frontmost else { return "No app is in front." }
        seenApp = running.processIdentifier
        let app = AX.application(running.processIdentifier)
        let focused = AX.focusedElement(app)
        Registry.reset()
        Screen.refresh()

        let size = Screen.imageSize
        var header: [String] = [
            "App: \(running.localizedName ?? "?") (\(running.bundleIdentifier ?? "?"))",
            String(
                format: "Screen: display %u, %d×%d screenshot pixels (1 px = %.2f pt). Every coordinate here and in actions is in screenshot pixels.",
                Screen.displayID, Int(size.width), Int(size.height), Double(Screen.scale)),
        ]
        let windows = AX.windows(app)
        let focusedWindow = AX.focusedWindow(app)
        if !windows.isEmpty {
            let titles = windows.prefix(12).map { w -> String in
                let t = "\"\(Outline.clean(AX.info(w).title, 60))\""
                if let focusedWindow, CFEqual(w, focusedWindow) { return t + " (focused)" }
                return t
            }
            header.append("Windows: " + titles.joined(separator: ", "))
        }

        var roots: [AXUIElement] = []
        switch scope {
        case .window:
            if let focusedWindow { roots.append(focusedWindow) }
            // Open menus, and dialogs or panels beside the main window.
            for child in AX.attribute(app, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                let info = AX.info(child)
                if info.role == "AXMenu" { roots.append(child) }
            }
            for w in windows where !(focusedWindow.map { CFEqual(w, $0) } ?? false) {
                let sub = AX.info(w).subrole
                if ["AXDialog", "AXSystemDialog", "AXFloatingWindow"].contains(sub) { roots.append(w) }
            }
        case .app:
            roots = windows
        case .menubar:
            if let bar = AX.element(app, kAXMenuBarAttribute) { roots.append(bar) }
        }

        var clip = CGRect.null
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        if CGGetActiveDisplayList(16, &ids, &count) == .success {
            for id in ids.prefix(Int(count)) { clip = clip.union(CGDisplayBounds(id)) }
        }
        if clip.isNull { clip = Screen.bounds }

        var outline = Outline(maxNodes: maxNodes, focused: focused, clip: clip)
        for root in roots {
            outline.walk(root)
        }
        var text = header.joined(separator: "\n") + "\n\n" + outline.lines.joined(separator: "\n")
        if outline.lines.isEmpty {
            text +=
                "(No accessible elements. The app may draw its own UI: take a screenshot and aim at \"x,y\" pixels.)"
        }
        if outline.truncated {
            text += "\n… more elements not listed (raise max_nodes, or use find)."
        }
        return text
    }

    private func find(_ args: JSON) throws -> ToolResult {
        guard let text = args["text"] as? String, !text.isEmpty else { throw ToolError("find needs text.") }
        let matches = Finder.find(
            text: text, kind: args["role"] as? String, limit: int(args["limit"]) ?? 10, includeMenus: true)
        if matches.isEmpty {
            return ToolResult(text: "Nothing in \(AX.frontmost?.localizedName ?? "the front app") matches \"\(text)\".")
        }
        var lines: [String] = []
        for (i, m) in matches.enumerated() {
            let id = "f\(i + 1)"
            Registry.add(m.element, as: id)
            var line = "\(id) \(m.info.kind)"
            let label = m.info.label.isEmpty ? m.info.value : m.info.label
            if !label.isEmpty { line += " \"\(Outline.clean(label, 90))\"" }
            if let frame = m.info.frame {
                let px = Screen.toPixels(frame)
                line += " [\(Int(px.minX)),\(Int(px.minY)) \(Int(px.width))x\(Int(px.height))]"
            }
            if !m.info.enabled { line += " disabled" }
            lines.append(line)
        }
        return ToolResult(text: lines.joined(separator: "\n"))
    }

    // MARK: Act

    /// Told what each step is about to do, in words for the person (the
    /// live capsule's status line shows it).
    static var progress: ((String) -> Void)?

    /// A step as the person would say it: "点击 发送", "输入“你好”".
    static func saying(_ action: String, _ a: JSON) -> String {
        func what(_ value: Any?) -> String? {
            guard let value else { return nil }
            let text = "\(value)".trimmingCharacters(in: .whitespacesAndNewlines)
            // Ids (e12) and coordinates mean nothing to a person.
            if text.isEmpty || text.range(of: #"^e\d+$"#, options: .regularExpression) != nil
                || text.range(of: #"^-?\d+(\.\d+)?\s*,\s*-?\d+(\.\d+)?$"#, options: .regularExpression) != nil
            {
                return nil
            }
            // "button:Save" → "Save".
            if let colon = text.firstIndex(of: ":"), !text[..<colon].contains(" "), text[..<colon].count < 14 {
                return Outline.clean(String(text[text.index(after: colon)...]), 24)
            }
            return Outline.clean(text, 24)
        }
        let target = what(a["target"])
        switch action {
        case "click": return target.map { L("Clicking \($0)", "点击 \($0)") } ?? L("Clicking", "点击")
        case "type": return what(a["text"]).map { L("Typing “\($0)”", "输入“\($0)”") } ?? L("Typing", "输入")
        case "key": return L("Pressing \(a["keys"] ?? "")", "按 \(a["keys"] ?? "")")
        case "open":
            let name = what(a["app"]) ?? what(a["url"]) ?? ""
            return L("Opening \(name)", "打开 \(name)")
        case "scroll": return L("Scrolling", "滚动")
        case "drag": return L("Dragging", "拖动")
        case "wait", "wait_for": return L("Waiting", "等待")
        case "observe", "find", "screenshot": return L("Looking at the screen", "查看屏幕")
        case "arrange": return L("Arranging the desktop", "排列桌面图标")
        case "act":
            let first = (a["steps"] as? [JSON])?.first
            return first.map { saying($0["action"] as? String ?? "", $0) } ?? L("Working", "操作中")
        default: return L("Working", "操作中")
        }
    }

    private func act(_ args: JSON) throws -> ToolResult {
        guard let steps = args["steps"] as? [JSON], !steps.isEmpty else { throw ToolError("act needs steps.") }
        Overlay.shared.active()
        var log: [String] = []
        var failed = false
        for (i, step) in steps.enumerated() {
            if Takeover.requested {
                log.append("\(i + 1). stopped: the person pressed Esc and took over. Ask them before going on.")
                _ = Takeover.consume()
                failed = true
                break
            }
            let action = step["action"] as? String ?? ""
            Toolbox.progress?(Toolbox.saying(action, step))
            do {
                let done = try perform(action, step)
                log.append("\(i + 1). \(done)")
                if !["wait", "wait_for"].contains(action) { settle() }
                Overlay.shared.active()
            } catch {
                log.append("\(i + 1). failed (\(action)): \(error)")
                if i + 1 < steps.count { log.append("   the remaining \(steps.count - i - 1) step(s) were not run.") }
                failed = true
                break
            }
        }
        var text = log.joined(separator: "\n") + "\n\nNow: \(Status.summary())"
        if args["observe"] as? Bool ?? true {
            text += "\n\n" + outline(scope: .window, maxNodes: int(args["max_nodes"]) ?? 300)
        }
        var result = ToolResult(text: text, isError: failed)
        if bool(args["screenshot"]) && Screen.canCapture {
            result.image = try? Screen.screenshot()
        }
        return result
    }

    private func perform(_ action: String, _ args: JSON) throws -> String {
        switch action {
        case "click":
            return try click(args)
        case "type":
            return try type(args)
        case "key":
            guard let keys = args["keys"] as? String, !keys.isEmpty else { throw ToolError("key needs keys.") }
            for combo in keys.split(separator: " ") {
                try Input.press(String(combo))
                usleep(25_000)
            }
            return "pressed \(keys)"
        case "scroll":
            return try scroll(args)
        case "drag":
            let from = try resolve(args["from"])
            let to = try resolve(args["to"])
            guard let a = from.point, let b = to.point else { throw ToolError("drag needs targets with a position.") }
            Input.drag(from: a, to: b)
            return "dragged \(from.label) to \(to.label)"
        case "open":
            return try open(args)
        case "wait":
            let ms = min(max(int(args["ms"]) ?? 500, 0), 30_000)
            usleep(useconds_t(ms) * 1000)
            return "waited \(ms) ms"
        case "wait_for":
            return try waitFor(args)
        default:
            throw ToolError("Unknown action \"\(action)\".")
        }
    }

    private func click(_ args: JSON) throws -> String {
        let r = try resolve(args["target"])
        guard let button = Input.Button(rawValue: args["button"] as? String ?? "left") else {
            throw ToolError("button is left, right or middle.")
        }
        let count = max(1, int(args["count"]) ?? 1)
        let flags = try modifiers(args["modifiers"])
        if let p = r.point { Overlay.shared.point(p, click: true) }

        // The agent's pointer has gone there and rippled; a control that can be
        // pressed is pressed through Accessibility, anything else gets a click.
        // With the real pointer (OPENSKYDIVE_POINTER=real) it clicks, like a
        // person would, and pressing is the fallback.
        if let element = r.element, let info = r.info, button == .left, count == 1, flags.isEmpty,
            r.point == nil || !Input.glides || Input.ownPointer,
            Toolbox.pressable.contains(info.kind), AX.actions(element).contains(kAXPressAction)
        {
            let error = AXUIElementPerformAction(element, kAXPressAction as CFString)
            // cannotComplete: the app is busy with what we pressed (a modal opened).
            if error == .success || error == .cannotComplete {
                return "pressed \(r.label)"
            }
        }
        guard let point = r.point else { throw ToolError("\(r.label) has no position on screen to click.") }
        Input.click(at: point, button: button, count: count, flags: flags)
        return (count == 2 ? "double-clicked " : button == .left ? "clicked " : "\(button.rawValue)-clicked ") + r.label
    }

    private func type(_ args: JSON) throws -> String {
        guard let text = args["text"] as? String else { throw ToolError("type needs text.") }
        var into = ""
        if args["target"] != nil {
            let r = try resolve(args["target"])
            try focus(r)
            into = " into \(r.label)"
            usleep(40_000)
        }
        // Into the app in front alone, never the system's keyboard stream:
        // first written into the field through Accessibility, else as key
        // events posted to that app, so the person can go on typing elsewhere.
        let pid = Input.ownPointer ? AX.frontmost?.processIdentifier : nil
        if let pid, Input.insert(text, into: pid, replace: bool(args["replace"])) {
            // Written.
        } else {
            try Input.keys(to: pid) {
                if bool(args["replace"]) {
                    try Input.press("cmd+a")
                    usleep(20_000)
                }
                if text.count > 60 {
                    Input.paste(text)
                } else {
                    Input.type(text)
                }
            }
        }
        if bool(args["submit"]) {
            usleep(30_000)
            try Input.keys(to: pid) { try Input.press("return") }
        }
        let shown = Outline.clean(text, 60)
        return "typed \"\(shown)\"\(into)" + (bool(args["submit"]) ? " and pressed return" : "")
    }

    private func focus(_ r: Resolved) throws {
        if let p = r.point { Overlay.shared.point(p, click: true) }
        if let element = r.element, let info = r.info, Toolbox.textInputs.contains(info.kind),
            r.point == nil || !Input.glides || Input.ownPointer
        {
            AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            if let pid = AX.frontmost?.processIdentifier, let now = AX.focusedElement(AX.application(pid)),
                CFEqual(now, element)
            {
                return
            }
        }
        guard let point = r.point else { throw ToolError("\(r.label) has no position on screen to focus.") }
        Input.click(at: point)
    }

    private func scroll(_ args: JSON) throws -> String {
        let direction = args["direction"] as? String ?? "down"
        let amount = max(1, int(args["amount"]) ?? 5)
        var point: CGPoint?
        var label = "the focused window"
        if args["target"] != nil {
            let r = try resolve(args["target"])
            point = r.point
            label = r.label
        } else if let pid = AX.frontmost?.processIdentifier, let w = AX.focusedWindow(AX.application(pid)),
            let f = AX.frame(w)
        {
            point = CGPoint(x: f.midX, y: f.midY)
        }
        if let point { Overlay.shared.point(point, click: false) }
        switch direction {
        case "up": Input.scroll(at: point, dx: 0, dy: -amount)
        case "down": Input.scroll(at: point, dx: 0, dy: amount)
        case "left": Input.scroll(at: point, dx: -amount, dy: 0)
        case "right": Input.scroll(at: point, dx: amount, dy: 0)
        default: throw ToolError("direction is up, down, left or right.")
        }
        return "scrolled \(direction) \(amount) at \(label)"
    }

    private func open(_ args: JSON) throws -> String {
        let app = (args["app"] as? String)?.trimmingCharacters(in: .whitespaces)
        let url = (args["url"] as? String)?.trimmingCharacters(in: .whitespaces)
        guard app?.isEmpty == false || url?.isEmpty == false else { throw ToolError("open needs app or url.") }
        // Apps open the way a person opens them: the Dock icon, else Spotlight.
        if let app, !app.isEmpty, url?.isEmpty != false, Input.glides, let how = Launcher.launch(app) {
            return "opened \(app) \(how)"
        }
        var arguments: [String] = []
        if let app, !app.isEmpty, let found = Launcher.resolve(app).url {
            arguments += ["-a", found.path]
        } else if let app, !app.isEmpty {
            let isBundle = app.contains(".") && !app.contains(" ") && !app.hasSuffix(".app")
            arguments += [isBundle ? "-b" : "-a", app]
        }
        if let url, !url.isEmpty { arguments.append(url) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = arguments
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw ToolError("Could not open \(app ?? url ?? ""): \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        // Wait for it to come to the front.
        if let app, !app.isEmpty {
            let wanted = app.lowercased().replacingOccurrences(of: ".app", with: "")
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if let front = AX.frontmost,
                    front.localizedName?.lowercased() == wanted || front.bundleIdentifier?.lowercased() == wanted
                {
                    break
                }
                usleep(50_000)
            }
        }
        return "opened " + [app, url].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func waitFor(_ args: JSON) throws -> String {
        guard let raw = args["text"] as? String, !raw.isEmpty else { throw ToolError("wait_for needs text.") }
        let (text, prefixed) = Toolbox.splitKind(raw)
        let role = args["role"] as? String ?? prefixed
        let gone = bool(args["gone"])
        let timeout = Double(min(max(int(args["timeout_ms"]) ?? 5000, 100), 60_000)) / 1000
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if Takeover.requested { throw ToolError("the person pressed Esc and took over.") }
            let found = !Finder.find(text: text, kind: role, limit: 1).isEmpty
            if found != gone {
                return String(format: "\"%@\" %@ after %.1f s", text, gone ? "went away" : "appeared", Date().timeIntervalSince(start))
            }
            usleep(120_000)
        }
        throw ToolError(String(format: "\"%@\" did not %@ within %.1f s.", text, gone ? "go away" : "appear", timeout))
    }

    private func permissions(_ args: JSON) -> ToolResult {
        if bool(args["request"]) {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        }
        let ax = AX.isTrusted
        let screen = Screen.canCapture
        var text = """
            Accessibility (read and drive the UI): \(ax ? "granted" : "missing")
            Screen Recording (screenshots): \(screen ? "granted" : "missing")
            """
        if !ax || !screen {
            text += """


                macOS grants these to the app that launched this server (your terminal, Claude, Codex, Aries…). \
                Allow it in System Settings → Privacy & Security → Accessibility / Screen Recording, \
                then quit and reopen that app.
                """
        }
        return ToolResult(text: text, isError: !ax)
    }

    // MARK: Targets

    /// Coordinates only mean something for the app they were read from: a
    /// click at "53,120" meant for Feishu must not land in whatever app
    /// came to the front since.
    private func checkCoordinates() throws {
        guard let front = AX.frontmost else { return }
        if seenApp != front.processIdentifier {
            throw ToolError(
                "\(front.localizedName ?? "Another app") is in front now and you haven't looked at it: observe (with a screenshot if needed) before aiming at coordinates."
            )
        }
    }

    func resolve(_ raw: Any?) throws -> Resolved {
        guard let raw else { throw ToolError("A target is needed.") }
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            if trimmed.range(of: #"^[ef]\d+$"#, options: .regularExpression) != nil {
                return try byId(trimmed)
            }
            let numbers = trimmed.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
            if numbers.count == 2, let x = numbers[0], let y = numbers[1] {
                try checkCoordinates()
                return try at(x, y)
            }
            let (text, kind) = Toolbox.splitKind(trimmed)
            return try byText(text, kind: kind)
        }
        if let o = raw as? JSON {
            if let id = o["id"] as? String { return try byId(id) }
            if let x = double(o["x"]), let y = double(o["y"]) {
                try checkCoordinates()
                return try at(x, y)
            }
            if let text = o["text"] as? String { return try byText(text, kind: o["role"] as? String) }
        }
        throw ToolError(
            "A target is an id from observe (\"e12\"), visible text (\"Save\"), role:text (\"button:Save\") or \"x,y\" in screenshot pixels."
        )
    }

    /// "button:Save" → ("Save", "button"); anything else is plain text.
    static let kindAliases = [
        "text_field": "textfield", "text field": "textfield", "input": "textfield", "field": "textfield",
        "text_area": "textarea", "text area": "textarea", "edit": "textfield", "searchfield": "textfield",
    ]

    static func splitKind(_ s: String) -> (String, String?) {
        if let colon = s.firstIndex(of: ":") {
            let raw = s[..<colon].lowercased()
            let kind = kindAliases[raw] ?? raw
            if knownKinds.contains(kind) {
                return (String(s[s.index(after: colon)...]).trimmingCharacters(in: .whitespaces), kind)
            }
        }
        return (s, nil)
    }

    private func at(_ x: Double, _ y: Double) throws -> Resolved {
        // Off the screenshot means a guess from another screen or an old
        // frame: clicking there hits the desktop or another app.
        let size = Screen.imageSize
        guard x >= 0, y >= 0, x < size.width, y < size.height else {
            throw ToolError(
                "(\(Int(x)), \(Int(y))) is outside the screen, which is \(Int(size.width))×\(Int(size.height)) screenshot pixels. Observe with a screenshot and aim at what you see.")
        }
        return Resolved(point: Screen.toPoints(CGPoint(x: x, y: y)), label: "(\(Int(x)), \(Int(y)))")
    }

    private func byId(_ id: String) throws -> Resolved {
        guard let element = Registry.get(id) else {
            throw ToolError("Unknown id \(id): ids come from the latest observe or find — observe again.")
        }
        let info = AX.info(element)
        guard !info.role.isEmpty else { throw ToolError("\(id) is no longer on screen — observe again.") }
        return Resolved(element: element, info: info, point: info.frame.map { CGPoint(x: $0.midX, y: $0.midY) }, label: describe(id, info))
    }

    private func byText(_ text: String, kind: String?) throws -> Resolved {
        let matches = Finder.find(text: text, kind: kind, limit: 1, includeMenus: kind?.contains("menu") ?? false)
        guard let m = matches.first else {
            let app = AX.frontmost?.localizedName ?? "the front app"
            throw ToolError("Nothing in \(app) matches \"\(kind.map { "\($0):" } ?? "")\(text)\" — observe to see what is there.")
        }
        return Resolved(
            element: m.element, info: m.info, point: m.info.frame.map { CGPoint(x: $0.midX, y: $0.midY) },
            label: describe(nil, m.info))
    }

    private func describe(_ id: String?, _ info: AXInfo) -> String {
        var s = id.map { "\($0) " } ?? ""
        s += info.kind
        let label = info.label.isEmpty ? info.value : info.label
        if !label.isEmpty { s += " \"\(Outline.clean(label, 50))\"" }
        return s
    }

    private func modifiers(_ raw: Any?) throws -> CGEventFlags {
        var flags: CGEventFlags = []
        for name in raw as? [String] ?? [] {
            guard let flag = Input.modifiers[name.lowercased()] else { throw ToolError("Unknown modifier \"\(name)\".") }
            flags.insert(flag)
        }
        return flags
    }

    // MARK: Settling

    /// Waits until the front app's state and the screen stop changing, so the
    /// next step sees the result of this one — no fixed sleeps.
    func settle(max: TimeInterval = 1.5) {
        let start = Date()
        usleep(30_000)
        var signature = Status.signature()
        var thumb = Screen.thumbnail()
        var stableSince = Date()
        while Date().timeIntervalSince(start) < max {
            if Takeover.requested { return }
            usleep(40_000)
            let s = Status.signature()
            let t = Screen.thumbnail()
            if s != signature || Toolbox.differs(t, thumb) {
                signature = s
                thumb = t
                stableSince = Date()
            } else if Date().timeIntervalSince(stableSince) >= 0.12 {
                return
            }
        }
    }

    static func differs(_ a: [UInt8]?, _ b: [UInt8]?) -> Bool {
        guard let a, let b, a.count == b.count else { return false }
        var changed = 0
        for i in 0..<a.count where abs(Int(a[i]) - Int(b[i])) > 24 {
            changed += 1
            if changed > 3 { return true }
        }
        return false
    }
}

// MARK: - Argument helpers

func bool(_ v: Any?) -> Bool { (v as? Bool) ?? ((v as? NSNumber)?.boolValue ?? false) }
func int(_ v: Any?) -> Int? { (v as? Int) ?? (v as? NSNumber)?.intValue ?? (v as? String).flatMap { Int($0) } }
func double(_ v: Any?) -> Double? {
    (v as? Double) ?? (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap { Double($0) }
}
