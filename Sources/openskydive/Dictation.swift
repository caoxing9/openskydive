import AVFoundation
import Foundation
import Speech

/// Click-to-talk dictation for the capsule, on the Mac's own speech model:
/// the words appear in the field as they are said, and a second click sends
/// them as a typed request. The mic is open only between the two clicks.
@available(macOS 26, *)
final class Dictation: @unchecked Sendable {
    private var _onText: ((String) -> Void)?
    private var _onSegment: ((String) -> Void)?
    private var _onError: ((String) -> Void)?
    /// The words so far: what is settled plus the guess still changing.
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

    private let engine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var startTask: Task<Void, Never>?
    private var results: Task<Void, Never>?
    private var converter: AVAudioConverter?
    private var settled = ""
    private var volatile = ""
    private let lock = NSLock()
    private var _running = false
    private var micOpened = false
    var running: Bool { lock.withLock { _running } }

    private var stopped: Bool { lock.withLock { !_running } || Task.isCancelled }

    var text: String {
        lock.withLock { (settled + volatile).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Opens the mic and starts transcribing. `ready` is called on the main
    /// queue once it is listening (or with an error).
    func start(locale: Locale, ready: @escaping (Error?) -> Void) {
        let canStart = lock.withLock { () -> Bool in
            guard !_running else { return false }
            _running = true
            settled = ""
            volatile = ""
            return true
        }
        guard canStart else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.begin(locale: locale)
                guard !self.stopped else {
                    await self.abortStartup()
                    return
                }
                DispatchQueue.main.async { ready(nil) }
            } catch is CancellationError {
                await self.abortStartup()
            } catch {
                await self.abortStartup()
                DispatchQueue.main.async { ready(error) }
            }
        }
        lock.withLock { startTask = task }
    }

    private func abortStartup() async {
        stopMic()
        let analyzer = lock.withLock { () -> SpeechAnalyzer? in
            let a = self.analyzer
            self.analyzer = nil
            return a
        }
        if let analyzer { await analyzer.cancelAndFinishNow() }
        teardown()
    }

    private func begin(locale: Locale) async throws {
        let wanted = await SpeechTranscriber.supportedLocale(equivalentTo: locale) ?? locale
        if stopped { throw CancellationError() }
        let transcriber = SpeechTranscriber(
            locale: wanted, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            if stopped { throw CancellationError() }
            let textCallback = lock.withLock { _onText }
            DispatchQueue.main.async { textCallback?(L("Downloading the speech model once…", "首次使用，正在下载语音模型…")) }
            try await install.downloadAndInstall()
            if stopped { throw CancellationError() }
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw ToolError("No speech model for \(wanted.identifier).")
        }
        if stopped { throw CancellationError() }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        lock.withLock {
            self.input = continuation
            self.analyzer = analyzer
        }
        try await analyzer.start(inputSequence: stream)
        if stopped { throw CancellationError() }

        let resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self, !self.stopped else { return }
                    let words = String(result.text.characters)
                    let isFinal = result.isFinal
                    let (segmentCallback, textCallback) = self.lock.withLock { () -> (((String) -> Void)?, ((String) -> Void)?) in
                        let seg = self._onSegment
                        if isFinal {
                            // Streaming: the settled words go out below, not into the pile.
                            if seg == nil { self.settled += words }
                            self.volatile = ""
                        } else {
                            self.volatile = words
                        }
                        return (seg, self._onText)
                    }
                    let now = self.text
                    DispatchQueue.main.async {
                        if let segmentCallback, isFinal, !words.isEmpty { segmentCallback(words) }
                        textCallback?(now)
                    }
                }
            } catch is CancellationError {
            } catch {
                guard let self, !self.stopped else { return }
                let errorCallback = self.lock.withLock { self._onError }
                DispatchQueue.main.async { errorCallback?(error.localizedDescription) }
            }
        }
        lock.withLock { results = resultsTask }

        if stopped { throw CancellationError() }
        // The plain mic: no voice processing, which is slow to open and
        // stalls on some devices; the model's voice is stopped meanwhile.
        let mic = engine.inputNode
        let micFormat = mic.outputFormat(forBus: 0)
        guard micFormat.sampleRate > 0, micFormat.channelCount > 0 else { throw ToolError("No microphone input.") }
        let conv = AVAudioConverter(from: micFormat, to: format)
        lock.withLock { converter = conv }
        mic.installTap(onBus: 0, bufferSize: 2048, format: micFormat) { [weak self] buffer, _ in
            self?.feed(buffer, as: format)
        }
        lock.withLock { micOpened = true }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stopMic()
            throw error
        }
        if stopped {
            stopMic()
            throw CancellationError()
        }
    }

    private func feed(_ buffer: AVAudioPCMBuffer, as format: AVAudioFormat) {
        let (input, converter) = lock.withLock { (self.input, self.converter) }
        guard let input, let converter else { return }
        let ratio = format.sampleRate / buffer.format.sampleRate
        guard
            let out = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64)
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
        guard error == nil, out.frameLength > 0 else { return }
        input.yield(AnalyzerInput(buffer: out))
    }

    /// Closes the mic, lets the last words settle, and hands back the text.
    func finish(_ done: @escaping (String) -> Void) {
        guard running else { return done("") }
        let (startTask, analyzer, results) = lock.withLock { (self.startTask, self.analyzer, self.results) }
        startTask?.cancel()
        stopMic()
        Task {
            try? await analyzer?.finalizeAndFinishThroughEndOfInput()
            // The last results arrive shortly after; don't wait forever.
            _ = await withTaskGroup(of: Void.self) { group in
                group.addTask { await results?.value }
                group.addTask { try? await Task.sleep(for: .seconds(1.5)) }
                await group.next()
                group.cancelAll()
            }
            let text = self.text
            self.teardown()
            DispatchQueue.main.async { done(text) }
        }
    }

    /// Closes the mic and drops what was said.
    func cancel() {
        let (wasRunning, startTask, analyzer) = lock.withLock { () -> (Bool, Task<Void, Never>?, SpeechAnalyzer?) in
            guard _running else { return (false, nil, nil) }
            _running = false
            let st = self.startTask
            let a = self.analyzer
            self.analyzer = nil
            return (true, st, a)
        }
        guard wasRunning else { return }
        startTask?.cancel()
        stopMic()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        teardown()
    }

    private func stopMic() {
        let (shouldClose, cont) = lock.withLock { () -> (Bool, AsyncStream<AnalyzerInput>.Continuation?) in
            let close = micOpened
            micOpened = false
            let c = input
            input = nil
            return (close, c)
        }
        if shouldClose {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        cont?.finish()
    }

    private func teardown() {
        let (st, res) = lock.withLock { () -> (Task<Void, Never>?, Task<Void, Never>?) in
            let s = startTask
            let r = results
            startTask = nil
            results = nil
            analyzer = nil
            input = nil
            converter = nil
            _onText = nil
            _onSegment = nil
            _onError = nil
            _running = false
            return (s, r)
        }
        st?.cancel()
        res?.cancel()
    }
}
