import AppKit

/// Setting up, the way Skydive does it: a window that says what the app
/// needs, one card per permission that turns to "Done ✓" by itself, and —
/// while System Settings is open at the right list — a small card under it
/// with the app as a tile to drag up into that list. Then a page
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
    /// Whether both grants were missing: the bar then has a dot for each.
    private var both = false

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
        write(dock.preview(for: .screen, of: 2), "setup-drag-bar")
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

        if !ax && !screen { both = true }
        if page == 0, let waiting {
            if opened != waiting { openPane(waiting) }
            dock.show(for: waiting == .accessibility ? .accessibility : .screen, of: both ? 2 : 1)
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
        dock.reopen()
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

/// The card floating under System Settings' list: the app as a tile standing
/// out over its top edge, ready to be dragged up into the list, what it is
/// for, and a dot per grant when both are missing. It rises into place, the
/// tile beckons now and then, and once the grant is there it shows a green
/// check and falls away. Its close button puts it away until the list is
/// opened again.
final class DragDock {
    enum Grant: Int {
        case accessibility, screen

        var name: String {
            self == .accessibility ? L("Accessibility", "辅助功能") : L("Screen Recording", "屏幕录制")
        }
        var hint: String {
            self == .accessibility
                ? L("Lets OpenSkydive click and type in your apps", "让 OpenSkydive 在你的应用里点击和输入")
                : L("Lets OpenSkydive see your apps’ windows", "让 OpenSkydive 看到应用的窗口")
        }
    }

    private static let card = NSSize(width: 320, height: 100)
    private static let tile = NSSize(width: 240, height: 47)
    /// How far the tile stands out over the card's top edge.
    private static let overhang: CGFloat = 24
    /// Clear room in the panel around the two, for their shadows; also their distance from System Settings.
    private static let top: CGFloat = 16, margin: CGFloat = 20
    private static let size = NSSize(width: card.width + margin * 2, height: top + overhang + card.height + margin)
    /// System Settings' sidebar: the card is centred under the list, not under the window.
    private static let sidebar: CGFloat = 232

    private var panel: NSPanel?
    private let line = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let dots = DotsView()
    private let row = DragRow()
    private var grant: Grant?
    /// Where the card goes now, so following System Settings doesn't cut its rise short.
    private var target: NSRect?
    /// While the check shows: what to show after it, if anything.
    private var celebrating = false
    private var after: (Grant, Int)?
    /// Closed by the person: stays away until `reopen`.
    private var closed = false

    enum Side { case below, right, left, inside }

    /// Under System Settings' list, where it hides none of it; beside the
    /// window where there is no room below; over the list's bottom only when
    /// the window fills the screen.
    static func place(_ settings: NSRect) -> (Side, NSRect) {
        let area = NSScreen.screens.first { $0.frame.intersects(settings) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? settings
        let middle = settings.minX + (settings.width + sidebar) / 2
        let x = max(area.minX, min(middle - size.width / 2, area.maxX - size.width))
        if settings.minY - size.height >= area.minY {
            return (.below, NSRect(origin: NSPoint(x: x, y: settings.minY - size.height), size: size))
        }
        let y = min(max(area.minY, settings.minY), area.maxY - size.height)
        if settings.maxX + size.width <= area.maxX {
            return (.right, NSRect(origin: NSPoint(x: settings.maxX, y: y), size: size))
        }
        if settings.minX - size.width >= area.minX {
            return (.left, NSRect(origin: NSPoint(x: settings.minX - size.width, y: y), size: size))
        }
        return (.inside, NSRect(origin: NSPoint(x: x, y: y), size: size))
    }

    func show(for grant: Grant, of steps: Int) {
        if closed { return }
        if celebrating {
            after = (grant, steps)
            return
        }
        let panel = panel ?? build()
        guard let settings = DragDock.settingsFrame() else {
            hide()
            return
        }
        let (side, frame) = DragDock.place(settings)
        fill(grant, of: steps, beside: side == .left || side == .right)
        if !panel.isVisible {
            target = frame
            row.done = false
            row.startBeckoning()
            rise(panel, to: frame)
        } else if target != frame {
            target = frame
            panel.setFrame(frame, display: true)
        }
    }

    func hide() {
        after = nil
        if celebrating { return }  // Falls away by itself.
        row.stopBeckoning()
        target = nil
        panel?.orderOut(nil)
    }

    /// The list was opened again: the card may come back.
    func reopen() { closed = false }

    /// The grant came: a green check, then the card falls away. A `show` meanwhile waits for it.
    func granted() {
        guard let panel, panel.isVisible, !celebrating, let grant else { return }
        celebrating = true
        row.stopBeckoning()
        line.stringValue = L("OpenSkydive can now use \(grant.name)", "OpenSkydive 已获得\(grant.name)权限")
        row.done = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            guard let self else { return }
            self.fall(panel) {
                self.celebrating = false
                self.target = nil
                if let (next, steps) = self.after {
                    self.after = nil
                    self.show(for: next, of: steps)
                }
            }
        }
    }

    /// The card as it looks for `grant`, without showing it.
    func preview(for grant: Grant, of steps: Int) -> NSView {
        let panel = panel ?? build()
        fill(grant, of: steps, beside: false)
        return panel.contentView!
    }

    private func fill(_ grant: Grant, of steps: Int, beside: Bool) {
        self.grant = grant
        line.stringValue = beside
            ? L("Drag this into the list", "把它拖进列表") : L("Drag this into the list above", "把它拖进上面的列表")
        hint.stringValue = grant.hint
        dots.count = steps
        dots.current = grant.rawValue
        // Without the dots the two lines sit in the middle of what the tile leaves.
        let drop: CGFloat = steps > 1 ? 0 : 6
        line.frame = NSRect(x: 16, y: 47 - drop, width: DragDock.card.width - 32, height: 18)
        hint.frame = NSRect(x: 16, y: 29 - drop, width: DragDock.card.width - 32, height: 16)
    }

    // MARK: Motion

    private func rise(_ panel: NSPanel, to frame: NSRect) {
        guard !Motion.calm else {
            panel.setFrame(frame, display: true)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            return
        }
        panel.setFrame(frame.offsetBy(dx: 0, dy: -12), display: false)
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
            panel.animator().setFrame(panel.frame.offsetBy(dx: 0, dy: -12), display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: finish)
    }

    // MARK: Building

    private func build() -> NSPanel {
        let size = DragDock.size, card = DragDock.card, tile = DragDock.tile
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The card and the tile have their own: the window's would not follow the tile as it moves.
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = NSView(frame: NSRect(origin: .zero, size: size))
        root.wantsLayer = true
        panel.contentView = root

        let holder = CardView(frame: NSRect(x: DragDock.margin, y: DragDock.margin, width: card.width, height: card.height))
        root.addSubview(holder)

        line.font = .systemFont(ofSize: 13.5, weight: .semibold)
        line.textColor = .labelColor
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        for text in [line, hint] {
            text.alignment = .center
            text.lineBreakMode = .byTruncatingTail
            holder.addSubview(text)
        }
        dots.frame = NSRect(x: 0, y: 9, width: card.width, height: 6)
        holder.addSubview(dots)
        let close = CardCloseButton(frame: NSRect(x: card.width - 29, y: card.height - 29, width: 20, height: 20))
        close.onPress = { [weak self] in
            guard let self else { return }
            self.closed = true
            self.hide()
        }
        holder.addSubview(close)

        row.frame = NSRect(
            x: (size.width - tile.width) / 2, y: DragDock.margin + card.height + DragDock.overhang - tile.height,
            width: tile.width, height: tile.height)
        root.addSubview(row)
        self.panel = panel
        return panel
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

/// The card itself: the system's popover material, rounded, with a hairline
/// and a shadow of its own.
private final class CardView: NSView {
    private static let radius: CGFloat = 22

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.22
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        layer?.shadowPath = CGPath(
            roundedRect: bounds, cornerWidth: CardView.radius, cornerHeight: CardView.radius, transform: nil)

        let glass = NSVisualEffectView(frame: bounds)
        glass.material = .popover
        glass.state = .active
        let radius = CardView.radius
        let mask = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        glass.maskImage = mask
        addSubview(glass)
        addSubview(Hairline(frame: bounds, radius: radius))
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// A thin edge around a rounded shape, in the colour of the system's separators.
private final class Hairline: NSView {
    private let radius: CGFloat

    init(frame: NSRect, radius: CGFloat) {
        self.radius = radius
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
        edge.lineWidth = 0.5
        NSColor.separatorColor.setStroke()
        edge.stroke()
    }
}

/// A dot per grant, the current one full; nothing for one alone.
private final class DotsView: NSView {
    var count = 1 { didSet { if count != oldValue { needsDisplay = true } } }
    var current = 0 { didSet { if current != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        guard count > 1 else { return }
        let size: CGFloat = 6, gap: CGFloat = 6
        var x = bounds.midX - (CGFloat(count) * (size + gap) - gap) / 2
        for i in 0..<count {
            (i == current ? NSColor.secondaryLabelColor : .quaternaryLabelColor).setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: bounds.midY - size / 2, width: size, height: size)).fill()
            x += size + gap
        }
    }
}

/// The round close button in the card's corner.
private final class CardCloseButton: NSView {
    var onPress: (() -> Void)?
    private var hovering = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L("Close", "关闭"))
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(hovering ? 0.2 : 0.11).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let cross = NSBezierPath()
        let box = bounds.insetBy(dx: 7, dy: 7)
        cross.move(to: NSPoint(x: box.minX, y: box.minY))
        cross.line(to: NSPoint(x: box.maxX, y: box.maxY))
        cross.move(to: NSPoint(x: box.minX, y: box.maxY))
        cross.line(to: NSPoint(x: box.maxX, y: box.minY))
        cross.lineWidth = 1.5
        cross.lineCapStyle = .round
        NSColor.secondaryLabelColor.setStroke()
        cross.stroke()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

/// The app as a tile (icon and name), dragged as the app bundle — what the
/// privacy lists in System Settings accept. On the right it has a grip, or,
/// once the grant is there, a green check.
final class DragRow: NSView, NSDraggingSource {
    private let icon: NSImage = {
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        icon.size = NSSize(width: 64, height: 64)
        return icon
    }()
    private let check = NSImageView()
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
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: L("Allowed", "已允许"))?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .bold))
        check.contentTintColor = .systemGreen
        check.wantsLayer = true
        check.isHidden = true
        addSubview(check)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        check.frame = NSRect(x: bounds.maxX - 32, y: bounds.midY - 10, width: 20, height: 20)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (dark ? NSColor(white: 0.29, alpha: 1) : .white).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 14, yRadius: 14)
        edge.lineWidth = 0.5
        NSColor.separatorColor.setStroke()
        edge.stroke()
        icon.draw(in: NSRect(x: 12, y: (bounds.height - 30) / 2, width: 30, height: 30))
        let name = "OpenSkydive" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold), .foregroundColor: NSColor.labelColor,
        ]
        let size = name.size(withAttributes: attributes)
        name.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
        guard !done else { return }
        // A grip of six dots.
        NSColor.tertiaryLabelColor.setFill()
        for col in 0..<2 {
            for r in 0..<3 {
                let x = bounds.maxX - 20 + CGFloat(col) * 6, y = bounds.midY - 6 + CGFloat(r) * 6
                NSBezierPath(ovalIn: NSRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)).fill()
            }
        }
    }

    // MARK: Motion

    /// Now and then the tile hops toward the list, twice.
    func startBeckoning() {
        guard !Motion.calm, !hovering, !done else { return }
        let hop = CAKeyframeAnimation(keyPath: "transform.translation.y")
        hop.values = [0, 6, 0, 3, 0, 0]
        hop.keyTimes = [0, 0.12, 0.22, 0.29, 0.36, 1]
        hop.timingFunctions = (0..<5).map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
        hop.duration = 3.2
        hop.repeatCount = .infinity
        hop.beginTime = CACurrentMediaTime() + 1
        layer?.add(hop, forKey: "beckon")
    }

    func stopBeckoning() { layer?.removeAnimation(forKey: "beckon") }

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

    // Hovered, it holds still to be taken, its shadow deeper.
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        stopBeckoning()
        layer?.shadowOpacity = 0.32
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        layer?.shadowOpacity = 0.18
        startBeckoning()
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
