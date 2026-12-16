import Foundation

/// Google's Gemini Live API over its raw WebSocket: 16 kHz PCM and JPEG
/// frames in, 24 kHz PCM voice, transcripts and function calls out.
/// Sessions are kept going past the connection limit with resumption
/// handles, and past the audio+video time limit with a sliding window.
final class GeminiLive: RealtimeProvider {
    let label = "Gemini Live"
    let inputRate: Double = 16_000
    let outputRate: Double = 24_000
    var onEvent: ((RealtimeEvent) -> Void)?

    static let defaultModel = "gemini-4-live"

    private let key: String
    private let model: String
    private var socket: Socket?
    private var ready = false
    private var closing = false
    private var resumeHandle: String?
    private var resumeAttempts = 0
    private var setup: JSON = [:]
    private let lock = NSLock()

    init(key: String, model: String?) {
        self.key = key
        self.model = model ?? GeminiLive.defaultModel
    }

    func connect(instructions: String, tools: [JSON], voice: Bool) {
        let declarations: [JSON] = tools.map { tool in
            [
                "name": tool["name"] ?? "",
                "description": tool["description"] ?? "",
                "parameters": GeminiLive.schema(tool["inputSchema"] as? JSON ?? ["type": "object"]),
            ]
        }
        // Live models answer in audio only; with spoken replies off the
        // audio is simply not played and the transcript stands in.
        let generation: JSON = [
            "responseModalities": ["AUDIO"],
            "mediaResolution": "MEDIA_RESOLUTION_MEDIUM",
            "speechConfig": [
                "voiceConfig": ["prebuiltVoiceConfig": ["voiceName": "Kore"]],
                "languageCode": Settings.speechLocale.identifier.hasPrefix("zh") ? "cmn-CN" : "en-US",
            ],
        ]
        var body: JSON = [
            "model": model.hasPrefix("models/") ? model : "models/\(model)",
            "generationConfig": generation,
            "systemInstruction": ["parts": [["text": instructions]]],
            "tools": [["functionDeclarations": declarations]],
            "inputAudioTranscription": [:] as JSON,
            // Audio+video sessions end after two minutes without this.
            "contextWindowCompression": ["slidingWindow": [:] as JSON],
            "sessionResumption": [:] as JSON,
        ]
        body["outputAudioTranscription"] = [:] as JSON
        // Lets the model stay silent when what it heard wasn't for it (the
        // room, the person talking to someone else) instead of answering every turn.
        body["proactivity"] = ["proactiveAudio": true]
        setup = body
        open()
    }

    private func open() {
        var setup = self.setup
        if let resumeHandle { setup["sessionResumption"] = ["handle": resumeHandle] }
        let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
        let url = URL(
            string:
                "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=\(encoded)"
        )!
        let socket = Socket()
        socket.onOpen = { [weak socket] in socket?.send(["setup": setup]) }
        socket.onMessage = { [weak self] in self?.handle($0) }
        socket.onClose = { [weak self, weak socket] reason in
            // A connection we already replaced says nothing about the current one.
            guard let self, let socket, self.isCurrent(socket) else { return }
            self.closed(reason)
        }
        lock.lock()
        self.socket = socket
        ready = false
        lock.unlock()
        socket.open(URLRequest(url: url))
    }

    private func isCurrent(_ socket: Socket) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return self.socket === socket
    }

    private func closed(_ reason: String?) {
        lock.lock()
        let wasClosing = closing
        // Also covers a resume that itself failed before its setup finished
        // (the server may still be counting the old connection, which ends
        // with "1008: session is already connected to an existing client"):
        // try again a few times before giving the session up.
        let canResume = resumeHandle != nil && resumeAttempts < 5
        if canResume { resumeAttempts += 1 }
        let attempt = resumeAttempts
        lock.unlock()
        if wasClosing { return }
        // The connection ran out (about 10 minutes): carry on where it was.
        if canResume {
            reopen(after: attempt == 1 ? 0 : 0.5 * Double(attempt))
            return
        }
        onEvent?(.closed(reason))
    }

    private func reopen(after delay: TimeInterval) {
        if delay <= 0 {
            open()
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stop = self.closing
            self.lock.unlock()
            if !stop { self.open() }
        }
    }

    private func handle(_ message: JSON) {
        if message["setupComplete"] != nil {
            lock.lock()
            let first = !ready && resumeHandle == nil
            ready = true
            resumeAttempts = 0
            lock.unlock()
            if first { onEvent?(.ready) }
            return
        }
        if let update = message["sessionResumptionUpdate"] as? JSON, bool(update["resumable"]),
            let handle = update["newHandle"] as? String, !handle.isEmpty
        {
            lock.lock()
            resumeHandle = handle
            lock.unlock()
        }
        if message["goAway"] != nil {
            // The server is about to drop us; resume on a fresh connection.
            lock.lock()
            let old = socket
            lock.unlock()
            if resumeHandle != nil {
                old?.onClose = nil
                old?.close()
                // Give the server a moment to let go of this connection:
                // a second one on the same session is refused (1008).
                reopen(after: 0.5)
            }
            return
        }
        if let content = message["serverContent"] as? JSON {
            if bool(content["interrupted"]) { onEvent?(.interrupted) }
            if let turn = content["modelTurn"] as? JSON, let parts = turn["parts"] as? [JSON] {
                for part in parts {
                    if let inline = part["inlineData"] as? JSON, let b64 = inline["data"] as? String,
                        let data = Data(base64Encoded: b64)
                    {
                        onEvent?(.audio(data))
                    }
                    if let text = part["text"] as? String, !text.isEmpty, !bool(part["thought"]) {
                        onEvent?(.said(text))
                    }
                }
            }
            if let heard = (content["inputTranscription"] as? JSON)?["text"] as? String, !heard.isEmpty {
                onEvent?(.heard(heard))
            }
            if let said = (content["outputTranscription"] as? JSON)?["text"] as? String, !said.isEmpty {
                onEvent?(.said(said))
            }
            if bool(content["turnComplete"]) { onEvent?(.turnDone) }
        }
        if let call = message["toolCall"] as? JSON, let calls = call["functionCalls"] as? [JSON] {
            for c in calls {
                onEvent?(
                    .toolCall(
                        id: c["id"] as? String ?? UUID().uuidString, name: c["name"] as? String ?? "",
                        args: c["args"] as? JSON ?? [:]))
            }
        }
        if let error = message["error"] as? JSON {
            onEvent?(.error(error["message"] as? String ?? "\(error)"))
        }
    }

    private func send(_ message: JSON) {
        lock.lock()
        let socket = ready ? self.socket : nil
        lock.unlock()
        socket?.send(message)
    }

    func sendAudio(_ pcm16: Data) {
        send(["realtimeInput": ["audio": ["data": pcm16.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]])
    }

    func sendFrame(_ jpeg: Data) {
        send(["realtimeInput": ["video": ["data": jpeg.base64EncodedString(), "mimeType": "image/jpeg"]]])
    }

    func sendText(_ text: String) {
        send(["realtimeInput": ["text": text]])
    }

    func sendToolResult(id: String, name: String, output: String) {
        send([
            "toolResponse": [
                "functionResponses": [
                    ["id": id, "name": name, "response": ["result": output, "scheduling": "WHEN_IDLE"]]
                ]
            ]
        ])
    }

    func close() {
        lock.lock()
        closing = true
        let socket = self.socket
        lock.unlock()
        socket?.close()
    }

    /// JSON Schema → the OpenAPI subset Gemini declares parameters in
    /// (upper-case types).
    static func schema(_ s: JSON) -> JSON {
        var out: JSON = [:]
        for (k, v) in s {
            switch k {
            case "type":
                out["type"] = (v as? String)?.uppercased() ?? v
            case "properties":
                var props: JSON = [:]
                for (name, sub) in v as? JSON ?? [:] { props[name] = schema(sub as? JSON ?? [:]) }
                out["properties"] = props
            case "items":
                out["items"] = schema(v as? JSON ?? [:])
            case "description", "enum", "required":
                out[k] = v
            default:
                break
            }
        }
        if let required = out["required"] as? [String], required.isEmpty { out.removeValue(forKey: "required") }
        return out
    }
}
