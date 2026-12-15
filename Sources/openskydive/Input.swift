import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Synthetic mouse and keyboard. Every event we post is tagged, so the Esc
/// takeover monitor can tell ours from the person's.
enum Input {
    static let tag: Int64 = 0x05C7_D1BE
    private static let source = CGEventSource(stateID: .hidSystemState)

    /// Where key events go: nil, the system (the front app, as a keyboard
    /// would); an app's pid, that app alone, so what the person types
    /// elsewhere and what we type don't mix. Set through `keys(to:)`.
    private static var keyTarget: pid_t?

    private static func post(_ event: CGEvent?) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: tag)
        if let keyTarget, event.type == .keyDown || event.type == .keyUp || event.type == .flagsChanged {
            event.postToPid(keyTarget)
        } else {
            event.post(tap: .cghidEventTap)
        }
    }

    /// Runs `body` with key events going to `pid` alone.
    static func keys<T>(to pid: pid_t?, _ body: () throws -> T) rethrows -> T {
        let before = keyTarget
        keyTarget = pid
        defer { keyTarget = before }
        return try body()
    }

    /// Writes `text` into the focused text field of `pid` through
    /// Accessibility, as typing at the caret would (or in place of all of it
    /// with `replace`), without a key event: nothing reaches the keyboard the
    /// person is using. Read back to be sure; false when the field doesn't
    /// take it (then keys go to the app instead). Never on password fields.
    static func insert(_ text: String, into pid: pid_t, replace: Bool) -> Bool {
        guard ownPointer, !text.contains("\n"),
            let field = AX.focusedElement(AX.application(pid))
        else { return false }
        let info = AX.info(field)
        guard ["AXTextField", "AXTextArea", "AXComboBox"].contains(info.role) || info.subrole == "AXSearchField",
            info.subrole != "AXSecureTextField"
        else { return false }
        func value() -> String {
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(field, kAXValueAttribute as CFString, &v)
            return v as? String ?? ""
        }
        let before = value()
        if !replace {
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable) == .success,
                settable.boolValue,
                AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success
            {
                let after = value()
                if after != before && after.contains(text) { return true }
            }
        }
        let whole = replace ? text : before + text
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &settable) == .success,
            settable.boolValue,
            AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, whole as CFString) == .success
        else { return false }
        return value() == whole
    }

    // MARK: Mouse

    enum Button: String {
        case left, right, middle

        var cg: CGMouseButton {
            switch self {
            case .left: return .left
            case .right: return .right
            case .middle: return .center
            }
        }
        var down: CGEventType {
            switch self {
            case .left: return .leftMouseDown
            case .right: return .rightMouseDown
            case .middle: return .otherMouseDown
            }
        }
        var up: CGEventType {
            switch self {
            case .left: return .leftMouseUp
            case .right: return .rightMouseUp
            case .middle: return .otherMouseUp
            }
        }
        var dragged: CGEventType {
            switch self {
            case .left: return .leftMouseDragged
            case .right: return .rightMouseDragged
            case .middle: return .otherMouseDragged
            }
        }
    }

    static func move(to point: CGPoint) {
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
    }

    /// The real pointer glides to `point` the way a hand would move it, so
    /// the person can follow what is being done. OPENSKYDIVE_GLIDE=0 jumps.
    static let glides = ProcessInfo.processInfo.environment["OPENSKYDIVE_GLIDE"] != "0"

    static var location: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    static func glide(to point: CGPoint, dragging: Bool = false) {
        let start = location
        let distance = hypot(point.x - start.x, point.y - start.y)
        guard glides, distance > 4 else {
            if dragging {
                post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left))
            } else {
                move(to: point)
            }
            return
        }
        // 0.15–0.4 s depending on distance, eased in and out.
        let duration = min(0.4, 0.15 + Double(distance) / 4000)
        let steps = max(10, Int(duration * 120))
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            let p = CGPoint(x: start.x + (point.x - start.x) * e, y: start.y + (point.y - start.y) * e)
            post(CGEvent(
                mouseEventSource: source, mouseType: dragging ? .leftMouseDragged : .mouseMoved, mouseCursorPosition: p,
                mouseButton: .left))
            usleep(useconds_t(duration / Double(steps) * 1_000_000))
        }
    }

    /// The agent has a pointer of its own, drawn by Overlay, and its clicks
    /// and scrolls go straight to the app under it, so the person's mouse
    /// stays where they left it (as Skydive does). OPENSKYDIVE_POINTER=real
    /// moves the real pointer instead.
    static let ownPointer = ProcessInfo.processInfo.environment["OPENSKYDIVE_POINTER"] != "real"

    /// What Accessibility can do for a plain click at a point, without the
    /// real pointer: press the element under it (or the nearest parent that
    /// can be pressed — a link round its text, a clickable row in a web
    /// page), or give a text field the focus.
    enum Reach { case press(AXUIElement), focus(AXUIElement) }

    static func reach(at point: CGPoint) -> Reach? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success
        else { return nil }
        let texts: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
        // Containers press as a whole, which is not what was clicked.
        let wholes: Set<String> = [
            kAXWindowRole, kAXApplicationRole, "AXWebArea", kAXScrollAreaRole, kAXSplitGroupRole, kAXListRole,
            kAXTableRole, kAXOutlineRole, kAXBrowserRole, kAXSheetRole, kAXDrawerRole,
        ]
        var element = hit
        for _ in 0..<5 {
            guard let e = element else { return nil }
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role)
            let r = role as? String ?? ""
            if wholes.contains(r) { return nil }
            if texts.contains(r) { return .focus(e) }
            if AX.actions(e).contains(kAXPressAction) { return .press(e) }
            var parent: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &parent)
            element = parent.map { $0 as! AXUIElement }
        }
        return nil
    }

    /// The ordinary app window under a point, to send events straight to.
    /// Menus, the Dock and the menu bar can't take them that way.
    static func window(at point: CGPoint) -> (pid: pid_t, number: Int)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: bounds), rect.contains(point),
                (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05
            else { continue }
            guard w[kCGWindowLayer as String] as? Int == 0, let number = w[kCGWindowNumber as String] as? Int,
                NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
            else { return nil }
            return (pid, number)
        }
        return nil
    }

    /// Posts straight to the app that owns the window: the pointer stays put.
    private static func send(_ event: CGEvent?, to target: (pid: pid_t, number: Int)) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: tag)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(target.number))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(target.number))
        event.postToPid(target.pid)
    }

    /// Scrolls by moving the scroll bar of the scroll area under a point,
    /// about three lines a step; false when there is none to move.
    static func scrollWithoutPointer(at point: CGPoint, dx: Int, dy: Int) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success
        else { return false }
        var element = hit
        for _ in 0..<12 {
            guard let e = element else { return false }
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role)
            if role as? String == kAXScrollAreaRole {
                let attribute = dy != 0 ? kAXVerticalScrollBarAttribute : kAXHorizontalScrollBarAttribute
                var bar: CFTypeRef?
                guard AXUIElementCopyAttributeValue(e, attribute as CFString, &bar) == .success, let bar
                else { return false }
                let scrollBar = bar as! AXUIElement
                var value: CFTypeRef?
                AXUIElementCopyAttributeValue(scrollBar, kAXValueAttribute as CFString, &value)
                guard let now = (value as? NSNumber)?.doubleValue else { return false }
                // How far a line is depends on how long the content is: the
                // visible part's height over the whole, from the scroll area.
                var size: CFTypeRef?
                AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &size)
                var visible = CGSize(width: 600, height: 600)
                if let size { AXValueGetValue(size as! AXValue, .cgSize, &visible) }
                var contents: CFTypeRef?
                AXUIElementCopyAttributeValue(e, kAXContentsAttribute as CFString, &contents)
                var whole = visible.height * 4
                if let inner = (contents as? [AXUIElement])?.first, let f = AX.frame(inner) {
                    whole = max(dy != 0 ? f.height : f.width, 1)
                }
                let span = max(whole - (dy != 0 ? visible.height : visible.width), 1)
                let step = Double(18 * (dy != 0 ? dy : dx)) / Double(span)
                let next = NSNumber(value: min(1, max(0, now + step)))
                return AXUIElementSetAttributeValue(scrollBar, kAXValueAttribute as CFString, next) == .success
            }
            var parent: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &parent)
            element = parent.map { $0 as! AXUIElement }
        }
        return false
    }

    /// Clicks through Accessibility when it can; false when only a real click will do.
    static func clickWithoutPointer(at point: CGPoint) -> Bool {
        switch reach(at: point) {
        case .press(let e):
            let error = AXUIElementPerformAction(e, kAXPressAction as CFString)
            return error == .success || error == .cannotComplete
        case .focus(let e):
            var pid: pid_t = 0
            AXUIElementGetPid(e, &pid)
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                NSRunningApplication(processIdentifier: pid)?.activate()
                usleep(150_000)
            }
            guard AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
            else { return false }
            usleep(40_000)
            var focused: CFTypeRef?
            AXUIElementCopyAttributeValue(AX.application(pid), kAXFocusedUIElementAttribute as CFString, &focused)
            return focused.map { CFEqual($0, e) } ?? false
        case nil:
            return false
        }
    }

    static func click(at point: CGPoint, button: Button = .left, count: Int = 1, flags: CGEventFlags = []) {
        if ownPointer {
            Overlay.shared.point(point, click: false)
            // A plain click on something pressable: press it, the mouse stays put.
            if button == .left, count == 1, flags.isEmpty, clickWithoutPointer(at: point) { return }
            // Then straight to the app's window, as a real click would arrive.
            if let target = window(at: point) {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.pid {
                    NSRunningApplication(processIdentifier: target.pid)?.activate()
                    usleep(200_000)
                }
                send(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left), to: target)
                for n in 1...max(1, count) {
                    for type in [button.down, button.up] {
                        let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button.cg)
                        e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                        e?.flags = flags
                        send(e, to: target)
                        usleep(15_000)
                    }
                }
                return
            }
            // The Dock, the menu bar, a menu: only a real click: the pointer goes there for an
            // instant and straight back to where the person left it.
            warn("real pointer: click at \(Int(point.x)),\(Int(point.y))")
            let back = location
            realClick(at: point, button: button, count: count, flags: flags)
            usleep(20_000)
            move(to: back)
            return
        }
        glide(to: point)
        realClick(at: point, button: button, count: count, flags: flags)
    }

    private static func realClick(at point: CGPoint, button: Button, count: Int, flags: CGEventFlags) {
        move(to: point)
        for n in 1...max(1, count) {
            let down = CGEvent(mouseEventSource: source, mouseType: button.down, mouseCursorPosition: point, mouseButton: button.cg)
            let up = CGEvent(mouseEventSource: source, mouseType: button.up, mouseCursorPosition: point, mouseButton: button.cg)
            for e in [down, up] {
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                e?.flags = flags
            }
            post(down)
            post(up)
        }
    }

    /// Drags need the real pointer. With `restore` it goes back to where the
    /// person left it afterwards.
    static func drag(from start: CGPoint, to end: CGPoint, restore: Bool = true) {
        let back = location
        Overlay.shared.hideCursor()
        glide(to: start)
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left))
        usleep(60_000)
        glide(to: end, dragging: true)
        usleep(60_000)
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left))
        if restore, ownPointer {
            usleep(80_000)
            move(to: back)
        }
    }

    /// Scrolls by lines; positive `dy` scrolls the content down (reveals what is below).
    static func scroll(at point: CGPoint?, dx: Int, dy: Int) {
        let event = CGEvent(
            scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: Int32(-dy), wheel2: Int32(-dx), wheel3: 0)
        if ownPointer, let point {
            Overlay.shared.point(point, click: false)
            if scrollWithoutPointer(at: point, dx: dx, dy: dy) { return }
            event?.location = point
            if let target = window(at: point) {
                send(event, to: target)
                return
            }
            warn("real pointer: scroll at \(Int(point.x)),\(Int(point.y))")
            event?.location = point
            let back = location
            move(to: point)
            post(event)
            usleep(20_000)
            move(to: back)
            return
        }
        if let point { glide(to: point) }
        if let point { event?.location = point }
        post(event)
    }

    // MARK: Keyboard

    static let modifiers: [String: CGEventFlags] = [
        "cmd": .maskCommand, "command": .maskCommand, "⌘": .maskCommand, "meta": .maskCommand, "super": .maskCommand,
        "shift": .maskShift, "⇧": .maskShift,
        "alt": .maskAlternate, "option": .maskAlternate, "opt": .maskAlternate, "⌥": .maskAlternate,
        "ctrl": .maskControl, "control": .maskControl, "⌃": .maskControl,
        "fn": .maskSecondaryFn,
    ]

    static let keys: [String: Int] = {
        var map: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
            "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
            "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
            "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space,
            "delete": kVK_Delete, "backspace": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
            "escape": kVK_Escape, "esc": kVK_Escape,
            "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
            "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
            "-": kVK_ANSI_Minus, "minus": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "equal": kVK_ANSI_Equal,
            "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, ";": kVK_ANSI_Semicolon,
            "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, "comma": kVK_ANSI_Comma, ".": kVK_ANSI_Period,
            "period": kVK_ANSI_Period, "/": kVK_ANSI_Slash, "slash": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash,
            "`": kVK_ANSI_Grave, "grave": kVK_ANSI_Grave,
        ]
        let f = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
        ]
        for (i, code) in f.enumerated() { map["f\(i + 1)"] = code }
        return map
    }()

    /// Presses a combination such as `cmd+shift+t`, `return` or `ctrl+a`.
    static func press(_ combo: String) throws {
        var raw = combo.lowercased()
        var plus = false
        // "cmd++" means cmd and the plus key.
        if raw.hasSuffix("++") || raw == "+" {
            plus = true
            raw = String(raw.dropLast(raw == "+" ? 1 : 2))
        }
        var parts = raw.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if plus { parts.append("plus") }
        guard let keyName = parts.last else { throw ToolError("Empty key combination.") }
        var flags: CGEventFlags = []
        for name in parts.dropLast() {
            guard let flag = modifiers[name] else { throw ToolError("Unknown modifier \"\(name)\" in \"\(combo)\".") }
            flags.insert(flag)
        }
        if keyName == "plus" {
            key(CGKeyCode(kVK_ANSI_Equal), flags: flags.union(.maskShift))
        } else if let code = keys[keyName] {
            key(CGKeyCode(code), flags: flags)
        } else if keyName.count == 1, flags.isEmpty {
            type(keyName)
        } else {
            throw ToolError("Unknown key \"\(keyName)\" in \"\(combo)\".")
        }
    }

    static func key(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        post(down)
        post(up)
    }

    /// Types text as Unicode keystrokes, whatever the keyboard layout.
    static func type(_ text: String) {
        let lines = text.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            let units = Array(line.utf16)
            var start = 0
            while start < units.count {
                let end = min(start + 16, units.count)
                var chunk = Array(units[start..<end])
                let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
                let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
                down?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                up?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                post(down)
                post(up)
                usleep(2_000)
                start = end
            }
            if i < lines.count - 1 {
                key(CGKeyCode(kVK_Return), flags: .maskShift)
            }
        }
    }

    /// Pastes text through the clipboard (far faster for long text), then
    /// puts back what the clipboard held.
    static func paste(_ text: String) {
        let board = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (board.pasteboardItems ?? []).map { item in
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { entry[type] = data }
            }
            return entry
        }
        board.clearContents()
        board.setString(text, forType: .string)
        key(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
        usleep(250_000)
        board.clearContents()
        let items = saved.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { board.writeObjects(items) }
    }
}
