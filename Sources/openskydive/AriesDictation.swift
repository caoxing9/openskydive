import AVFoundation
import Foundation

/// What the capsule's mic dictates with: Aries's own speech models when
/// Aries runs on this Mac, else the Mac's (`Dictation`).
protocol Dictating: AnyObject {
    /// The words not yet handed out: the settled ones plus the guess still changing.
    var onText: ((String) -> Void)? { get set }
    /// Set, each settled piece (the speaker paused) is handed out here once
    /// and leaves `onText`, so the caller can act on it while the mic stays on.
    var onSegment: ((String) -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    var running: Bool { get }
    func start(locale: Locale, ready: @escaping (Error?) -> Void)
    func finish(_ done: @escaping (String) -> Void)
    func cancel()
}

@available(macOS 26, *)
extension Dictation: Dictating {}

/// Dictation through the Aries service on this Mac (its `speech/*`
/// requests): the audio streams to the speech model Aries has downloaded
/// (SenseVoice, else Qwen3-ASR), the words come back as the speaker pauses,
/// so the end is all but there when the mic is clicked off.
final class AriesDictation: NSObject, Dictating, URLSessionWebSocketDelegate, @unchecked Sendable {
    private var _onText: ((String) -> Void)?
    private var _onSegment: ((String) -> Void)?
    private var _onError: ((String) -> Void)?
    var onText: ((String) -> Void)? {
        get { lock.withLock { _onText } }
        set { lock.withLock { _onText = newValue } }
    }
    var onSegment: ((String) -> Void)? {
        get { lock.withLock { _onSegment } }
        set { lock.withLock { _onSegment = newValue } }
    }
    var onError: ((String) -> Void)? {
        get { lock.withLock { _onError } }
        set { lock.withLock { _onError = newValue } }
    }
    private var _running = false
    var running: Bool { lock.withLock { _running } }
    private var micOpened = false

    private let url: URL
    private let token: String
    private let engine: String
    private var session: URLSession?
    private var socket: URLSessionWebSocketTask?
    private let audio = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private let id = UUID().uuidString
    private let lock = NSLock()
    private var texts: [String] = []
    private var partial = ""
    private var waiting: [String: (JSON) -> Void] = [:]
    private var ready: ((Error?) -> Void)?

    /// The Aries service on this Mac and a model it has, else nil.
    init?(home: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aries/service")) {
        guard
            let pid = try? Data(contentsOf: home.appendingPathComponent("aries.pid")),
            let listen = (try? JSONSerialization.jsonObject(with: pid) as? JSON)?["listen"] as? String,
            let token = try? String(contentsOf: home.appendingPathComponent("local-credential"), encoding: .utf8),
            let url = URL(string: "ws://\(listen)/ws")
        else { return nil }
        let models = home.appendingPathComponent("models/speech")
        let have = (try? FileManager.default.contentsOfDirectory(atPath: models.path)) ?? []
        if have.contains(where: { $0.contains("sense-voice") }) {
            engine = "sense-voice"
        } else if have.contains(where: { $0.contains("qwen3-asr") }) {
            engine = "qwen3-asr"
        } else {
            return nil
        }
        self.url = url
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        super.init()
    }

    private var text: String {
        lock.withLock {
            // Pieces join with a space only between Latin words, as Aries does.
            var whole = ""
            for piece in texts + [partial] where !piece.isEmpty {
                if let last = whole.last, let first = piece.first, last.isASCII && last.isLetter, first.isASCII && first.isLetter {
                    whole += " "
                }
                whole += piece
            }
            return whole.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func start(locale: Locale, ready: @escaping (Error?) -> Void) {
        let canStart = lock.withLock { () -> Bool in
            guard !_running else { return false }
            _running = true
            self.ready = ready
            return true
        }
        guard canStart else { return }
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        let socket = session.webSocketTask(with: url)
        lock.withLock {
            self.session = session
            self.socket = socket
        }
        socket.resume()
        send(["type": "hello", "protocolVersion": 1, "capabilities": [:] as JSON,
              "auth": ["kind": "localCredential", "token": token]])
        receive()
        request("speech/start", ["id": id, "engine": engine]) { [weak self] reply in
            guard let self, self.running else { return }
            if let error = reply["error"] as? String {
                self.fail(ToolError(error))
                return
            }
            do {
                try self.openMic()
                guard self.running else {
                    self.closeMic()
                    return
                }
                warn("dictation via Aries (\(self.engine))")
                let readyCallback = self.lock.withLock { () -> ((Error?) -> Void)? in
                    let cb = self.ready
                    self.ready = nil
                    return cb
                }
                DispatchQueue.main.async { readyCallback?(nil) }
            } catch {
                self.fail(error)
            }
        }
    }

    private func fail(_ error: Error) {
        let (wasRunning, readyCallback, errorCallback) = lock.withLock { () -> (Bool, ((Error?) -> Void)?, ((String) -> Void)?) in
            let r = _running
            let rc = ready
            let ec = _onError
            ready = nil
            return (r, rc, ec)
        }
        closeMic()
        teardown()
        guard wasRunning || readyCallback != nil else { return }
        DispatchQueue.main.async {
            if let readyCallback {
                readyCallback(error)
            } else {
                errorCallback?(error.localizedDescription)
            }
        }
    }

    private func openMic() throws {
        guard running else { return }
        let mic = audio.inputNode
        let micFormat = mic.outputFormat(forBus: 0)
        guard micFormat.sampleRate > 0, micFormat.channelCount > 0 else { throw ToolError("No microphone input.") }
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: micFormat.sampleRate, channels: 1, interleaved: false)!
        converter = AVAudioConverter(from: mono, to: format)
        mic.installTap(onBus: 0, bufferSize: 1600, format: micFormat) { [weak self] buffer, _ in
            guard let self, let first = buffer.floatChannelData?[0],
                let one = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength)
            else { return }
            one.frameLength = buffer.frameLength
            one.floatChannelData![0].update(from: first, count: Int(buffer.frameLength))
            self.feed(one)
        }
        lock.withLock { micOpened = true }
        audio.prepare()
        do {
            try audio.start()
        } catch {
            closeMic()
            throw error
        }
    }

    private func feed(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = format.sampleRate / buffer.format.sampleRate
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64)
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
        guard error == nil, out.frameLength > 0, let samples = out.int16ChannelData else { return }
        let data = Data(bytes: samples[0], count: Int(out.frameLength) * 2)
        send(["type": "session", "message": ["type": "speech/audio", "id": id, "audio": data.base64EncodedString()] as JSON])
    }

    func finish(_ done: @escaping (String) -> Void) {
        guard running else { return done("") }
        closeMic()
        var answered = false
        let answer: (String) -> Void = { [weak self] text in
            DispatchQueue.main.async {
                guard !answered else { return }
                answered = true
                self?.teardown()
                done(text)
            }
        }
        request("speech/finish", ["id": id]) { [weak self] reply in
            // Streaming, what the service holds was already handed out piece by piece.
            answer(self?.onSegment != nil ? (self?.text ?? "") : (reply["text"] as? String) ?? self?.text ?? "")
        }
        // The model's last piece is quick; don't wait long on a stuck service.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in answer(self?.text ?? "") }
    }

    func cancel() {
        guard running else { return }
        closeMic()
        send(["type": "session", "message": ["type": "speech/abort", "id": id] as JSON])
        teardown()
    }

    private func closeMic() {
        let shouldClose = lock.withLock { () -> Bool in
            guard micOpened else { return false }
            micOpened = false
            return true
        }
        guard shouldClose else { return }
        audio.inputNode.removeTap(onBus: 0)
        audio.stop()
    }

    private func teardown() {
        closeMic()
        let (sock, sess) = lock.withLock { () -> (URLSessionWebSocketTask?, URLSession?) in
            _running = false
            _onText = nil
            _onSegment = nil
            _onError = nil
            ready = nil
            waiting.removeAll()
            let s = socket
            let u = session
            socket = nil
            session = nil
            return (s, u)
        }
        sock?.cancel(with: .normalClosure, reason: nil)
        sess?.invalidateAndCancel()
    }

    // MARK: The service

    private func request(_ type: String, _ body: JSON, _ reply: @escaping (JSON) -> Void) {
        let requestId = UUID().uuidString
        lock.withLock { waiting[requestId] = reply }
        var message = body
        message["type"] = type
        message["requestId"] = requestId
        send(["type": "session", "message": message])
    }

    private func send(_ value: JSON) {
        guard let socket = lock.withLock({ self.socket }),
            let data = try? JSONSerialization.data(withJSONObject: value),
            let text = String(data: data, encoding: .utf8)
        else { return }
        socket.send(.string(text)) { _ in }
    }

    private func receive() {
        lock.withLock { socket }?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                if self.running { self.fail(error) }
            case .success(let message):
                if case .string(let text) = message,
                    let value = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? JSON
                {
                    self.handle(value)
                }
                if self.running { self.receive() }
            }
        }
    }

    private func handle(_ value: JSON) {
        if value["type"] as? String == "hello.rejected" {
            fail(ToolError("Aries would not let OpenSkydive in."))
            return
        }
        guard let message = value["message"] as? JSON, let type = message["type"] as? String else { return }
        let payload = message["payload"] as? JSON ?? [:]
        if let requestId = payload["requestId"] as? String {
            let reply = lock.withLock { waiting.removeValue(forKey: requestId) }
            if type == "rpc_error" || payload["error"] != nil {
                reply?(["error": payload["error"] as? String ?? payload["message"] as? String ?? "Aries could not dictate."])
            } else {
                reply?(payload)
            }
            return
        }
        guard payload["id"] as? String == id else { return }
        switch type {
        case "speech/text":
            let piece = payload["text"] as? String ?? ""
            let segmentCallback = lock.withLock { () -> ((String) -> Void)? in
                let cb = _onSegment
                // Streaming: the piece goes out now rather than piling up.
                if cb == nil { texts.append(piece) }
                partial = ""
                return cb
            }
            if let segmentCallback, !piece.isEmpty { DispatchQueue.main.async { segmentCallback(piece) } }
        case "speech/partial":
            lock.withLock { partial = payload["text"] as? String ?? "" }
        case "speech/error":
            fail(ToolError(payload["error"] as? String ?? "Dictation stopped."))
            return
        default:
            return
        }
        let now = text
        let textCallback = lock.withLock { _onText }
        DispatchQueue.main.async { textCallback?(now) }
    }
}
