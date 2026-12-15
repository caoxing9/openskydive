import Foundation

/// What a realtime model says back, whichever provider it is.
enum RealtimeEvent {
    case ready
    /// The model's voice: 16-bit mono PCM at the provider's output rate.
    case audio(Data)
    /// What the person said, as transcribed.
    case heard(String)
    /// What the model said, as text.
    case said(String)
    case toolCall(id: String, name: String, args: JSON)
    /// The person talked over the model: drop the audio queued.
    case interrupted
    case turnDone
    case error(String)
    case closed(String?)
}

/// A live, two-way session with a multimodal model: mic audio and screen
/// frames in, voice, text and tool calls out.
protocol RealtimeProvider: AnyObject {
    var label: String { get }
    /// Mic sample rate the model wants.
    var inputRate: Double { get }
    /// Sample rate of the audio it sends back.
    var outputRate: Double { get }
    var onEvent: ((RealtimeEvent) -> Void)? { get set }

    func connect(instructions: String, tools: [JSON], voice: Bool)
    func sendAudio(_ pcm16: Data)
    func sendFrame(_ jpeg: Data)
    func sendText(_ text: String)
    func sendToolResult(id: String, name: String, output: String)
    func close()
}

/// A JSON-over-WebSocket connection with a receive loop.
final class Socket: NSObject, URLSessionWebSocketDelegate {
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    var onMessage: ((JSON) -> Void)?
    var onOpen: (() -> Void)?
    var onClose: ((String?) -> Void)?
    private var closed = false

    func open(_ request: URLRequest) {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        self.session = session
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 64 * 1024 * 1024
        self.task = task
        task.resume()
        receive()
    }

    private func receive() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let data: Data?
                switch message {
                case .string(let s): data = s.data(using: .utf8)
                case .data(let d): data = d
                @unknown default: data = nil
                }
                if let data, let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON {
                    self.onMessage?(json)
                }
                self.receive()
            case .failure(let error):
                // Prefer what the server said when it closed on us.
                if let task = self.task, task.closeCode != .invalid {
                    let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    self.finish("closed (\(task.closeCode.rawValue))" + (reason.isEmpty ? "" : ": \(reason)"))
                } else {
                    self.finish(error.localizedDescription)
                }
            }
        }
    }

    func send(_ message: JSON) {
        guard let task, !closed,
            let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]),
            let text = String(data: data, encoding: .utf8)
        else { return }
        task.send(.string(text)) { error in
            if let error { warn("send: \(error.localizedDescription)") }
        }
    }

    func close() {
        guard !closed else { return }
        task?.cancel(with: .normalClosure, reason: nil)
        finish(nil)
    }

    private func finish(_ reason: String?) {
        guard !closed else { return }
        closed = true
        onClose?(reason)
        session?.invalidateAndCancel()
    }

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?
    ) {
        onOpen?()
    }

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let text = reason.flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 }
        finish(text ?? (closeCode == .normalClosure ? nil : "closed (\(closeCode.rawValue))"))
    }
}

/// What the live model is told, whichever it is.
enum LiveBrief {
    static var instructions: String { base + language + "\n" + apps + "\n" + listening }

    static let base = """
        You are OpenSkydive, a voice assistant that sees the person's Mac screen and operates it for them.
        Screen frames arrive about once a second while the screen changes, as JPEG images whose pixels are \
        the coordinate space of every tool. Say as little as possible: the person sees a status line \
        naming each step, so never announce what you are about to do or narrate steps; just do them. \
        When a task is done, say one short sentence only if it carries something they can't see (an \
        answer, a choice, a problem); after a plain action like opening an app say a word such as "好了" \
        or "Done", or nothing, and only once per request. Do each step once: an action that \
        succeeded is not repeated. No pleasantries or offers ("好的", "马上为您", "请问还有什么可以帮您"). \
        Every reply is one short sentence: about 12 characters in Chinese or 8 words in English, never \
        two sentences, no explanations or reasons unless asked, no closing remarks. Answer a question \
        with just the answer ("3 点", "下周二", "没找到"). Speak in the language the person uses.
        To act, prefer `act` with several steps at once, aiming at visible text ("Save"), role:text \
        ("button:Save", "textfield:Search") or ids from `observe`; use "x,y" pixels only when there is no \
        such element. Call `observe` when you need exact ids or the frame is unclear. Use `open` to launch \
        apps and URLs. Do what the person asks (moving and arranging files, icons and windows, editing, \
        navigating) without asking for permission; move things with `drag`. Confirm first only before \
        sending messages or email, payments or purchases, and deleting things. If a tool answers that \
        the person pressed Esc, stop and ask them.
        """

    /// The person's language by default, so background noise doesn't flip it.
    static var language: String {
        Settings.speechLocale.identifier.hasPrefix("zh")
            ? "\nSpeak Simplified Chinese (简体中文) unless the person clearly speaks another language to you."
            : "\nSpeak English unless the person clearly speaks another language to you."
    }

    static let apps = """
        Many apps (chat apps like Feishu, WeChat, Slack; Electron apps) don't show their content in the \
        outline. There, use the app's own keyboard way: its search (usually cmd+k or cmd+f), type the \
        name, pick the result with return or a click on what the screenshot shows, then type in the \
        message box. Only aim at coordinates read from the latest screenshot of the app now in front; \
        if a step lands in another app, observe again instead of repeating it.
        """

    static let listening = """
        The microphone also hears the room, and the person often talks to someone else or to themselves. \
        Respond only to a request for you to do something on this Mac, or a question put to you. To \
        anything else (chat, remarks, thanks, "没毛病", "OK", fragments, noise) say nothing at all: no \
        reply, no acknowledgement, no offer of help. A greeting gets one word ("在"/"Here"), never \
        "请问有什么可以帮您". Never touch the screen for something that wasn't a clear request.
        """

    /// The MCP tools minus the ones that make no sense live.
    static func tools(_ toolbox: Toolbox) -> [JSON] {
        toolbox.definitions.filter { ($0["name"] as? String) != "permissions" }
    }
}
