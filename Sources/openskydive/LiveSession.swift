import AppKit

/// One live session: mic and screen stream to the model, its voice plays,
/// its tool calls run on the same engine the MCP server uses.
final class LiveSession {
    enum State: Equatable {
        case connecting, live, acting, ended
    }

    private(set) var state: State = .connecting {
        didSet {
            let notify = onState
            let next = state
            DispatchQueue.main.async { notify?(next) }
        }
    }
    var onState: ((State) -> Void)?
    /// A line for the transcript: who ("you", "model", "tool", "error") and what.
    var onLine: ((String, String) -> Void)?

    private let provider: RealtimeProvider
    private let toolbox = Toolbox()
    private var audio: AudioIO?
    private let voice: Bool
    private let tools = DispatchQueue(label: "openskydive.tools")
    private let frames = DispatchQueue(label: "openskydive.frames")
    private var frameTimer: DispatchSourceTimer?
    private var lastThumb: [UInt8]?
    private var lastFrame = Date.distantPast
    private var forceFrame = true
    private var pendingTools = 0
    private var said = ""
    private let lock = NSLock()

    init(provider: RealtimeProvider, voice: Bool) {
        self.provider = provider
        self.voice = voice
    }

    func start() {
        provider.onEvent = { [weak self] in self?.handle($0) }
        Overlay.shared.hold(true)
        provider.connect(instructions: LiveBrief.instructions, tools: LiveBrief.tools(toolbox), voice: voice)
    }

    func stop() {
        guard state != .ended else { return }
        state = .ended
        onState = nil
        onLine = nil
        onListening = nil
        frameTimer?.cancel()
        frameTimer = nil
        quiet?.cancel()
        quiet = nil
        audio?.stop()
        audio = nil
        provider.onEvent = nil
        provider.close()
        Overlay.shared.hold(false)
    }

    /// The mic is off until the person turns it on, and goes off again by
    /// itself after a quiet spell, so it is never left listening.
    var onListening: ((Bool) -> Void)?
    var listening: Bool { audio?.listening ?? false }
    private var quiet: DispatchWorkItem?

    func setListening(_ on: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let audio = self.audio, self.state != .ended else { return }
            do {
                try audio.listen(on)
            } catch {
                self.onLine?("error", L("Microphone: \(error). You can still type.", "麦克风出错：\(error)。仍可打字。"))
            }
            if on, audio.listening { self.stayAwake() } else { self.quiet?.cancel() }
            warn("mic \(audio.listening ? "on" : "off")")
            self.onListening?(audio.listening)
        }
    }

    /// Puts the mic off after 20 seconds with nothing said or done.
    private func stayAwake() {
        quiet?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.listening, self.state == .live else { return }
            self.setListening(false)
        }
        quiet = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: item)
    }

    /// Stops the model's voice (the person is about to talk).
    func hush() { audio?.flush() }

    /// Typed instead of spoken.
    func send(text: String) {
        onLine?("you", text)
        frameNow()
        provider.sendText(text)
    }

    private func handle(_ event: RealtimeEvent) {
        switch event {
        case .error(let m): warn("live error: \(m)")
        case .closed(let r): warn("live closed: \(r ?? "-")")
        case .ready: warn("live ready")
        default: break
        }
        switch event {
        case .ready:
            DispatchQueue.main.async { [weak self] in self?.beginStreaming() }
        case .audio(let pcm):
            audio?.play(pcm)
        case .heard(let text):
            onLine?("you", text)
            DispatchQueue.main.async { [weak self] in if self?.listening == true { self?.stayAwake() } }
        case .said(let text):
            said += text
            onLine?("model", text)
        case .interrupted:
            audio?.flush()
        case .turnDone:
            if !said.isEmpty { warn("[model] \(said)") }
            said = ""
            onLine?("turn", "")
            DispatchQueue.main.async { [weak self] in if self?.listening == true { self?.stayAwake() } }
        case .toolCall(let id, let name, let args):
            run(id: id, name: name, args: args)
        case .error(let message):
            onLine?("error", message)
        case .closed(let reason):
            if state != .ended {
                onLine?("error", L("Session ended", "会话已结束") + (reason.map { ": \($0)" } ?? "."))
                DispatchQueue.main.async { [weak self] in self?.stop() }
            }
        }
    }

    private func beginStreaming() {
        guard state == .connecting else { return }
        state = .live
        onLine?("status", L("Live with \(provider.label). Type above, or click the mic to talk. Esc stops an action; the shortcut ends the session.", "已连接 \(provider.label)。在上面输入，或点麦克风说话；Esc 停止操作，快捷键结束会话。"))
        let audio = AudioIO(inputRate: provider.inputRate, outputRate: provider.outputRate) { [weak self] chunk in
            self?.provider.sendAudio(chunk)
        }
        audio.muted = !voice
        do {
            try audio.start()
            self.audio = audio
        } catch {
            onLine?("error", L("Speaker: \(error). You can still type.", "扬声器出错：\(error)。仍可打字。"))
        }

        let timer = DispatchSource.makeTimerSource(queue: frames)
        timer.schedule(deadline: .now(), repeating: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        frameTimer = timer
    }

    /// Sends a frame when the screen changed (at most one a second), or
    /// when asked to (after an action, when the person types).
    private func tick() {
        guard state == .live || state == .acting else { return }
        let thumb = Screen.thumbnail()
        lock.lock()
        let forced = forceFrame
        lock.unlock()
        let changed = Toolbox.differs(thumb, lastThumb) || lastThumb == nil
        guard forced || (changed && Date().timeIntervalSince(lastFrame) >= 1.0) else { return }
        lock.lock()
        forceFrame = false
        lock.unlock()
        lastThumb = thumb
        Screen.refresh()
        let front = AX.frontmost?.processIdentifier
        guard let jpeg = try? Screen.screenshot(quality: 0.6) else { return }
        // The model has now seen this app's screen, so its coordinates count.
        if let front { toolbox.seenApp = front }
        lastFrame = Date()
        provider.sendFrame(jpeg)
    }

    private func frameNow() {
        lock.lock()
        forceFrame = true
        lock.unlock()
        frames.async { [weak self] in self?.tick() }
    }

    private func run(id: String, name: String, args: JSON) {
        lock.lock()
        pendingTools += 1
        lock.unlock()
        state = .acting
        onLine?("tool", Toolbox.saying(name, args))
        Toolbox.progress = { [weak self] text in self?.onLine?("tool", text) }
        tools.async { [weak self] in
            guard let self, self.state != .ended else { return }
            let result = self.toolbox.call(name, args)
            var text = result.text
            if text.count > 12_000 { text = String(text.prefix(12_000)) + "\n…(cut)" }
            // A failed step goes back to the model, which tries another way;
            // the person only hears how it ends.
            warn("[result] \(name): \(Outline.clean(text, 300))")
            // The new screen goes first, so the model sees it with the result.
            self.lock.lock()
            self.forceFrame = true
            self.lock.unlock()
            self.frames.sync { self.tick() }
            self.provider.sendToolResult(id: id, name: name, output: (result.isError ? "Error: " : "") + text)
            self.lock.lock()
            self.pendingTools -= 1
            let idle = self.pendingTools == 0
            self.lock.unlock()
            if idle && self.state == .acting { self.state = .live }
        }
    }

    static func describe(_ name: String, _ args: JSON) -> String {
        if name == "act", let steps = args["steps"] as? [JSON] {
            let parts = steps.prefix(6).map { step -> String in
                let action = step["action"] as? String ?? "?"
                let what = (step["target"] ?? step["text"] ?? step["keys"] ?? step["app"] ?? step["url"]).map { "\($0)" }
                return what.map { "\(action) \(Outline.clean($0, 30))" } ?? action
            }
            return "act: " + parts.joined(separator: " → ") + (steps.count > 6 ? " …" : "")
        }
        let what = (args["target"] ?? args["text"] ?? args["keys"] ?? args["app"] ?? args["url"]).map { "\($0)" }
        return what.map { "\(name) \(Outline.clean($0, 40))" } ?? name
    }
}
