import AVFoundation
import ObjCCatch
import Foundation

/// Mic in and voice out on one engine with Apple's voice processing on, so
/// the model does not hear itself through the speakers and cut itself off.
/// Mic audio leaves as little-endian 16-bit mono PCM at the model's rate;
/// the model's PCM is played as it streams in and dropped on barge-in.
final class AudioIO {
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let playFormat: AVAudioFormat
    private let micFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private let onChunk: (Data) -> Void
    private(set) var running = false
    var muted = false
    /// Without echo cancellation the mic would hear the model's own voice
    /// and cut it off: then it is half-duplex, deaf while the model speaks.
    private var echoCancelled = true
    private var queued = 0
    private var quietUntil = Date.distantPast
    private let counter = NSLock()

    init(inputRate: Double, outputRate: Double, onChunk: @escaping (Data) -> Void) {
        playFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputRate, channels: 1, interleaved: false)!
        micFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: inputRate, channels: 1, interleaved: true)!
        self.onChunk = onChunk
    }

    static func requestAccess(_ done: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: done(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
        default: done(false)
        }
    }

    func start() throws {
        guard !running else { return }
        // The mic on its own engine, with Apple's voice processing (noise and
        // echo suppression) when the device allows it. Tying it to the output
        // fails on many setups (HDMI monitors, AirPods), so the voice gets an
        // engine of its own and the mic rests while the model speaks.
        echoCancelled = false
        do {
            try startMic(voiceProcessing: true)
        } catch {
            warn("voice processing unavailable (\(error.localizedDescription)); using the plain microphone")
            try restartMic(voiceProcessing: false)
        }
        startSpeaker()
        running = true
        startedAt = Date()
        watchMic()
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] _ in self?.devicesChanged() }
    }

    private var observer: NSObjectProtocol?
    private var startedAt = Date.distantPast
    private var buffers = 0
    private var voiceProcessing = true

    /// A mic that starts but delivers nothing is restarted plain.
    private func watchMic() {
        let seen = buffers
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.running else { return }
            if self.buffers == seen {
                warn("microphone silent; restarting it")
                try? self.restartMic(voiceProcessing: !self.voiceProcessing)
                self.startedAt = Date()
            }
        }
    }

    private func restartMic(voiceProcessing: Bool) throws {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine = AVAudioEngine()
        var last: Error?
        for delay in [0.3, 0.8, 1.5] {
            usleep(useconds_t(delay * 1_000_000))
            do {
                try startMic(voiceProcessing: voiceProcessing)
                return
            } catch {
                last = error
                engine = AVAudioEngine()
            }
        }
        throw last ?? ToolError("Could not start the microphone.")
    }

    /// Headphones connected, the default device changed: start over on the new ones.
    private func devicesChanged() {
        // Our own engines starting announce a change too; only later ones count.
        guard running, Date().timeIntervalSince(startedAt) > 2 else { return }
        warn("audio devices changed; reconnecting")
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.engine = AVAudioEngine()
            do { try self.start() } catch { warn("microphone after the device change: \(error)") }
        }
    }

    private func startMic(voiceProcessing: Bool) throws {
        let input = engine.inputNode
        if voiceProcessing {
            // After a device change this can raise an Objective-C exception,
            // which would take the whole app down: caught, it is an error, and
            // the caller falls back to the plain microphone.
            var thrown: Error?
            var caught: NSError?
            let ok = OSDCatch({
                do { try input.setVoiceProcessingEnabled(true) } catch { thrown = error }
            }, &caught)
            if let thrown { throw thrown }
            if !ok { throw caught ?? ToolError("Voice processing failed.") }
        }
        self.voiceProcessing = voiceProcessing
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw ToolError("No microphone input.") }
        // Voice processing reports several channels; the first is the voice.
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inFormat.sampleRate, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: mono, to: micFormat) else {
            throw ToolError("Could not set up the microphone.")
        }
        self.converter = converter
        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
            guard let self else { return }
            self.buffers += 1
            guard let first = buffer.floatChannelData?[0],
                let one = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength)
            else { return }
            one.frameLength = buffer.frameLength
            one.floatChannelData![0].update(from: first, count: Int(buffer.frameLength))
            self.convert(one)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            if voiceProcessing { _ = OSDCatch({ try? input.setVoiceProcessingEnabled(false) }, nil) }
            throw error
        }
    }

    /// The voice on its own engine; if the output device isn't ready, the
    /// next thing said tries again.
    private var speaker: AVAudioEngine?

    @discardableResult
    private func startSpeaker() -> Bool {
        if let speaker, speaker.isRunning { return true }
        let out = AVAudioEngine()
        let node = AVAudioPlayerNode()
        out.attach(node)
        out.connect(node, to: out.mainMixerNode, format: playFormat)
        do {
            out.prepare()
            try out.start()
        } catch {
            warn("speaker unavailable for now: \(error.localizedDescription)")
            return false
        }
        node.play()
        speaker = out
        player = node
        return true
    }

    private func convert(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        if !echoCancelled {
            counter.lock()
            let speaking = queued > 0 || Date() < quietUntil
            counter.unlock()
            if speaking { return }
        }
        let ratio = micFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: micFormat, frameCapacity: capacity) else { return }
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
        onChunk(Data(bytes: samples[0], count: Int(out.frameLength) * 2))
    }

    func play(_ pcm16: Data) {
        guard running, !muted, pcm16.count >= 2 else { return }
        if !startSpeaker() { return }
        let frames = pcm16.count / 2
        guard let buffer = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: AVAudioFrameCount(frames)) else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        let out = buffer.floatChannelData![0]
        pcm16.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<frames { out[i] = Float(Int16(littleEndian: samples[i])) / 32768 }
        }
        counter.lock()
        queued += 1
        counter.unlock()
        player.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.counter.lock()
            self.queued = max(0, self.queued - 1)
            if self.queued == 0 { self.quietUntil = Date().addingTimeInterval(0.4) }
            self.counter.unlock()
        }
        if !player.isPlaying { player.play() }
    }

    /// Drops whatever voice is queued (the person talked over it).
    func flush() {
        guard running else { return }
        player.stop()
        counter.lock()
        queued = 0
        counter.unlock()
        player.play()
    }

    func stop() {
        guard running else { return }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        speaker?.stop()
        speaker = nil
        running = false
    }
}
