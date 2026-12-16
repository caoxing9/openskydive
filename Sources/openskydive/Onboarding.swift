import AppKit

/// Setting up, the way Skydive does it: a window that says what the app
/// needs, one card per permission that turns to "Done ✓" by itself, and —
/// while System Settings is open at the right list — a bar docked to the
/// bottom of its window with the app to drag up into that list. Then a page
/// for the model key, and the first session starts.
final class Onboarding: NSObject, NSWindowDelegate {
    static let shared = Onboarding()

    enum Step: Int {
        case accessibility, screen, key, done
    }

    static var needed: Bool { !AX.isTrusted || !Screen.canCapture || !Settings.hasProvider() }

    var onDone: (() -> Void)?

    private var window: NSWindow?
    private var timer: Timer?
    private var step: Step = .accessibility
    private var page = 0  // 0 permissions, 1 key
    private var opened: Step?
    private let dock = DragDock()
    /// The list the bar is up for.
    private var docked: Step?

    // Permissions page.
    private let permissions = NSView()
    private let axCard = Card(
        symbol: "accessibility", title: L("Device Control", "设备控制"),
        detail: L("Let OpenSkydive click and type when you ask.", "让 OpenSkydive 在你要求时点击和输入。"))
    private let screenCard = Card(
        symbol: "rectangle.dashed.badge.record", title: L("Screen Recording", "屏幕录制"),
        detail: L("Let OpenSkydive see the screen it works on.", "让 OpenSkydive 看到它操作的屏幕。"))
    private let pending = DashedBox()
    private let next = NSButton(title: L("Continue", "继续"), target: nil, action: nil)

    // Key page.
    private let keyPage = NSView()
    private let service = NSSegmentedControl(labels: ["Gemini", "OpenAI"], trackingMode: .selectOne, target: nil, action: nil)
    private let keyField = NSSecureTextField()
    private let getKey = NSButton(title: "", target: nil, action: nil)
    private let save = NSButton(title: L("Save and Start", "保存并开始"), target: nil, action: nil)

    func showIfNeeded() {
        guard Onboarding.needed else { return }
        show()
    }

    /// Opened from the menu: stays up even when everything is set, showing
    /// the state, instead of closing at once (which looked like a crash).
    private var manual = false
    private var isOpen = false
    private var cachedHasProvider = false
    private var lastProviderCheck = Date.distantPast
    private var checkingProvider = false

    func show(manual: Bool = false) {
        self.manual = manual
        self.isOpen = true
        if window == nil { window = build() }
        cachedHasProvider = Settings.hasProvider()
        lastProviderCheck = Date()
        page = AX.isTrusted && Screen.canCapture && !(manual && cachedHasProvider) ? 1 : 0
        refresh()
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func close() {
        isOpen = false
        timer?.invalidate()
        timer = nil
        dock.hide()
        docked = nil
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        isOpen = false
        timer?.invalidate()
        timer = nil
        dock.hide()
        docked = nil
    }

    /// Writes each page, and the bar for System Settings, as PNGs into `dir`.
    func snapshot(to dir: String) {
        let window = build()
        self.window = window
        func write(_ view: NSView, _ name: String) {
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
        let root = window.contentView!
        axCard.state = .done
        screenCard.state = .current
        pending.frame = NSRect(x: 32, y: screenCard.frame.minY - 84, width: screenCard.frame.width, height: 64)
        next.isEnabled = false
        keyPage.isHidden = true
        write(root, "setup-permissions")
        permissions.isHidden = true
        keyPage.isHidden = false
        write(root, "setup-key")
        HUD().snapshot(to: "\(dir)/capsule.png", caption: L("Arranging the desktop into a heart", "把桌面图标排成心形"),
                       backdrop: NSColor(red: 0.85, green: 0.72, blue: 0.52, alpha: 1))
        HUD().snapshot(to: "\(dir)/capsule-typing.png", caption: nil,
                       typed: L("Look up how Jalen Green played tonight, then open his highlights on YouTube and put the best one in full screen",
                                "看看杰伦格林今天的表现，然后去 YouTube 打开他的集锦，挑最好看的一个全屏播放，顺便把比分发给我"),
                       backdrop: NSColor(red: 0.2, green: 0.22, blue: 0.27, alpha: 1))
        if let bar = dock.preview(for: L("Screen Recording", "屏幕录制"), width: 700) { write(bar, "setup-drag-bar") }
    }

    // MARK: Building

    private func build() -> NSWindow {
        let size = NSSize(width: 560, height: 560)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        let root = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        root.material = .underWindowBackground
        root.state = .active
        window.contentView = root

        for view in [permissions, keyPage] {
            view.frame = root.bounds
            view.autoresizingMask = [.width, .height]
            root.addSubview(view)
        }
        buildPermissions(size)
        buildKey(size)
        return window
    }

    private func header(_ into: NSView, _ size: NSSize, image: NSImage, title: String, subtitle: String) {
        let icon = NSImageView(frame: NSRect(x: size.width / 2 - 40, y: size.height - 132, width: 80, height: 80))
        icon.image = image
        icon.imageScaling = .scaleProportionallyUpOrDown
        into.addSubview(icon)
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 26, weight: .bold)
        t.alignment = .center
        t.frame = NSRect(x: 20, y: size.height - 184, width: size.width - 40, height: 34)
        into.addSubview(t)
        let s = NSTextField(labelWithString: subtitle)
        s.font = .systemFont(ofSize: 14)
        s.textColor = .secondaryLabelColor
        s.alignment = .center
        s.frame = NSRect(x: 20, y: size.height - 212, width: size.width - 40, height: 20)
        into.addSubview(s)
    }

    private func buildPermissions(_ size: NSSize) {
        let settings = NSWorkspace.shared.icon(forFile: "/System/Applications/System Settings.app")
        header(
            permissions, size, image: settings,
            title: L("OpenSkydive works with macOS", "OpenSkydive 与 macOS 协作"),
            subtitle: L("Allow both in System Settings to use your Mac with OpenSkydive.",
                        "在系统设置里允许这两项，就能让 OpenSkydive 使用你的 Mac。"))
        let w = size.width - 64
        axCard.frame = NSRect(x: 32, y: size.height - 320, width: w, height: 84)
        screenCard.frame = NSRect(x: 32, y: size.height - 416, width: w, height: 84)
        pending.label.stringValue = L("COMPLETE IN SYSTEM SETTINGS", "在系统设置中完成")
        for card in [axCard, screenCard] {
            card.onOpen = { [weak self] in
                guard let self else { return }
                self.openPane(self.step)
            }
            permissions.addSubview(card)
        }
        permissions.addSubview(pending)

        next.bezelStyle = .rounded
        next.controlSize = .large
        next.keyEquivalent = "\r"
        next.target = self
        next.action = #selector(continueToKey)
        next.frame = NSRect(x: size.width - 152, y: 24, width: 128, height: 36)
        permissions.addSubview(next)
    }

    private func buildKey(_ size: NSSize) {
        header(
            keyPage, size, image: Card.badge("key.fill", size: 80, radius: 18, glyph: 40),
            title: L("Connect a voice model", "连接语音模型"),
            subtitle: L("OpenSkydive talks through Gemini Live or OpenAI Realtime, with your key.",
                        "OpenSkydive 通过 Gemini Live 或 OpenAI Realtime 对话，用你自己的密钥。"))
        let card = NSView(frame: NSRect(x: 32, y: size.height - 400, width: size.width - 64, height: 160))
        card.wantsLayer = true
        card.layer?.cornerRadius = 20
        card.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.85).cgColor
        keyPage.addSubview(card)

        let cw = card.frame.width
        service.frame = NSRect(x: 20, y: 112, width: cw - 40, height: 28)
        service.selectedSegment = Settings.provider == "openai" ? 1 : 0
        service.target = self
        service.action = #selector(serviceChanged)
        card.addSubview(service)
        keyField.frame = NSRect(x: 20, y: 66, width: cw - 40, height: 30)
        keyField.bezelStyle = .roundedBezel
        keyField.font = .systemFont(ofSize: 14)
        keyField.target = self
        keyField.action = #selector(saveKey)
        card.addSubview(keyField)
        getKey.isBordered = false
        getKey.font = .systemFont(ofSize: 13)
        getKey.alignment = .left
        getKey.target = self
        getKey.action = #selector(openKeyPage)
        getKey.frame = NSRect(x: 18, y: 26, width: cw - 40, height: 22)
        card.addSubview(getKey)

        let back = BackButton(frame: NSRect(x: 24, y: 24, width: 36, height: 36))
        back.onPress = { [weak self] in
            self?.page = 0
            self?.refresh()
        }
        keyPage.addSubview(back)

        save.bezelStyle = .rounded
        save.controlSize = .large
        save.keyEquivalent = "\r"
        save.target = self
        save.action = #selector(saveKey)
        save.frame = NSRect(x: size.width - 172, y: 24, width: 148, height: 36)
        keyPage.addSubview(save)
        updateKeyTexts()
    }

    // MARK: State

    private func refresh() {
        let ax = AX.isTrusted
        let screen = Screen.canCapture
        if ax && screen && !checkingProvider && Date().timeIntervalSince(lastProviderCheck) >= 2.0 {
            checkingProvider = true
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let ready = Settings.hasProvider()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.checkingProvider = false
                    self.lastProviderCheck = Date()
                    if self.cachedHasProvider != ready {
                        self.cachedHasProvider = ready
                        if self.isOpen { self.refresh() }
                    }
                }
            }
        }
        let hasKey = cachedHasProvider
        let now: Step = !ax ? .accessibility : !screen ? .screen : !hasKey ? .key : .done
        if now != step {
            if step == .accessibility && now != .accessibility { warn("accessibility granted") }
            step = now
        }
        // The list the bar waited on got its grant: it says so before going.
        let waiting: Step? = !ax ? .accessibility : !screen ? .screen : nil
        if let before = docked, before != waiting { dock.granted() }
        docked = page == 0 ? waiting : nil

        if now == .done && !manual {
            close()
            onDone?()
            return
        }

        permissions.isHidden = page != 0
        keyPage.isHidden = page != 1

        axCard.state = ax ? .done : .current
        screenCard.state = screen ? .done : (ax ? .current : .waiting)
        // Under the cards, while one waits on System Settings, a dashed
        // placeholder says where the work happens.
        pending.frame = NSRect(x: 32, y: screenCard.frame.minY - 84, width: screenCard.frame.width, height: 64)
        pending.isHidden = (ax && screen) || opened == nil
        next.isEnabled = ax && screen
        next.title = now == .done ? L("Done", "完成") : L("Continue", "继续")

        if page == 0, let waiting {
            if opened != waiting { openPane(waiting) }
            dock.show(for: waiting == .accessibility ? L("Accessibility", "辅助功能") : L("Screen Recording", "屏幕录制"))
        } else {
            dock.hide()
        }
    }

    /// The lists cleared of a stale OpenSkydive this run.
    private var cleared: Set<String> = []

    /// Clears what System Settings holds for OpenSkydive in one list, once a run.
    ///
    /// The list shows one row per bundle id, but macOS grants by signature: a
    /// grant given to a copy signed otherwise (a development build, an older
    /// install) shows switched on and does nothing for this one. Asked for
    /// only while this copy isn't allowed, so there is nothing to lose, and
    /// the row that comes back is this copy's, ready to switch on or drag in.
    private func clearStale(_ service: String, then done: @escaping () -> Void) {
        guard let id = Bundle.main.bundleIdentifier, !cleared.contains(service) else {
            done()
            return
        }
        cleared.insert(service)
        DispatchQueue.global(qos: .userInitiated).async {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", service, id]
            reset.standardOutput = FileHandle.nullDevice
            reset.standardError = FileHandle.nullDevice
            if (try? reset.run()) != nil {
                reset.waitUntilExit()
                if reset.terminationStatus == 0 { warn("cleared the \(service) list's entry for \(id)") }
            }
            DispatchQueue.main.async(execute: done)
        }
    }

    private func openPane(_ step: Step) {
        // Asking once puts OpenSkydive in the list (switched off), so a
        // toggle is enough even without dragging. A row left by a copy signed
        // otherwise goes first: switched on, it would allow nothing.
        let service: String
        let anchor: String
        switch step {
        case .accessibility:
            service = "Accessibility"
            anchor = "Privacy_Accessibility"
        case .screen:
            service = "ScreenCapture"
            anchor = "Privacy_ScreenCapture"
        case .key, .done:
            return
        }
        opened = step
        clearStale(service) { [weak self] in
            guard let self, self.isOpen else { return }
            switch step {
            case .accessibility:
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            case .screen:
                _ = CGRequestScreenCaptureAccess()
            case .key, .done:
                return
            }
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
        }
    }

    @objc private func continueToKey() {
        if step == .done {
            close()
            return
        }
        // Inside Aries the key is set in Aries's settings.
        if embedded {
            close()
            if !Settings.hasProvider() { Host.openSettings() } else { onDone?() }
            return
        }
        page = 1
        refresh()
        window?.makeFirstResponder(keyField)
    }

    // MARK: Key

    private var checking = false
    private var chosen: String { service.selectedSegment == 1 ? "openai" : "gemini" }

    private func updateKeyTexts() {
        keyField.placeholderString = chosen == "openai" ? "sk-…" : L("Paste your Gemini API key", "粘贴 Gemini API 密钥")
        getKey.title = chosen == "openai"
            ? L("Get an OpenAI key →", "获取 OpenAI 密钥 →") : L("Get a free Gemini key →", "免费获取 Gemini 密钥 →")
        getKey.contentTintColor = .linkColor
    }

    @objc private func serviceChanged() { updateKeyTexts() }

    @objc private func openKeyPage() {
        let url = chosen == "openai" ? "https://platform.openai.com/api-keys" : "https://aistudio.google.com/apikey"
        NSWorkspace.shared.open(URL(string: url)!)
    }

    /// Checks the key with the service before keeping it, so a typo shows
    /// here and not as a failed session.
    @objc private func saveKey() {
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !checking else { return }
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
        save.title = L("Checking…", "验证中…")
        save.isEnabled = false
        URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                self.save.isEnabled = true
                self.save.title = L("Save and Start", "保存并开始")
                // A network failure is not the key's fault: keep it.
                if status == 400 || status == 401 || status == 403 {
                    self.getKey.title = L("That key was refused. Check it and try again.", "这个密钥被拒绝了，检查后再试。")
                    self.getKey.contentTintColor = .systemRed
                    return
                }
                if let error { warn("could not check the key: \(error.localizedDescription); keeping it") }
                Keychain.set(provider, key)
                Settings.provider = provider
                self.cachedHasProvider = Settings.hasProvider()
                self.lastProviderCheck = Date()
                warn("\(provider) key saved from setup")
                self.refresh()
            }
        }.resume()
    }
}

// MARK: - Pieces

/// One permission: icon, what it is for, and on the right either a button
/// to go and allow it or "Done ✓".
final class Card: NSView {
    enum State { case waiting, current, done }

    var onOpen: (() -> Void)?
    var state: State = .waiting {
        didSet { if state != oldValue { update() } }
    }

    private let button = NSButton(title: L("Allow…", "去允许…"), target: nil, action: nil)
    private let done = NSTextField(labelWithString: L("Done ✓", "完成 ✓"))

    /// A white symbol on a blue rounded square, like a settings icon.
    static func badge(_ symbol: String, size: CGFloat, radius: CGFloat, glyph: CGFloat) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: glyph * 0.6, weight: .medium)
            .applying(.init(paletteColors: [.white]))
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            if let image {
                let g = image.size
                image.draw(in: NSRect(x: (size - g.width) / 2, y: (size - g.height) / 2, width: g.width, height: g.height))
            }
            return true
        }
    }

    init(symbol: String, title: String, detail: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 20
        layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.85).cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.08
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        let icon = NSImageView(frame: NSRect(x: 20, y: 18, width: 48, height: 48))
        icon.image = Card.badge(symbol, size: 48, radius: 12, glyph: 40)
        addSubview(icon)

        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 16, weight: .semibold)
        t.frame = NSRect(x: 84, y: 44, width: 300, height: 22)
        addSubview(t)
        let d = NSTextField(labelWithString: detail)
        d.font = .systemFont(ofSize: 13)
        d.textColor = .secondaryLabelColor
        d.frame = NSRect(x: 84, y: 20, width: 300, height: 20)
        addSubview(d)

        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(open)
        addSubview(button)
        done.font = .systemFont(ofSize: 14, weight: .semibold)
        addSubview(done)
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        button.frame = NSRect(x: bounds.width - 112, y: (bounds.height - 30) / 2, width: 92, height: 30)
        done.sizeToFit()
        done.frame.origin = NSPoint(x: bounds.width - done.frame.width - 24, y: (bounds.height - done.frame.height) / 2)
    }

    private func update() {
        button.isHidden = state != .current
        done.isHidden = state != .done
        alphaValue = state == .waiting ? 0.5 : 1
    }

    @objc private func open() { onOpen?() }
}

/// The dashed "complete in System Settings" placeholder.
final class DashedBox: NSView {
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        label.alignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: (bounds.height - 16) / 2, width: bounds.width, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 20, yRadius: 20)
        path.setLineDash([5, 5], count: 2, phase: 0)
        path.lineWidth = 1.5
        NSColor.tertiaryLabelColor.setStroke()
        path.stroke()
    }
}

/// A round back button.
final class BackButton: NSView {
    var onPress: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
        let chevron = NSBezierPath()
        chevron.move(to: NSPoint(x: bounds.midX + 3, y: bounds.midY + 7))
        chevron.line(to: NSPoint(x: bounds.midX - 4, y: bounds.midY))
        chevron.line(to: NSPoint(x: bounds.midX + 3, y: bounds.midY - 7))
        chevron.lineWidth = 2
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        NSColor.labelColor.setStroke()
        chevron.stroke()
    }

    override func mouseDown(with event: NSEvent) { onPress?() }
}

/// The bar docked to the bottom of System Settings' window: an arrow up to
/// the list and the app, ready to be dragged into it. It rises into place,
/// loops a hint of the drag (a ghost of the icon and a pointer carrying it
/// up), and once the grant is there shows a green check and falls away.
final class DragDock {
    private var panel: NSPanel?
    private let text = NSTextField(labelWithString: "")
    private let arrow = NSImageView()
    private let row = DragRow()
    private var what = ""
    /// Where the bar goes now, so following System Settings doesn't cut its rise short.
    private var target: NSRect?
    /// While the check shows: what to show after it, if anything.
    private var celebrating = false
    private var after: String?

    enum Side { case below, right, left, inside }
    private var placed: Side?

    /// Under System Settings' window, where it hides none of the list;
    /// beside it where there is no room below; inside the window's bottom
    /// only when the window fills the screen.
    static func place(_ settings: NSRect) -> (Side, NSRect) {
        let area = NSScreen.screens.first { $0.frame.intersects(settings) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? settings
        let height: CGFloat = 116, inset: CGFloat = 10, gap: CGFloat = 8
        let sideWidth: CGFloat = 340, sideHeight: CGFloat = 140
        if settings.minY - gap - height >= area.minY {
            return (.below, NSRect(x: settings.minX + inset, y: settings.minY - gap - height,
                                   width: settings.width - inset * 2, height: height))
        }
        let y = min(max(area.minY, settings.minY + inset), area.maxY - sideHeight)
        if settings.maxX + gap + sideWidth <= area.maxX {
            return (.right, NSRect(x: settings.maxX + gap, y: y, width: sideWidth, height: sideHeight))
        }
        if settings.minX - gap - sideWidth >= area.minX {
            return (.left, NSRect(x: settings.minX - gap - sideWidth, y: y, width: sideWidth, height: sideHeight))
        }
        return (.inside, NSRect(x: settings.minX + inset, y: settings.minY + inset,
                                width: settings.width - inset * 2, height: height))
    }

    func show(for what: String) {
        if celebrating {
            after = what
            return
        }
        if panel == nil { build() }
        guard let panel else { return }
        if what != self.what {
            self.what = what
            text.attributedStringValue = DragDock.line(
                L("Drag OpenSkydive to the list above to allow \(what)", "把 OpenSkydive 拖到上面的列表，以允许\(what)"),
                bold: ["OpenSkydive", what])
        }
        guard let settings = DragDock.settingsFrame() else {
            hide()
            return
        }
        let (side, frame) = DragDock.place(settings)
        if side != placed {
            placed = side
            let symbol = side == .right ? "arrow.left" : side == .left ? "arrow.right" : "arrow.up"
            arrow.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 26, weight: .bold))
            text.preferredMaxLayoutWidth = frame.width - 98
        }
        if !panel.isVisible {
            target = frame
            row.done = false
            arrow.alphaValue = 1
            startLoops()
            rise(panel, to: frame)
        } else if target != frame {
            target = frame
            panel.setFrame(frame, display: true)
        }
    }

    func hide() {
        after = nil
        if celebrating { return }  // Falls away by itself.
        stopLoops()
        target = nil
        panel?.orderOut(nil)
    }

    /// The grant came: a green check, then the bar falls away. A `show` meanwhile waits for it.
    func granted() {
        guard let panel, panel.isVisible, !celebrating else { return }
        celebrating = true
        stopLoops()
        arrow.alphaValue = 0.3
        text.attributedStringValue = DragDock.line(
            L("OpenSkydive can now use \(what)", "OpenSkydive 已获得\(what)权限"), bold: ["OpenSkydive", what])
        row.done = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            guard let self else { return }
            self.fall(panel) {
                self.celebrating = false
                self.what = ""
                self.target = nil
                if let next = self.after {
                    self.after = nil
                    self.show(for: next)
                }
            }
        }
    }

    func preview(for what: String, width: CGFloat) -> NSView? {
        show(for: what)
        guard let view = panel?.contentView else { return nil }
        hide()
        panel?.setFrame(NSRect(x: 0, y: 0, width: width, height: 116), display: false)
        return view
    }

    // MARK: Motion

    private func rise(_ panel: NSPanel, to frame: NSRect) {
        guard !Motion.calm else {
            panel.setFrame(frame, display: true)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            return
        }
        panel.setFrame(frame.offsetBy(dx: 0, dy: -18), display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.42
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }
    }

    private func fall(_ panel: NSPanel, then done: @escaping () -> Void) {
        let finish = {
            panel.orderOut(nil)
            panel.alphaValue = 1
            done()
        }
        guard !Motion.calm else { return finish() }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(panel.frame.offsetBy(dx: 0, dy: -14), display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: finish)
    }

    private func startLoops() {
        guard !Motion.calm else { return }
        let nudge = CABasicAnimation(keyPath: "transform.translation.y")
        nudge.fromValue = 0
        nudge.toValue = 4
        nudge.duration = 0.7
        nudge.autoreverses = true
        nudge.repeatCount = .infinity
        nudge.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        arrow.layer?.add(nudge, forKey: "nudge")
        row.startHint()
    }

    private func stopLoops() {
        arrow.layer?.removeAnimation(forKey: "nudge")
        row.stopHint()
    }

    // MARK: Building

    private static func line(_ s: String, bold: [String]) -> NSAttributedString {
        let attributed = NSMutableAttributedString(
            string: s, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.secondaryLabelColor])
        for word in bold {
            let r = (s as NSString).range(of: word, options: .backwards)
            if r.location != NSNotFound {
                attributed.addAttributes(
                    [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor], range: r)
            }
        }
        return attributed
    }

    private func build() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 116), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView()
        bg.material = .popover
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 18
        bg.layer?.masksToBounds = true
        panel.contentView = bg

        arrow.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 26, weight: .bold))
        arrow.contentTintColor = .systemBlue
        arrow.wantsLayer = true
        arrow.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(arrow)
        text.translatesAutoresizingMaskIntoConstraints = false
        // Beside the window the bar is narrow: the line takes two rows.
        text.maximumNumberOfLines = 2
        text.lineBreakMode = .byWordWrapping
        text.cell?.wraps = true
        bg.addSubview(text)
        row.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(row)
        NSLayoutConstraint.activate([
            arrow.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 26),
            arrow.topAnchor.constraint(equalTo: bg.topAnchor, constant: 12),
            arrow.widthAnchor.constraint(equalToConstant: 30),
            text.leadingAnchor.constraint(equalTo: arrow.trailingAnchor, constant: 10),
            text.centerYAnchor.constraint(equalTo: arrow.centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: bg.trailingAnchor, constant: -16),
            row.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -16),
            row.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -14),
            row.heightAnchor.constraint(equalToConstant: 48),
        ])
        self.panel = panel
    }

    /// System Settings' front window, in Cocoa coordinates.
    static func settingsFrame() -> NSRect? {
        guard let settings = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first,
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }
        let primary = NSScreen.screens.first?.frame.maxY ?? 0
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? Int32) == settings.processIdentifier,
                (info[kCGWindowLayer as String] as? Int) == 0,
                let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                let w = b["Width"], let h = b["Height"], w > 300, h > 300
            else { continue }
            let x = b["X"] ?? 0, y = b["Y"] ?? 0
            return NSRect(x: x, y: primary - y - h, width: w, height: h)
        }
        return nil
    }
}

/// The app as a row (icon and name), dragged as the app bundle — what the
/// privacy lists in System Settings accept. On the right it says "Drag",
/// or, once the grant is there, a green check.
final class DragRow: NSView, NSDraggingSource {
    private let icon: NSImage = {
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        icon.size = NSSize(width: 64, height: 64)
        return icon
    }()
    private let ghost = CALayer()
    private let hand = CALayer()
    private let check = NSStackView()
    private var hovering = false

    var done = false {
        didSet {
            guard done != oldValue else { return }
            needsDisplay = true
            check.isHidden = !done
            if done { pop(check) }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for layer in [ghost, hand] {
            layer.opacity = 0
            layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            self.layer?.addSublayer(layer)
        }
        ghost.contents = icon
        ghost.bounds = NSRect(x: 0, y: 0, width: 30, height: 30)
        hand.contents = DragRow.pointer
        hand.bounds = NSRect(x: 0, y: 0, width: 18, height: 18)

        let mark = NSImageView(
            image: NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .bold)) ?? NSImage())
        mark.contentTintColor = .systemGreen
        let label = NSTextField(labelWithString: L("Allowed", "已允许"))
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .systemGreen
        check.addArrangedSubview(mark)
        check.addArrangedSubview(label)
        check.spacing = 6
        check.wantsLayer = true
        check.isHidden = true
        check.translatesAutoresizingMaskIntoConstraints = false
        addSubview(check)
        NSLayoutConstraint.activate([
            check.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            check.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A pointer as macOS draws it: white with a black edge.
    private static let pointer = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 3.75, y: 2.25))
        path.line(to: NSPoint(x: 14.25, y: 8.25))
        path.line(to: NSPoint(x: 9.75, y: 9.45))
        path.line(to: NSPoint(x: 7.5, y: 14.25))
        path.close()
        path.lineJoinStyle = .round
        path.lineWidth = 1.1
        NSColor.white.setFill()
        path.fill()
        NSColor.black.setStroke()
        path.stroke()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        NSColor.separatorColor.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10).stroke()
        icon.draw(in: NSRect(x: 12, y: (bounds.height - 30) / 2, width: 30, height: 30))
        ("OpenSkydive" as NSString).draw(
            at: NSPoint(x: 52, y: (bounds.height - 18) / 2),
            withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor])
        guard !done else { return }
        // "Drag" and a grip of six dots.
        let grip = NSColor.tertiaryLabelColor
        grip.setFill()
        for col in 0..<2 {
            for r in 0..<3 {
                let x = bounds.maxX - 14 - 8 + CGFloat(col) * 4, y = bounds.midY - 4 + CGFloat(r) * 4
                NSBezierPath(ovalIn: NSRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2)).fill()
            }
        }
        let word = L("Drag", "拖动") as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: grip]
        let size = word.size(withAttributes: attributes)
        word.draw(at: NSPoint(x: bounds.maxX - 30 - size.width, y: bounds.midY - size.height / 2), withAttributes: attributes)
    }

    // MARK: The hint

    /// Loops the drag: the icon's ghost and a pointer lift it up and to the right, toward the list.
    func startHint() {
        stopHint()
        let start = NSPoint(x: 27, y: 24)  // The icon's middle; the row is 48 high.
        ghost.position = start
        hand.position = NSPoint(x: start.x + 18, y: start.y - 16)
        let times: [NSNumber] = [0, 0.12, 0.7, 0.85, 1]
        let path: [CGSize] = [.zero, CGSize(width: 0, height: 4), CGSize(width: 120, height: 70),
                              CGSize(width: 130, height: 76), CGSize(width: 130, height: 76)]
        for (layer, isGhost) in [(ghost, true), (hand, false)] {
            let move = CAKeyframeAnimation(keyPath: "transform")
            move.values = zip(path, [1, 1.12, 1.12, 0.8, 0.8] as [CGFloat]).map { offset, scale in
                var t = CATransform3DMakeTranslation(offset.width, offset.height, 0)
                if isGhost { t = CATransform3DScale(t, scale, scale, 1) }
                return NSValue(caTransform3D: t)
            }
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = isGhost ? [0, 0.95, 0.9, 0, 0] : [0, 1, 1, 0, 0]
            for a in [move, fade] { a.keyTimes = times }
            let group = CAAnimationGroup()
            group.animations = [move, fade]
            group.duration = 2.8
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
            group.beginTime = CACurrentMediaTime() + 0.8
            group.fillMode = .backwards
            layer.add(group, forKey: "hint")
        }
    }

    func stopHint() {
        ghost.removeAnimation(forKey: "hint")
        hand.removeAnimation(forKey: "hint")
    }

    private func pop(_ view: NSView) {
        guard !Motion.calm, let layer = view.layer else { return }
        layoutSubtreeIfNeeded()
        // Scale from its middle, not its corner.
        let frame = view.frame
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.position = CGPoint(x: frame.midX, y: frame.midY)
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.6
        scale.toValue = 1
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.35
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.4)
        layer.add(group, forKey: "pop")
    }

    // MARK: Hover: lifts a little.

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { lift(true) }
    override func mouseExited(with event: NSEvent) { lift(false) }

    private func lift(_ up: Bool) {
        guard up != hovering, let layer else { return }
        hovering = up
        guard !Motion.calm else { return }
        let to = up ? CATransform3DMakeTranslation(0, 1, 0) : CATransform3DIdentity
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = layer.presentation()?.transform ?? layer.transform
        move.toValue = to
        let shadow = CABasicAnimation(keyPath: "shadowOpacity")
        shadow.fromValue = layer.presentation()?.shadowOpacity ?? layer.shadowOpacity
        shadow.toValue = up ? 0.18 : 0
        for a in [move, shadow] {
            a.duration = 0.2
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        }
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowRadius = 9
        layer.shadowOffset = CGSize(width: 0, height: -6)
        layer.transform = to
        layer.shadowOpacity = up ? 0.18 : 0
        layer.add(move, forKey: "lift")
        layer.add(shadow, forKey: "shadow")
    }

    // The panel stays inactive while System Settings is in front: take the
    // first click, and don't let it move the window instead of dragging.
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: Bundle.main.bundlePath) as NSURL)
        let image = NSImage(size: NSSize(width: 48, height: 48), flipped: false) { [icon] r in
            icon.draw(in: r)
            return true
        }
        let start = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: start.x - 24, y: start.y - 24, width: 48, height: 48), contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : []
    }
}

/// Reduce Motion: the bar still comes and goes, without moving.
private enum Motion {
    static var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}
