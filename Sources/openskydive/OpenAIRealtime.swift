import Foundation

/// OpenAI's Realtime API (GA interface) over WebSocket: 24 kHz PCM in and
/// out, screen frames as image items, function calls answered with
/// `function_call_output` + `response.create`.
final class OpenAIRealtime: RealtimeProvider {
    let label = "OpenAI Realtime"
    let inputRate: Double = 24_000
    let outputRate: Double = 24_000
    var onEvent: ((RealtimeEvent) -> Void)?

    static let defaultModel = "gpt-realtime-2.1"

    private let key: String
    private let model: String
    private var socket: Socket?
    private var ready = false
    private var closing = false
    /// Calls answered while a response is still streaming; a new response
    /// is asked for once it is done.
    private var responding = false
    private var owed = false
    private let lock = NSLock()

    init(key: String, model: String?) {
        self.key = key
        self.model = model ?? OpenAIRealtime.defaultModel
    }

    func connect(instructions: String, tools: [JSON], voice: Bool) {
        let functions: [JSON] = tools.map { tool in
            [
                "type": "function",
                "name": tool["name"] ?? "",
                "description": tool["description"] ?? "",
                "parameters": tool["inputSchema"] ?? ["type": "object"],
            ]
        }
        var audio: JSON = [
            "input": [
                "format": ["type": "audio/pcm", "rate": 24000],
                "turn_detection": ["type": "semantic_vad", "eagerness": "high", "interrupt_response": true],
                "transcription": ["model": "gpt-4o-mini-transcribe"],
            ]
        ]
        if voice {
            audio["output"] = ["format": ["type": "audio/pcm", "rate": 24000], "voice": "marin"]
        }
        let session: JSON = [
            "type": "realtime",
            "model": model,
            "instructions": instructions,
            "output_modalities": [voice ? "audio" : "text"],
            "audio": audio,
            "tools": functions,
            "tool_choice": "auto",
        ]
        let encoded = model.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? model
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/realtime?model=\(encoded)")!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let socket = Socket()
        socket.onOpen = { [weak socket] in
            socket?.send(["type": "session.update", "session": session])
        }
        socket.onMessage = { [weak self] in self?.handle($0) }
        socket.onClose = { [weak self] reason in
            guard let self else { return }
            self.lock.lock()
            let closing = self.closing
            self.lock.unlock()
            if !closing { self.onEvent?(.closed(reason)) }
        }
        self.socket = socket
        socket.open(request)
    }

    private func handle(_ event: JSON) {
        let type = event["type"] as? String ?? ""
        switch type {
        case "session.updated":
            lock.lock()
            let first = !ready
            ready = true
            lock.unlock()
            if first { onEvent?(.ready) }
        case "response.created":
            lock.lock()
            responding = true
            lock.unlock()
        case "response.output_audio.delta":
            if let b64 = event["delta"] as? String, let data = Data(base64Encoded: b64) { onEvent?(.audio(data)) }
        case "response.output_audio_transcript.delta", "response.output_text.delta":
            if let text = event["delta"] as? String, !text.isEmpty { onEvent?(.said(text)) }
        case "conversation.item.input_audio_transcription.completed":
            if let text = event["transcript"] as? String, !text.isEmpty { onEvent?(.heard(text)) }
        case "input_audio_buffer.speech_started":
            onEvent?(.interrupted)
        case "response.function_call_arguments.done":
            let raw = event["arguments"] as? String ?? "{}"
            let args = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? JSON ?? [:]
            onEvent?(
                .toolCall(id: event["call_id"] as? String ?? "", name: event["name"] as? String ?? "", args: args))
        case "response.done":
            lock.lock()
            responding = false
            let again = owed
            owed = false
            lock.unlock()
            if again {
                socket?.send(["type": "response.create"])
            } else {
                onEvent?(.turnDone)
            }
        case "error":
            let error = event["error"] as? JSON ?? [:]
            let message = error["message"] as? String ?? "\(error)"
            // Asking for a response while one runs is harmless; say nothing.
            if (error["code"] as? String) == "conversation_already_has_active_response" { return }
            onEvent?(.error(message))
        default:
            break
        }
    }

    private func send(_ message: JSON) {
        lock.lock()
        let socket = ready ? self.socket : nil
        lock.unlock()
        socket?.send(message)
    }

    func sendAudio(_ pcm16: Data) {
        send(["type": "input_audio_buffer.append", "audio": pcm16.base64EncodedString()])
    }

    func sendFrame(_ jpeg: Data) {
        send([
            "type": "conversation.item.create",
            "item": [
                "type": "message", "role": "user",
                "content": [
                    ["type": "input_image", "image_url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())", "detail": "high"]
                ],
            ],
        ])
    }

    func sendText(_ text: String) {
        send([
            "type": "conversation.item.create",
            "item": ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]],
        ])
        requestResponse()
    }

    func sendToolResult(id: String, name: String, output: String) {
        send(["type": "conversation.item.create", "item": ["type": "function_call_output", "call_id": id, "output": output]])
        requestResponse()
    }

    private func requestResponse() {
        lock.lock()
        if responding {
            owed = true
            lock.unlock()
            return
        }
        lock.unlock()
        send(["type": "response.create"])
    }

    func close() {
        lock.lock()
        closing = true
        lock.unlock()
        socket?.close()
    }
}
