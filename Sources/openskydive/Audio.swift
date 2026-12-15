import AVFoundation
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

    /// With echo cancellation when the audio devices allow it. Some setups
    /// (input and output on different devices, AirPods, virtual devices)
    /// refuse it; then the mic and the voice get an engine each, so a speaker
    /// that is briefly unavailable can't take the mic down with it.
    private var speaker: AVAudioEngine?

    func start() throws {
        guard !running else { return }
        do {
            try start(voiceProcessing: true)
        } catch {
            warn("echo cancellation unavailable (\(error.localizedDescription)); using the plain microphone")
            engine.stop()
            engine = AVAudioEngine()
            player = AVAudioPlayerNode()
            echoCancelled = false
            usleep(300_000)
            try startMic()
            startSpeaker()
        }
        running = true
        startedAt = Date()
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] _ in self?.devicesChanged() }
    }

    private var observer: NSObjectProtocol?

    /// Headphones connected, the default device changed: start over on the new ones.
    private var startedAt = Date.distantPast

    private func devicesChanged() {
        // Our own engines starting announce a change too; only later ones count.
        guard running, Date().timeIntervalSince(startedAt) > 2 else { return }
        warn("audio devices changed; reconnecting")
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.engine = AVAudioEngine()
            self.player = AVAudioPlayerNode()
            self.speaker = nil
            self.echoCancelled = true
            do { try self.start() } catch { warn("microphone after the device change: \(error)") }
        }
    }

    private func startMic() throws {
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, let converter = AVAudioConverter(from: inFormat, to: micFormat) else {
            throw ToolError("Could not set up the microphone.")
        }
        self.converter = converter
        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
            self?.convert(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    /// The voice on its own engine; if the output device isn't ready, the
    /// next thing said tries again.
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

    private func start(voiceProcessing: Bool) throws {
        let input = engine.inputNode
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playFormat)

        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, let converter = AVAudioConverter(from: inFormat, to: micFormat) else {
            throw ToolError("Could not set up the microphone.")
        }
        self.converter = converter
        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
            self?.convert(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            if voiceProcessing { try? input.setVoiceProcessingEnabled(false) }
            throw error
        }
        player.play()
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
        if !echoCancelled, !startSpeaker() { return }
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
