import AppKit
import Carbon.HIToolbox

/// The menu bar app: ⌃⌥Space starts or ends a live session, a small panel
/// shows what was heard, said and done, and takes typed requests.
final class AppController: NSObject, NSTextFieldDelegate {
    static let shared = AppController()

    private var item: NSStatusItem!
    private var hotKey: HotKey?
    private var session: LiveSession?
    private let hud = HUD()

    /// A menu bar app shows no menus, but ⌘V, ⌘C, ⌘A and ⌘Z in its text
    /// fields only work through an Edit menu in the main menu.
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    func start() {
        installEditMenu()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIcon(live: false)
        rebuildMenu()
        hotKey = HotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey)) { [weak self] in
            self?.toggle()
        }
        hud.onSubmit = { [weak self] text in self?.session?.send(text: text) }
        hud.onClose = { [weak self] in self?.stopSession() }

        Onboarding.shared.onDone = {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Onboarding.shared.close() }
        }
        Onboarding.shared.showIfNeeded()
    }

    private func setIcon(live: Bool) {
        let name = live ? "cursorarrow.motionlines" : "cursorarrow.rays"
        item.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "OpenSkydive")
        item.button?.contentTintColor = live ? .systemPurple : nil
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        let live = session != nil
        let toggle = NSMenuItem(title: live ? "End Session" : "Start Session", action: #selector(toggleAction), keyEquivalent: " ")
        toggle.keyEquivalentModifierMask = [.control, .option]
        toggle.target = self
        menu.addItem(toggle)
        menu.addItem(.separator())

        let providers = NSMenuItem(title: "Model", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (id, title) in [("local", "Local Model (no key)"), ("gemini", "Gemini Live"), ("openai", "OpenAI Realtime")] {
            let entry = NSMenuItem(title: title, action: #selector(pickProvider(_:)), keyEquivalent: "")
            entry.representedObject = id
            entry.target = self
            entry.state = Settings.provider == id ? .on : .off
            sub.addItem(entry)
        }
        providers.submenu = sub
        menu.addItem(providers)

        if Settings.provider == "local" {
            let server = NSMenuItem(title: "Set Local Server…", action: #selector(setServer), keyEquivalent: "")
            server.target = self
            menu.addItem(server)
            let lang = NSMenuItem(title: "Speech Language", action: nil, keyEquivalent: "")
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
        } else {
            let key = NSMenuItem(title: "Set API Key…", action: #selector(setKey), keyEquivalent: "")
            key.target = self
            menu.addItem(key)
        }
        let model = NSMenuItem(title: "Set Model Id…", action: #selector(setModel), keyEquivalent: "")
        model.target = self
        menu.addItem(model)
        let voice = NSMenuItem(title: "Spoken Replies", action: #selector(toggleVoice), keyEquivalent: "")
        voice.target = self
        voice.state = Settings.voice ? .on : .off
        menu.addItem(voice)
        menu.addItem(.separator())

        let perms = NSMenuItem(title: "Permissions…", action: #selector(showPermissions), keyEquivalent: "")
        perms.target = self
        menu.addItem(perms)
        let quit = NSMenuItem(title: "Quit OpenSkydive", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
    }

    @objc private func toggleAction() { toggle() }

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
            setKey()
            return
        }
        AudioIO.requestAccess { [weak self] _ in
            guard let self else { return }
            let session = LiveSession(provider: realtime, voice: Settings.voice)
            session.onLine = { [weak self] who, text in DispatchQueue.main.async { self?.hud.add(who, text) } }
            session.onState = { [weak self] state in
                guard let self else { return }
                self.hud.state(state, label: realtime.label)
                if state == .ended, self.session === session {
                    self.session = nil
                    self.setIcon(live: false)
                    self.rebuildMenu()
                }
            }
            self.session = session
            self.setIcon(live: true)
            self.rebuildMenu()
            self.hud.show(label: realtime.label)
            session.start()
        }
    }

    private func stopSession() {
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
        let name = provider == "openai" ? "OpenAI" : "Gemini"
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "\(name) API key"
        alert.informativeText = "Kept in your login keychain. Live sessions are billed by \(name) to this key."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = provider == "openai" ? "sk-…" : "Paste your Gemini API key"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            Keychain.set(provider, field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @objc private func setModel() {
        let provider = Settings.provider
        let fallback =
            provider == "openai" ? OpenAIRealtime.defaultModel
            : provider == "local" ? "qwen3-vl:30b" : GeminiLive.defaultModel
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Model id"
        alert.informativeText = "Leave empty for the default (\(fallback))."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = Settings.model(for: provider) ?? ""
        field.placeholderString = fallback
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            Settings.setModel(field.stringValue.trimmingCharacters(in: .whitespaces), for: provider)
        }
    }

    @objc private func setServer() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Local model server"
        alert.informativeText =
            "Any OpenAI-compatible endpoint. Ollama: http://localhost:11434/v1 · LM Studio: http://localhost:1234/v1. Leave empty for Ollama."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = Settings.localEndpoint ?? ""
        field.placeholderString = "http://localhost:11434/v1"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            Settings.localEndpoint = field.stringValue.trimmingCharacters(in: .whitespaces)
        }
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
        Onboarding.shared.show()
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
}

/// The floating transcript at the bottom of the screen.
final class HUD: NSObject, NSTextFieldDelegate {
    var onSubmit: ((String) -> Void)?
    var onClose: (() -> Void)?

    private var panel: KeyPanel?
    private let status = NSTextField(labelWithString: "")
    private let transcript = NSTextView()
    private let input = NSTextField()
    private var lastWho = ""
    private var hideWork: DispatchWorkItem?

    private func build() -> KeyPanel {
        let size = NSSize(width: 520, height: 210)
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let frame = NSRect(x: screen.midX - size.width / 2, y: screen.minY + 24, width: size.width, height: size.height)
        let panel = KeyPanel(
            contentRect: frame, styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .closable],
            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none

        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.autoresizingMask = [.width, .height]
        panel.contentView = effect

        status.frame = NSRect(x: 16, y: size.height - 34, width: size.width - 32, height: 18)
        status.font = .systemFont(ofSize: 12, weight: .semibold)
        status.textColor = .systemPurple
        effect.addSubview(status)

        let scroll = NSScrollView(frame: NSRect(x: 12, y: 46, width: size.width - 24, height: size.height - 86))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        transcript.frame = scroll.bounds
        transcript.isEditable = false
        transcript.drawsBackground = false
        transcript.textContainerInset = NSSize(width: 4, height: 4)
        transcript.autoresizingMask = [.width]
        scroll.documentView = transcript
        effect.addSubview(scroll)

        input.frame = NSRect(x: 12, y: 12, width: size.width - 24, height: 26)
        input.placeholderString = "Talk, or type a request and press Return"
        input.bezelStyle = .roundedBezel
        input.focusRingType = .none
        input.delegate = self
        input.target = self
        input.action = #selector(submit)
        effect.addSubview(input)

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak self] _ in self?.onClose?() }
        return panel
    }

    func show(label: String) {
        hideWork?.cancel()
        if panel == nil { panel = build() }
        transcript.string = ""
        lastWho = ""
        status.stringValue = "● Connecting to \(label)…"
        panel?.orderFrontRegardless()
    }

    func state(_ state: LiveSession.State, label: String) {
        switch state {
        case .connecting: status.stringValue = "● Connecting to \(label)…"
        case .live: status.stringValue = "● Live — \(label) · ⌃⌥Space to end · Esc stops an action"
        case .acting: status.stringValue = "● Acting… (Esc to take over)"
        case .ended: status.stringValue = "Session ended"
        }
    }

    func add(_ who: String, _ text: String) {
        guard panel != nil else { return }
        let storage = transcript.textStorage!
        if who == "turn" {
            lastWho = ""
            return
        }
        let color: NSColor
        let prefix: String
        switch who {
        case "you": color = .labelColor; prefix = "You: "
        case "model": color = .systemPurple; prefix = "Skydive: "
        case "tool": color = .secondaryLabelColor; prefix = "→ "
        case "error": color = .systemRed; prefix = "! "
        default: color = .secondaryLabelColor; prefix = ""
        }
        let font = NSFont.systemFont(ofSize: 13)
        // Streaming text from the same speaker extends its line.
        let continuing = who == lastWho && (who == "model" || who == "you")
        var chunk = continuing ? text : (storage.length > 0 ? "\n" : "") + prefix + text
        if who == "tool" || who == "error" || who == "status" { chunk = (storage.length > 0 ? "\n" : "") + prefix + text }
        storage.append(NSAttributedString(string: chunk, attributes: [.foregroundColor: color, .font: font]))
        lastWho = (who == "tool" || who == "error" || who == "status") ? "" : who
        transcript.scrollToEndOfDocument(nil)
    }

    func hideSoon() {
        status.stringValue = "Session ended"
        let work = DispatchWorkItem { [weak self] in self?.panel?.orderOut(nil) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    @objc private func submit() {
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input.stringValue = ""
        onSubmit?(text)
    }
}
