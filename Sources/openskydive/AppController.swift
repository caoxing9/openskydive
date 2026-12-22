import AppKit
import Carbon.HIToolbox

/// The menu bar app: ⌃⌥Space starts or ends a live session, a small panel
/// shows what was heard, said and done, and takes typed requests.
final class AppController: NSObject, NSTextFieldDelegate, NSApplicationDelegate {
    static let shared = AppController()

    private var item: NSStatusItem!
    private var hotKey: HotKey?
    private var session: LiveSession?
    private let hud = HUD()

    /// A menu bar app shows no menus, but ⌘V, ⌘C, ⌘A and ⌘Z in its text
    /// fields only work through an Edit menu in the main menu.
    private let appMenuItem = NSMenuItem()

    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Paste", "粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("Select All", "全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(appMenuItem)
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    /// Clicking the Dock icon (or opening the app again) starts a session.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if session == nil { startSession() }
        return false
    }

    /// Opening the app is asking for a session, once it is set up.
    func applicationDidFinishLaunching(_ notification: Notification) {
        // OPENSKYDIVE_PREVIEW_REPLIES="first|second": shows the capsule with
        // those replies and no session, to look at the UI.
        if let preview = ProcessInfo.processInfo.environment["OPENSKYDIVE_PREVIEW_REPLIES"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            hud.show(label: "")
            hud.state(.live, label: "")
            for reply in preview.split(separator: "|") {
                hud.add("model", String(reply))
                hud.add("turn", "")
            }
            // And what it looks like while it thinks.
            hud.add("you", "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [self] in hud.add("tool", L("Opening Feishu", "打开 飞书")) }
            // Then acting: the arrow glides out and clicks.
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                let f = NSScreen.main?.frame ?? .zero
                Overlay.shared.point(CGPoint(x: f.width * 0.35, y: f.height * 0.45), click: true)
                usleep(600_000)
                Overlay.shared.point(CGPoint(x: f.width * 0.6, y: f.height * 0.35), click: true)
            }
            }
            return
        }
        if !Onboarding.needed && Settings.hasProvider() { startSession() }
    }

    func start() {
        NSApp.delegate = self
        installEditMenu()
        // Inside Aries there is no menu bar item: Aries's settings hold the
        // choices, its sidebar and the shortcut bring the capsule up.
        if !embedded {
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            setIcon(live: false)
            rebuildMenu()
        }
        hotKey = HotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey)) { [weak self] in
            self?.toggle()
        }
        hud.onSubmit = { [weak self] text in self?.session?.send(text: text) }
        hud.onClose = { [weak self] in self?.stopSession() }
        hud.onMic = { [weak self] in self?.micClicked() }

        // Set up (permissions, then the key): close the guide and go.
        Onboarding.shared.onDone = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                Onboarding.shared.close()
                if self?.session == nil { self?.startSession() }
            }
        }
        if embedded {
            if !AX.isTrusted || !Screen.canCapture { Onboarding.shared.show() }
        } else {
            Onboarding.shared.showIfNeeded()
        }
    }

    private func setIcon(live: Bool) {
        guard item != nil else { return }
        item.button?.image = AppController.statusIcon(live: live)
        item.button?.contentTintColor = nil
    }

    /// The menu bar mark, from the app icon: Aries's eight-pointed star, as
    /// a template so it follows the menu bar; drawn bolder while a session runs.
    static func statusIcon(live: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let c = NSPoint(x: 9, y: 9), sr: CGFloat = 7.4
            let star = NSBezierPath()
            for i in 0...8 {
                let a = (90 - CGFloat((i * 3) % 8) * 45) * .pi / 180
                let q = NSPoint(x: c.x + cos(a) * sr, y: c.y + sin(a) * sr)
                if i == 0 { star.move(to: q) } else { star.line(to: q) }
            }
            star.lineWidth = live ? 1.7 : 1.2
            star.lineJoinStyle = .round
            NSColor.black.setStroke()
            star.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "OpenSkydive"
        return image
    }

    private func rebuildMenu() {
        guard item != nil else { return }
        let menu = NSMenu()
        let live = session != nil
        let toggle = NSMenuItem(title: live ? L("End Session", "结束会话") : L("Start Session", "开始会话"), action: #selector(toggleAction), keyEquivalent: " ")
        toggle.keyEquivalentModifierMask = [.control, .option]
        toggle.target = self
        menu.addItem(toggle)
        menu.addItem(.separator())

        let providers = NSMenuItem(title: L("Model", "模型"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (id, title) in [
            ("local", L("Local Model (no key)", "本地模型（无需密钥）")), ("gemini", "Gemini Live"), ("openai", "OpenAI Realtime"),
            ("custom", L("OpenAI-Compatible Server", "OpenAI 兼容服务")),
            ("codex", L("Codex (ChatGPT Account)", "Codex（ChatGPT 账号）")),
        ] {
            let entry = NSMenuItem(title: title, action: #selector(pickProvider(_:)), keyEquivalent: "")
            entry.representedObject = id
            entry.target = self
            entry.state = Settings.provider == id ? .on : .off
            sub.addItem(entry)
        }
        providers.submenu = sub
        menu.addItem(providers)

        let turnBased = ["local", "custom", "codex"].contains(Settings.provider)
        if Settings.provider == "local" || Settings.provider == "custom" {
            let server = NSMenuItem(
                title: Settings.provider == "local" ? L("Set Local Server…", "设置本地服务器…") : L("Set Server…", "设置服务器…"),
                action: #selector(setServer), keyEquivalent: "")
            server.target = self
            menu.addItem(server)
        }
        if turnBased {
            let lang = NSMenuItem(title: L("Speech Language", "语言"), action: nil, keyEquivalent: "")
            let langs = NSMenu()
            for (id, title) in [("zh_CN", "中文"), ("en_US", "English")] {
                let entry = NSMenuItem(title: title, action: #selector(pickLanguage(_:)), keyEquivalent: "")
                entry.representedObject = id
                entry.target = self
                entry.state = Settings.speechLocale.identifier == id ? .on : .off
                langs.addItem(entry)
            }
            lang.submenu = langs
            menu.addItem(lang)
        }
        if Settings.keyed.contains(Settings.provider) {
            let key = NSMenuItem(title: L("Set API Key…", "设置 API 密钥…"), action: #selector(setKey), keyEquivalent: "")
            key.target = self
            menu.addItem(key)
        }
        let model = NSMenuItem(title: L("Set Model Id…", "设置模型 ID…"), action: #selector(setModel), keyEquivalent: "")
        model.target = self
        menu.addItem(model)
        let voice = NSMenuItem(title: L("Spoken Replies", "语音回复"), action: #selector(toggleVoice), keyEquivalent: "")
        voice.target = self
        voice.state = Settings.voice ? .on : .off
        menu.addItem(voice)
        menu.addItem(.separator())

        let perms = NSMenuItem(title: L("Permissions…", "权限…"), action: #selector(showPermissions), keyEquivalent: "")
        perms.target = self
        menu.addItem(perms)
        let quit = NSMenuItem(title: L("Quit OpenSkydive", "退出 OpenSkydive"), action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
        // The same items as the app's own menu, for when it is in front.
        appMenuItem.submenu = menu.copy() as? NSMenu
    }

    @objc private func toggleAction() { toggle() }

    /// When this run began, so a link that launched the app doesn't end the
    /// session the launch itself started.
    private let launched = Date()

    /// `openskydive://toggle`, `openskydive://start` and `openskydive://stop`:
    /// other apps (Aries's sidebar) bring up or put away the capsule.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "openskydive" {
            let verb = url.host ?? "toggle"
            warn("link: \(verb)")
            switch verb {
            case "start": if session == nil { startSession() }
            case "stop": stopSession()
            case "mic": micClicked()
            default:
                if Date().timeIntervalSince(launched) < 3 {
                    // Launched by this very link: wait for the launch's own start.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        if self?.session == nil { self?.startSession() }
                    }
                } else {
                    toggle()
                }
            }
        }
    }

    func toggle() {
        if session != nil { stopSession() } else { startSession() }
    }

    private func startSession() {
        warn("start session: provider \(Settings.provider), accessibility \(AX.isTrusted), key \(Settings.apiKey(for: Settings.provider) != nil)")
        guard AX.isTrusted else {
            showPermissions()
            return
        }
        guard let realtime = Settings.makeProvider() else {
            if embedded { Host.openSettings() } else { Onboarding.shared.show() }
            return
        }
        AudioIO.requestAccess { [weak self] _ in
            guard let self else { return }
            let session = LiveSession(provider: realtime, voice: Settings.voice)
            session.onLine = { [weak self] who, text in
                if who != "model" && who != "turn" { warn("[\(who)] \(text)") }
                DispatchQueue.main.async { self?.hud.add(who, text) }
            }
            session.onListening = { [weak self] on in self?.hud.listening(on) }
            session.onState = { [weak self, weak session] state in
                guard let self, let session, self.session === session else { return }
                if state == .ended {
                    self.stopDictation()
                    self.session = nil
                    self.setIcon(live: false)
                    self.rebuildMenu()
                }
                self.hud.state(state, label: realtime.label)
            }
            self.session = session
            self.setIcon(live: true)
            self.rebuildMenu()
            self.hud.show(label: realtime.label)
            session.start()
        }
    }

    /// The dictation running now, if any.
    private var dictation: Dictating?
    private var dictationCap: DispatchWorkItem?

    /// What dictates: Aries's own speech model when Aries runs here (fast,
    /// and it speaks Chinese and English mixed), else the Mac's on macOS 26.
    private func makeDictation() -> Dictating? {
        if let aries = AriesDictation() { return aries }
        if #available(macOS 26, *) { return Dictation() }
        return nil
    }

    /// The capsule's mic: first click listens, and each stretch of speech is
    /// sent as the speaker pauses, so the work starts while they talk on;
    /// second click stops and sends what is left. With nothing to dictate with
    /// (no Aries, before macOS 26) the mic streams to the model instead.
    private func micClicked() {
        warn("mic clicked: session \(session != nil), dictating \(dictation != nil)")
        guard let session else { return }
        if let running = dictation {
            dictationCap?.cancel()
            hud.listening(false)
            running.finish { [weak self, weak running] text in
                guard let self, let running, self.dictation === running else { return }
                self.dictation = nil
                // What was still waiting to be sent, then the last words.
                self.flushSpoken(adding: text)
            }
            return
        }
        guard let new = makeDictation() else {
            session.setListening(!session.listening)
            return
        }
        dictation = new
        session.hush()
        hud.listening(true)
        wire(new)
        new.onError = { [weak self, weak new] message in
            warn("dictation: \(message)")
            guard let self, let new, self.dictation === new else { return }
            self.stopDictation()
            self.hud.add("error", message)
        }
        new.start(locale: Settings.speechLocale) { [weak self, weak new] error in
            guard let self, let new, self.dictation === new else { return }
            if let error {
                warn("dictation failed to start: \(error.localizedDescription)")
                self.dictation = nil
                self.hud.listening(false)
                // Aries not answering: the Mac's own dictation, or the streamed mic.
                if new is AriesDictation, #available(macOS 26, *) {
                    self.startMacDictation()
                } else {
                    self.hud.add("error", L("Microphone: \(error.localizedDescription)", "麦克风出错：\(error.localizedDescription)"))
                }
                return
            }
            warn("dictation on")
            self.keepAwake(new)
        }
    }

    /// Never left open: a minute with nothing said, the mic goes off.
    private func keepAwake(_ running: Dictating) {
        dictationCap?.cancel()
        let cap = DispatchWorkItem { [weak self, weak running] in
            guard let self, let running, self.dictation === running else { return }
            self.micClicked()
        }
        dictationCap = cap
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: cap)
    }

    /// Pieces of speech settled but not yet sent. A pause inside a sentence
    /// splits it, so a piece waits a moment for the next to join it (a
    /// debounce) — but never longer than `spokenLimit` from the first piece,
    /// so talking on without a real pause still gets sent along the way.
    private var spoken = ""
    private var spokenSince: Date?
    private var spokenFlush: DispatchWorkItem?
    private static let spokenGrace = 0.9
    private static let spokenLimit = 4.0

    /// The words that fill the field and go to the model as they are said.
    private func wire(_ running: Dictating) {
        spoken = ""
        spokenSince = nil
        spokenFlush?.cancel()
        spokenFlush = nil
        running.onText = { [weak self, weak running] text in
            guard let self, let running, self.dictation === running else { return }
            self.hud.dictated(AppController.join(self.spoken, text))
            if self.dictationCap != nil, !text.isEmpty { self.keepAwake(running) }
        }
        running.onSegment = { [weak self, weak running] piece in
            guard let self, let running, self.dictation === running else { return }
            if self.spoken.isEmpty { self.spokenSince = Date() }
            self.spoken = AppController.join(self.spoken, piece)
            self.hud.dictated(self.spoken)
            self.keepAwake(running)
            self.spokenFlush?.cancel()
            let work = DispatchWorkItem { [weak self, weak running] in
                guard let self, let running, self.dictation === running else { return }
                self.flushSpoken(adding: "")
            }
            self.spokenFlush = work
            let left = AppController.spokenLimit - Date().timeIntervalSince(self.spokenSince ?? Date())
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, min(AppController.spokenGrace, left)), execute: work)
        }
    }

    /// Sends what has been said so far, plus `adding`, as one request.
    private func flushSpoken(adding extra: String) {
        spokenFlush?.cancel()
        spokenFlush = nil
        let text = AppController.join(spoken, extra)
        spoken = ""
        spokenSince = nil
        // Nothing but a full stop or two: nothing was said.
        let words = text.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        warn("[dictated] \(text)")
        hud.dictated(words.isEmpty ? "" : text)
        guard !words.isEmpty else { return }
        // The model may still be talking over the last request: it stops.
        session?.hush()
        hud.send()
    }

    /// Two pieces of speech as one: a space only between Latin words.
    private static func join(_ a: String, _ b: String) -> String {
        let a = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = b.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return b }
        guard !b.isEmpty else { return a }
        if let last = a.last, let first = b.first, last.isASCII, first.isASCII, last.isLetter || last.isNumber, first.isLetter || first.isNumber {
            return a + " " + b
        }
        return a + b
    }

    @available(macOS 26, *)
    private func startMacDictation() {
        let mac = Dictation()
        dictation = mac
        hud.listening(true)
        wire(mac)
        mac.onError = { [weak self, weak mac] message in
            guard let self, let mac, self.dictation === mac else { return }
            self.stopDictation()
            self.hud.add("error", message)
        }
        mac.start(locale: Settings.speechLocale) { [weak self, weak mac] error in
            guard let self, let mac, self.dictation === mac else { return }
            if let error {
                self.dictation = nil
                self.hud.listening(false)
                self.hud.add("error", L("Microphone: \(error.localizedDescription)", "麦克风出错：\(error.localizedDescription)"))
                return
            }
            self.keepAwake(mac)
        }
    }

    private func stopDictation() {
        dictationCap?.cancel()
        dictationCap = nil
        spokenFlush?.cancel()
        spokenFlush = nil
        spoken = ""
        spokenSince = nil
        dictation?.cancel()
        dictation = nil
        hud.listening(false)
    }

    private func stopSession() {
        if session != nil { warn("session stopped") }
        stopDictation()
        session?.stop()
        session = nil
        setIcon(live: false)
        rebuildMenu()
        hud.hideSoon()
    }

    @objc private func pickProvider(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Settings.provider = id
        rebuildMenu()
    }

    @objc private func setKey() {
        let provider = Settings.provider
        let name = provider == "openai" ? "OpenAI" : provider == "custom" ? L("The server", "该服务") : "Gemini"
        KeyPrompt.ask(
            title: "\(name) API key",
            message: L("Kept in your login keychain. Live sessions are billed by \(name) to this key.", "保存在钥匙串里。实时会话由 \(name) 按这个密钥计费。"),
            placeholder: provider == "gemini" ? L("Paste your Gemini API key", "粘贴 Gemini API 密钥") : "sk-…", secure: true
        ) { value in
            Keychain.set(provider, value)
            warn("\(provider) key \(value.isEmpty ? "cleared" : "saved")")
        }
    }
    @objc private func setModel() {
        let provider = Settings.provider
        let fallback =
            provider == "openai" ? OpenAIRealtime.defaultModel
            : provider == "local" ? "qwen3-vl:30b" : provider == "custom" || provider == "codex" ? "" : GeminiLive.defaultModel
        KeyPrompt.ask(
            title: L("Model id", "模型 ID"),
            message: fallback.isEmpty
                ? L("The model's id on the server, e.g. anthropic/claude-sonnet-4.5.", "服务上的模型 ID，例如 anthropic/claude-sonnet-4.5。")
                : L("Leave empty for the default (\(fallback)).", "留空使用默认（\(fallback)）。"),
            placeholder: fallback.isEmpty ? "anthropic/claude-sonnet-4.5" : fallback,
            value: Settings.model(for: provider) ?? "", secure: false
        ) { value in Settings.setModel(value, for: provider) }
    }
    @objc private func setServer() {
        guard Settings.provider == "local" else {
            KeyPrompt.ask(
                title: L("Model server", "模型服务"),
                message: L("Any OpenAI-compatible endpoint. OpenRouter: https://openrouter.ai/api/v1 · DeepSeek: https://api.deepseek.com/v1 · Anthropic: https://api.anthropic.com/v1.", "任意 OpenAI 兼容地址。OpenRouter：https://openrouter.ai/api/v1 · DeepSeek：https://api.deepseek.com/v1 · Anthropic：https://api.anthropic.com/v1。"),
                placeholder: "https://openrouter.ai/api/v1", value: Settings.endpoint(for: "custom") ?? "", secure: false
            ) { value in Settings.setEndpoint(value.isEmpty ? nil : value, for: "custom") }
            return
        }
        KeyPrompt.ask(
            title: L("Local model server", "本地模型服务器"),
            message: L("Any OpenAI-compatible endpoint. Ollama: http://localhost:11434/v1 · LM Studio: http://localhost:1234/v1.", "任意 OpenAI 兼容地址。Ollama：http://localhost:11434/v1 · LM Studio：http://localhost:1234/v1。"),
            placeholder: "http://localhost:11434/v1", value: Settings.localEndpoint ?? "", secure: false
        ) { value in Settings.localEndpoint = value }
    }
    @objc private func pickLanguage(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Settings.speechLocale = Locale(identifier: id)
        rebuildMenu()
    }

    @objc private func toggleVoice() {
        Settings.voice.toggle()
        rebuildMenu()
    }

    @objc private func showPermissions() {
        Onboarding.shared.show(manual: true)
    }

    /// macOS applies Screen Recording only to a fresh process.
    private func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.5; /usr/bin/open -n \"\(path)\""]
        try? task.run()
        quit()
    }

    @objc private func quit() {
        session?.stop()
        NSApp.terminate(nil)
    }
}

/// A panel that can take typing without making the app active.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    /// The app stays inactive, so the Edit menu may not see ⌘V and friends:
    /// handle them here.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command || flags == [.command, .shift], let key = event.charactersIgnoringModifiers?.lowercased() {
            let action: Selector?
            switch key {
            case "v": action = #selector(NSText.paste(_:))
            case "c": action = #selector(NSText.copy(_:))
            case "x": action = #selector(NSText.cut(_:))
            case "a": action = #selector(NSText.selectAll(_:))
            case "z": action = flags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:"))
            default: action = nil
            }
            if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}
