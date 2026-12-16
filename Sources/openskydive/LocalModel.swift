import AVFoundation
import Foundation
import Speech

/// Everything on this Mac, no API key: Apple's on-device speech
/// recognition, a local model behind an OpenAI-compatible endpoint (Ollama,
/// LM Studio, llama.cpp, mlx-lm…) and the system voice. Turn-based rather
/// than streaming: a pause ends what you said, the model works through its
/// tool calls, then answers aloud. Each turn carries the control outline as
/// text, so small models can aim at names instead of pixels.
@available(macOS 26, *)
final class LocalModel: RealtimeProvider {
    var label: String { "Local · \(model)" }
    let inputRate: Double = 16_000
    let outputRate: Double = 24_000
    private var _onEvent: ((RealtimeEvent) -> Void)?
    var onEvent: ((RealtimeEvent) -> Void)? {
        get { lock.withLock { _onEvent } }
        set { lock.withLock { _onEvent = newValue } }
    }

    static let defaultEndpoint = "http://localhost:11434/v1"
    static let defaultModel = "qwen3-vl:30b"

    private let endpoint: String
    private let model: String
    private let locale: Locale
    private var instructions = ""
    private var tools: [JSON] = []
    private var voice = true

    private var history: [JSON] = []
    private var latestFrame: Data?
    private var pendingCalls: Set<String> = []
    private var rounds = 0
    private var busy = false
    private var queued: [String] = []
    private var closed = false
    private let lock = NSLock()
    private let work = DispatchQueue(label: "openskydive.local")

    // Speech
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzerFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var heard = ""
    private var turnTimer: DispatchWorkItem?
    private var prepareTask: Task<Void, Never>?
    private var listenTask: Task<Void, Never>?
    private let speech = AVSpeechSynthesizer()
    private let speechDelegate = SpeechDone()

    private var isClosed: Bool { lock.withLock { closed } }
    private var cancelled: Bool { isClosed || Task.isCancelled }

    init(endpoint: String?, model: String?, locale: Locale) {
        self.endpoint = (endpoint ?? LocalModel.defaultEndpoint).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        self.model = model ?? LocalModel.defaultModel
        self.locale = locale
        speech.delegate = speechDelegate
    }

    func connect(instructions: String, tools: [JSON], voice: Bool) {
        self.instructions =
            instructions + """

                Every request comes with the current outline of the front app's controls (ids like e12) and \
                usually a screenshot. Aim at ids or visible text from the outline; avoid pixel coordinates. \
                Keep spoken answers to one or two short sentences.
                """
        self.tools = tools.map { tool in
            [
                "type": "function",
                "function": [
                    "name": tool["name"] ?? "",
                    "description": tool["description"] ?? "",
                    "parameters": tool["inputSchema"] ?? ["type": "object"],
                ],
            ]
        }
        self.voice = voice
        let task = Task { [weak self] in
            guard let self else { return }
            await self.prepare()
        }
        lock.withLock { prepareTask = task }
    }

    private func prepare() async {
        guard !cancelled else { return }
        // Is a model server there, and does it have the model?
        do {
            var request = URLRequest(url: URL(string: endpoint + "/models")!)
            request.timeoutInterval = 4
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !cancelled else { return }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ToolError("HTTP error") }
            let ids = ((try? JSONSerialization.jsonObject(with: data)) as? JSON)?["data"] as? [JSON] ?? []
            let names = ids.compactMap { $0["id"] as? String }
            if !names.isEmpty && !names.contains(model) && !names.contains(model + ":latest") {
                guard !cancelled else { return }
                onEvent?(.error("The local server has no model \"\(model)\" (it has: \(names.prefix(6).joined(separator: ", "))). Pull it (ollama pull \(model)) or pick one under Set Model Id…"))
                onEvent?(.closed(nil))
                return
            }
        } catch {
            guard !cancelled else { return }
            onEvent?(.error("No local model server at \(endpoint). Install Ollama (brew install ollama), start it (ollama serve) and pull a model (ollama pull \(LocalModel.defaultModel))."))
            onEvent?(.closed(nil))
            return
        }

        // On-device speech recognition, downloading the language once.
        do {
            guard !cancelled else { return }
            let transcriber = SpeechTranscriber(
                locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
            if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                guard !cancelled else { return }
                onEvent?(.said("(Downloading the \(locale.identifier) speech model once…) "))
                try await install.downloadAndInstall()
                guard !cancelled else { return }
            }
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            guard !cancelled else { return }
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let keep = lock.withLock { () -> Bool in
                guard !closed else { return false }
                self.analyzerFormat = format
                self.input = continuation
                self.analyzer = analyzer
                return true
            }
            guard keep else {
                continuation.finish()
                return
            }
            try await analyzer.start(inputSequence: stream)
            if cancelled {
                continuation.finish()
                await analyzer.cancelAndFinishNow()
                return
            }
            let task = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        guard let self, !self.isClosed else { return }
                        self.transcribed(String(result.text.characters), final: result.isFinal)
                    }
                } catch is CancellationError {
                } catch {
                    guard let self, !self.isClosed else { return }
                    self.onEvent?(.error("Speech recognition stopped: \(error.localizedDescription)"))
                }
            }
            let shouldCancel = lock.withLock { () -> Bool in
                if closed { return true }
                listenTask = task
                return false
            }
            if shouldCancel {
                task.cancel()
                continuation.finish()
                await analyzer.cancelAndFinishNow()
                return
            }
        } catch {
            guard !cancelled else { return }
            onEvent?(.error("Speech recognition unavailable (\(error.localizedDescription)); you can still type."))
        }
        guard !cancelled else { return }
        onEvent?(.ready)
    }

    // MARK: Hearing

    func sendAudio(_ pcm16: Data) {
        // Half-duplex: while the Mac speaks, it does not listen to itself.
        let (input, target) = lock.withLock { (self.input, self.analyzerFormat) }
        guard !speech.isSpeaking, let input, let target, pcm16.count >= 2 else { return }
        let frames = pcm16.count / 2
        guard
            let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: inputRate, channels: 1, interleaved: true),
            let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(frames))
        else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm16.withUnsafeBytes { raw in
            buffer.int16ChannelData![0].update(from: raw.bindMemory(to: Int16.self).baseAddress!, count: frames)
        }
        if source == target {
            input.yield(AnalyzerInput(buffer: buffer))
            return
        }
        if converter == nil { converter = AVAudioConverter(from: source, to: target) }
        guard let converter,
            let out = AVAudioPCMBuffer(
                pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(frames) * target.sampleRate / inputRate) + 64)
        else { return }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return buffer
        }
        if error == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
    }

    /// Final pieces add up to what was said; a pause of ~0.9 s after the
    /// last piece ends the turn.
    private func transcribed(_ text: String, final: Bool) {
        work.async { [self] in
            if final {
                heard += text
            }
            turnTimer?.cancel()
            let timer = DispatchWorkItem { [weak self] in self?.endOfTurn() }
            turnTimer = timer
            work.asyncAfter(deadline: .now() + (final ? 0.9 : 1.6), execute: timer)
        }
    }

    private func endOfTurn() {
        let said = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        heard = ""
        guard !said.isEmpty else { return }
        onEvent?(.heard(said))
        userTurn(said)
    }

    func sendFrame(_ jpeg: Data) {
        lock.lock()
        latestFrame = jpeg
        lock.unlock()
    }

    func sendText(_ text: String) {
        work.async { self.userTurn(text) }
    }

    // MARK: The model

    private func userTurn(_ text: String) {
        guard !isClosed else { return }
        if busy {
            queued.append(text)
            return
        }
        busy = true
        rounds = 0
        if speech.isSpeaking { speech.stopSpeaking(at: .immediate) }
        history.append(message(role: "user", text: text + "\n\n" + outline(), withFrame: true))
        ask()
    }

    func sendToolResult(id: String, name: String, output: String) {
        work.async { [self] in
            history.append(["role": "tool", "tool_call_id": id, "content": output])
            pendingCalls.remove(id)
            guard pendingCalls.isEmpty else { return }
            history.append(message(role: "user", text: "(The screen after those actions.)", withFrame: true))
            ask()
        }
    }

    private func message(role: String, text: String, withFrame: Bool) -> JSON {
        lock.lock()
        let frame = latestFrame
        lock.unlock()
        guard withFrame, let frame else { return ["role": role, "content": text] }
        // Only the newest screenshot stays in the history.
        for i in history.indices {
            if let parts = history[i]["content"] as? [JSON] {
                let texts = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
                history[i]["content"] = texts + "\n(earlier screenshot omitted)"
            }
        }
        return [
            "role": role,
            "content": [
                ["type": "text", "text": text],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(frame.base64EncodedString())"]],
            ],
        ]
    }

    private func outline() -> String {
        guard AX.isTrusted else { return "" }
        return "Current screen:\n" + Toolbox().outline(scope: .window, maxNodes: 150)
    }

    private func ask() {
        guard !isClosed else { return }
        rounds += 1
        guard rounds <= 15 else {
            finish("I stopped after many steps; tell me how to continue.")
            return
        }
        // Keep the conversation from growing without bound.
        if history.count > 40 { history.removeFirst(history.count - 40) }
        while let first = history.first, (first["role"] as? String) == "tool" { history.removeFirst() }

        let body: JSON = [
            "model": model,
            "messages": [["role": "system", "content": instructions]] + history,
            "tools": tools,
            "stream": false,
            "temperature": 0.2,
        ]
        var request = URLRequest(url: URL(string: endpoint + "/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 180
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            self?.work.async { self?.answered(data, error) }
        }.resume()
    }

    private func answered(_ data: Data?, _ error: Error?) {
        guard !isClosed else { return }
        guard let data, let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON else {
            finish(nil, error: "The local model did not answer: \(error?.localizedDescription ?? "no data")")
            return
        }
        if let err = json["error"] as? JSON {
            finish(nil, error: "Local model: \(err["message"] as? String ?? "\(err)")")
            return
        }
        guard let choice = (json["choices"] as? [JSON])?.first, let message = choice["message"] as? JSON else {
            finish(nil, error: "Local model: unexpected answer.")
            return
        }
        var assistant: JSON = ["role": "assistant", "content": message["content"] as? String ?? ""]
        let calls = message["tool_calls"] as? [JSON] ?? []
        if !calls.isEmpty {
            assistant["tool_calls"] = calls
            history.append(assistant)
            let spoken = LocalModel.clean(message["content"] as? String ?? "")
            if !spoken.isEmpty { onEvent?(.said(spoken + " ")) }
            for (i, call) in calls.enumerated() {
                let function = call["function"] as? JSON ?? [:]
                let id = call["id"] as? String ?? "call_\(rounds)_\(i)"
                let raw = function["arguments"]
                let args: JSON =
                    (raw as? JSON)
                    ?? (raw as? String).flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? JSON } ?? [:]
                pendingCalls.insert(id)
                onEvent?(.toolCall(id: id, name: function["name"] as? String ?? "", args: args))
            }
            return
        }
        history.append(assistant)
        finish(LocalModel.clean(message["content"] as? String ?? ""))
    }

    private func finish(_ reply: String?, error: String? = nil) {
        if let error { onEvent?(.error(error)) }
        if let reply, !reply.isEmpty {
            onEvent?(.said(reply))
            if voice { say(reply) }
        }
        onEvent?(.turnDone)
        busy = false
        if !queued.isEmpty {
            let next = queued.removeFirst()
            userTurn(next)
        }
    }

    private func say(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice =
            AVSpeechSynthesisVoice(language: locale.identifier.replacingOccurrences(of: "_", with: "-"))
            ?? AVSpeechSynthesisVoice(language: locale.language.languageCode?.identifier ?? "en")
        utterance.rate = 0.52
        speech.speak(utterance)
    }

    /// Drops a reasoning model's thinking and markdown noise from what is shown and spoken.
    static func clean(_ text: String) -> String {
        var t = text
        while let start = t.range(of: "<think>"), let end = t.range(of: "</think>", range: start.upperBound..<t.endIndex) {
            t.removeSubrange(start.lowerBound..<end.upperBound)
        }
        if let end = t.range(of: "</think>") { t.removeSubrange(t.startIndex..<end.upperBound) }
        return t.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func close() {
        let (prep, listen, cont, analyzer) = lock.withLock {
            () -> (Task<Void, Never>?, Task<Void, Never>?, AsyncStream<AnalyzerInput>.Continuation?, SpeechAnalyzer?) in
            closed = true
            _onEvent = nil
            let p = prepareTask
            let l = listenTask
            let c = input
            let a = self.analyzer
            prepareTask = nil
            listenTask = nil
            input = nil
            self.analyzer = nil
            return (p, l, c, a)
        }
        prep?.cancel()
        listen?.cancel()
        cont?.finish()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        work.async { [weak self] in
            self?.turnTimer?.cancel()
            self?.turnTimer = nil
        }
        speech.stopSpeaking(at: .immediate)
    }
}

private final class SpeechDone: NSObject, AVSpeechSynthesizerDelegate {}
