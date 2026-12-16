import AVFoundation
import Foundation
import Speech

/// Click-to-talk dictation for the capsule, on the Mac's own speech model:
/// the words appear in the field as they are said, and a second click sends
/// them as a typed request. The mic is open only between the two clicks.
@available(macOS 26, *)
final class Dictation: @unchecked Sendable {
    /// The words so far: what is settled plus the guess still changing.
    var onText: ((String) -> Void)?
    var onSegment: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var results: Task<Void, Never>?
    private var converter: AVAudioConverter?
    private var settled = ""
    private var volatile = ""
    private let lock = NSLock()
    private(set) var running = false

    var text: String {
        lock.withLock { (settled + volatile).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Opens the mic and starts transcribing. `ready` is called on the main
    /// queue once it is listening (or with an error).
    func start(locale: Locale, ready: @escaping (Error?) -> Void) {
        guard !running else { return }
        running = true
        settled = ""
        volatile = ""
        Task {
            do {
                try await self.begin(locale: locale)
                DispatchQueue.main.async { ready(nil) }
            } catch {
                self.teardown()
                DispatchQueue.main.async { ready(error) }
            }
        }
    }

    private func begin(locale: Locale) async throws {
        let wanted = await SpeechTranscriber.supportedLocale(equivalentTo: locale) ?? locale
        let transcriber = SpeechTranscriber(
            locale: wanted, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            DispatchQueue.main.async { self.onText?(L("Downloading the speech model once…", "首次使用，正在下载语音模型…")) }
            try await install.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw ToolError("No speech model for \(wanted.identifier).")
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = continuation
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        try await analyzer.start(inputSequence: stream)

        results = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let words = String(result.text.characters)
                    let streaming = self.onSegment != nil
                    let isFinal = result.isFinal
                    self.lock.withLock {
                        if isFinal {
                            // Streaming: the settled words go out below, not into the pile.
                            if !streaming { self.settled += words }
                            self.volatile = ""
                        } else {
                            self.volatile = words
                        }
                    }
                    let now = self.text
                    DispatchQueue.main.async {
                        if streaming, isFinal, !words.isEmpty { self.onSegment?(words) }
                        self.onText?(now)
                    }
                }
            } catch is CancellationError {
            } catch {
                DispatchQueue.main.async { self?.onError?(error.localizedDescription) }
            }
        }

        // The plain mic: no voice processing, which is slow to open and
        // stalls on some devices; the model's voice is stopped meanwhile.
        let mic = engine.inputNode
        let micFormat = mic.outputFormat(forBus: 0)
        guard micFormat.sampleRate > 0, micFormat.channelCount > 0 else { throw ToolError("No microphone input.") }
        converter = AVAudioConverter(from: micFormat, to: format)
        mic.installTap(onBus: 0, bufferSize: 2048, format: micFormat) { [weak self] buffer, _ in
            self?.feed(buffer, as: format)
        }
        engine.prepare()
        try engine.start()
    }

    private func feed(_ buffer: AVAudioPCMBuffer, as format: AVAudioFormat) {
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
        stopMic()
        let analyzer = self.analyzer
        let results = self.results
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
        guard running else { return }
        stopMic()
        let analyzer = self.analyzer
        Task { await analyzer?.cancelAndFinishNow() }
        teardown()
    }

    private func stopMic() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        input?.finish()
    }

    private func teardown() {
        results?.cancel()
        results = nil
        analyzer = nil
        input = nil
        converter = nil
        running = false
    }
}
