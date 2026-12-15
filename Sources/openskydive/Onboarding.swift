import AppKit

/// Setting up permissions the way it should feel: System Settings opens at
/// the right list, a small panel sits beside it with the app's icon to drag
/// into that list, each step ticks itself off as it is granted, and the app
/// relaunches itself once Screen Recording (which needs a fresh process) is on.
final class Onboarding: NSObject {
    static let shared = Onboarding()

    enum Step: Int {
        case accessibility, screen, key, done
    }

    private var panel: NSPanel?
    private var timer: Timer?
    private var step: Step = .accessibility
    private let rows = [NSTextField(labelWithString: ""), NSTextField(labelWithString: ""), NSTextField(labelWithString: "")]
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let action = NSButton(title: "", target: nil, action: nil)
    var onDone: (() -> Void)?

    static var needed: Bool { !AX.isTrusted || !Screen.canCapture || Settings.makeProvider() == nil }

    // The key step: which service, the key, where to get one.
    private let service = NSSegmentedControl(labels: ["Gemini", "OpenAI"], trackingMode: .selectOne, target: nil, action: nil)
    private let keyField = NSSecureTextField()
    private let getKey = NSButton(title: "", target: nil, action: nil)
    private var icon: DragIcon?
    private var checking = false

    func showIfNeeded() {
        guard Onboarding.needed else { return }
        show()
    }

    func show() {
        if panel == nil { panel = build() }
        refresh(openSettings: true)
        place()
        panel?.orderFrontRegardless()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refresh(openSettings: true)
        }
    }

    private func build() -> NSPanel {
        let size = NSSize(width: 340, height: 330)
        let panel = KeyPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        root.material = .popover
        root.state = .active
        panel.contentView = root

        let title = NSTextField(labelWithString: L("Set up OpenSkydive", "设置 OpenSkydive"))
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.frame = NSRect(x: 20, y: size.height - 52, width: size.width - 40, height: 20)
        root.addSubview(title)

        for (i, row) in rows.enumerated() {
            row.font = .systemFont(ofSize: 13)
            row.frame = NSRect(x: 20, y: size.height - 84 - CGFloat(i) * 24, width: size.width - 40, height: 18)
            root.addSubview(row)
        }

        let icon = DragIcon(frame: NSRect(x: 20, y: 78, width: 72, height: 72))
        root.addSubview(icon)
        self.icon = icon

        service.frame = NSRect(x: 20, y: 150, width: size.width - 40, height: 24)
        service.selectedSegment = Settings.provider == "openai" ? 1 : 0
        service.target = self
        service.action = #selector(serviceChanged)
        root.addSubview(service)
        keyField.frame = NSRect(x: 20, y: 112, width: size.width - 40, height: 26)
        keyField.bezelStyle = .roundedBezel
        root.addSubview(keyField)
        getKey.isBordered = false
        getKey.contentTintColor = .linkColor
        getKey.font = .systemFont(ofSize: 12)
        getKey.alignment = .left
        getKey.target = self
        getKey.action = #selector(openKeyPage)
        getKey.frame = NSRect(x: 18, y: 84, width: size.width - 40, height: 20)
        root.addSubview(getKey)

        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 104, y: 78, width: size.width - 124, height: 72)
        root.addSubview(hint)

        action.bezelStyle = .rounded
        action.target = self
        action.action = #selector(primary)
        action.frame = NSRect(x: 20, y: 24, width: size.width - 40, height: 32)
        action.keyEquivalent = "\r"
        root.addSubview(action)
        return panel
    }

    /// Beside System Settings: the right edge of the screen it is on.
    private func place() {
        guard let panel, let screen = NSScreen.main else { return }
        let f = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: f.maxX - panel.frame.width - 24, y: f.midY - panel.frame.height / 2))
    }

    private var opened: Step?

    private func refresh(openSettings: Bool) {
        let ax = AX.isTrusted
        let screen = Screen.canCapture
        let hasKey = Settings.makeProvider() != nil
        let next: Step = !ax ? .accessibility : !screen ? .screen : !hasKey ? .key : .done
        rows[0].stringValue = (ax ? "✓  " : "1  ") + L("Accessibility — see and operate apps", "辅助功能 — 看见并操作应用")
        rows[0].textColor = ax ? .systemGreen : .labelColor
        rows[1].stringValue = (screen ? "✓  " : "2  ") + L("Screen Recording — see the screen", "屏幕录制 — 看见屏幕")
        rows[1].textColor = screen ? .systemGreen : (ax ? .labelColor : .secondaryLabelColor)
        rows[2].stringValue = (hasKey ? "✓  " : "3  ") + L("Model key — Gemini or OpenAI", "模型密钥 — Gemini 或 OpenAI")
        rows[2].textColor = hasKey ? .systemGreen : (ax && screen ? .labelColor : .secondaryLabelColor)
        let keyStep = next == .key
        for view in [service, keyField, getKey] as [NSView] { view.isHidden = !keyStep }
        icon?.isHidden = keyStep || next == .done
        hint.isHidden = keyStep

        switch next {
        case .accessibility:
            hint.stringValue = L("Switch OpenSkydive on in the Accessibility list, or drag this icon into it.", "在“辅助功能”列表里打开 OpenSkydive，或把这个图标拖进去。")
            action.title = L("Open Accessibility Settings", "打开辅助功能设置")
        case .screen:
            hint.stringValue = L("Switch OpenSkydive on in the Screen Recording list, or drag this icon into it. macOS will offer to reopen OpenSkydive; say yes.", "在“屏幕录制”列表里打开 OpenSkydive，或把这个图标拖进去。macOS 会提示重新打开 OpenSkydive，选是。")
            action.title = L("Open Screen Recording Settings", "打开屏幕录制设置")
        case .key:
            if !checking {
                action.title = L("Save and Start", "保存并开始")
                updateKeyTexts()
            }
        case .done:
            hint.stringValue = L("All set. Press ⌃⌥Space to start a session.", "都好了。按 ⌃⌥Space 开始。")
            action.title = L("Done", "完成")
        }
        if next != step || opened == nil {
            if step == .accessibility && next == .screen { warn("accessibility granted") }
            step = next
            if openSettings && opened != next { openPane(next) }
        }
        if next == .done {
            timer?.invalidate()
            onDone?()
        }
    }

    private func openPane(_ step: Step) {
        opened = step
        // Asking once puts OpenSkydive in the list (switched off), so a
        // toggle is enough even without dragging.
        switch step {
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        case .screen:
            _ = CGRequestScreenCaptureAccess()
        case .key:
            // Typing needs the panel to take the keyboard.
            NSApp.activate(ignoringOtherApps: true)
            panel?.makeKeyAndOrderFront(nil)
            panel?.makeFirstResponder(keyField)
            return
        case .done:
            break
        }
        let anchor: String
        switch step {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .screen: anchor = "Privacy_ScreenCapture"
        case .key, .done: return
        }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
        // Settings comes to the front; keep the guide above it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.panel?.orderFrontRegardless() }
    }

    @objc private func primary() {
        if step == .done {
            panel?.orderOut(nil)
            return
        }
        if step == .key {
            saveKey()
            return
        }
        openPane(step)
    }

    private var chosen: String { service.selectedSegment == 1 ? "openai" : "gemini" }

    private func updateKeyTexts() {
        keyField.placeholderString = chosen == "openai" ? "sk-…" : L("Paste your Gemini API key", "粘贴 Gemini API 密钥")
        getKey.title = chosen == "openai"
            ? L("Get an OpenAI key →", "获取 OpenAI 密钥 →") : L("Get a free Gemini key →", "免费获取 Gemini 密钥 →")
    }

    @objc private func serviceChanged() { updateKeyTexts() }

    @objc private func openKeyPage() {
        let url = chosen == "openai" ? "https://platform.openai.com/api-keys" : "https://aistudio.google.com/apikey"
        NSWorkspace.shared.open(URL(string: url)!)
    }

    /// Checks the key with the service before keeping it, so a typo shows
    /// here and not as a failed session.
    private func saveKey() {
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let provider = chosen
        var request: URLRequest
        if provider == "openai" {
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        } else {
            request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1")!)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        request.timeoutInterval = 10
        checking = true
        action.title = L("Checking…", "验证中…")
        action.isEnabled = false
        URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                self.action.isEnabled = true
                // A network failure is not the key's fault: keep it.
                if status == 400 || status == 401 || status == 403 {
                    self.action.title = L("Save and Start", "保存并开始")
                    self.getKey.title = L("That key was refused. Check it and try again.", "这个密钥被拒绝了，检查后再试。")
                    self.getKey.contentTintColor = .systemRed
                    return
                }
                if error != nil { warn("could not check the key: \(error!.localizedDescription); keeping it") }
                self.getKey.contentTintColor = .linkColor
                Keychain.set(provider, key)
                Settings.provider = provider
                warn("\(provider) key saved from setup")
                self.refresh(openSettings: false)
            }
        }.resume()
    }

    func close() {
        timer?.invalidate()
        panel?.orderOut(nil)
    }
}

/// The app's icon, dragged as the app bundle — what System Settings'
/// privacy lists accept.
final class DragIcon: NSView, NSDraggingSource {
    private let image: NSImage = {
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        icon.size = NSSize(width: 72, height: 72)
        return icon
    }()

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds)
    }

    // The panel moves by its background; the icon must not, or dragging it
    // drags the window. And it takes the first click without the panel
    // being active, since System Settings is.
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        let url = URL(fileURLWithPath: Bundle.main.bundlePath) as NSURL
        let item = NSDraggingItem(pasteboardWriter: url)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
