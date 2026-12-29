import AVFoundation
import Foundation

/// PCM helpers: the phone sends PCM16LE mono 16 kHz and plays the
/// model's PCM16LE mono 24 kHz.
enum CallPCM {
    static let inputRate: Double = 16_000
    static let outputRate: Double = 24_000
    /// 40 ms at 16 kHz.
    static let frameSamples = 640

    static let inputFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: inputRate,
        channels: 1, interleaved: true)!
    static let playbackFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: outputRate,
        channels: 1, interleaved: false)!

    static func data(_ samples: ArraySlice<Int16>) -> Data {
        var out = Data(capacity: samples.count * 2)
        for sample in samples {
            let value = UInt16(bitPattern: sample.littleEndian)
            out.append(UInt8(value & 0xFF))
            out.append(UInt8(value >> 8))
        }
        return out
    }

    static func samples(_ data: Data) -> [Int16] {
        var out = [Int16](repeating: 0, count: data.count / 2)
        data.withUnsafeBytes { raw in
            for index in out.indices {
                let low = UInt16(raw[index * 2])
                let high = UInt16(raw[index * 2 + 1])
                out[index] = Int16(bitPattern: low | high << 8)
            }
        }
        return out
    }

    static func playbackBuffer(_ data: Data) -> AVAudioPCMBuffer? {
        let samples = samples(data)
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: playbackFormat,
                  frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0]
        else {
            return nil
        }
        for (index, sample) in samples.enumerated() {
            channel[index] = Float(sample) / 32_768
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }

    /// RMS loudness, 0…1 of full scale.
    static func rms(_ samples: [Int16]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples {
            let value = Float(sample) / 32_768
            sum += value * value
        }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// Display loudness 0…1 (−50 dBFS … 0 dBFS).
    static func level(rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        return min(1, max(0, (20 * log10(rms) + 50) / 50))
    }

    static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?[0],
              buffer.frameLength > 0
        else {
            return 0
        }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) {
            sum += channel[index] * channel[index]
        }
        return level(rms: (sum / Float(buffer.frameLength)).squareRoot())
    }
}

/// Cuts a sample stream into fixed 40 ms frames.
struct PCMFramer {
    private var pending: [Int16] = []

    mutating func push(_ samples: [Int16]) -> [[Int16]] {
        pending.append(contentsOf: samples)
        var frames: [[Int16]] = []
        var start = 0
        while pending.count - start >= CallPCM.frameSamples {
            frames.append(Array(pending[start..<start + CallPCM.frameSamples]))
            start += CallPCM.frameSamples
        }
        pending.removeFirst(start)
        return frames
    }

    mutating func reset() { pending.removeAll() }
}

/// Microphone (any rate/channels) → PCM16 mono 16 kHz, streaming.
final class PCMResampler {
    private let source: AVAudioFormat
    private let converter: AVAudioConverter

    init?(from source: AVAudioFormat) {
        guard let converter = AVAudioConverter(
            from: source, to: CallPCM.inputFormat)
        else {
            return nil
        }
        if source.channelCount > 1 {
            converter.channelMap = [0]
        }
        self.source = source
        self.converter = converter
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        let ratio = CallPCM.inputRate / source.sampleRate
        let capacity = AVAudioFrameCount(
            (Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(
            pcmFormat: CallPCM.inputFormat, frameCapacity: capacity)
        else {
            return []
        }
        var supplied = false
        let input = buffer
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return input
        }
        guard status != .error, let channel = output.int16ChannelData?[0]
        else {
            return []
        }
        return Array(UnsafeBufferPointer(
            start: channel, count: Int(output.frameLength)))
    }
}

/// Uplink noise gate: quiet frames become silence before they reach
/// the model, so side talk and room noise do not start turns.
/// One frame in, one frame out — the model's timing stays intact.
struct MicGate {
    var openRMS: Float
    private var isOpen = false
    private var hold = 0
    private var streak = 0
    private var pending: [[Int16]] = []

    private static let prerollFrames = 3
    private static let holdFrames = 8
    private static let attackFrames = 2

    init(sensitivity: CallSensitivity) {
        openRMS = sensitivity.gateOpenRMS
    }

    mutating func reset() {
        isOpen = false
        hold = 0
        streak = 0
        pending.removeAll()
    }

    /// The frame to send now (delayed by the preroll look-ahead).
    mutating func push(_ frame: [Int16]) -> [Int16] {
        let rms = CallPCM.rms(frame)
        let closeRMS = openRMS * 0.6
        if isOpen {
            if rms >= closeRMS {
                hold = Self.holdFrames
            } else if hold > 0 {
                hold -= 1
            } else {
                isOpen = false
                streak = 0
            }
        } else if rms >= openRMS {
            streak += 1
            if streak >= Self.attackFrames {
                isOpen = true
                hold = Self.holdFrames
                streak = 0
            }
        } else {
            streak = 0
        }
        pending.append(frame)
        guard pending.count > Self.prerollFrames else {
            return [Int16](repeating: 0, count: frame.count)
        }
        let delayed = pending.removeFirst()
        return isOpen
            ? delayed
            : [Int16](repeating: 0, count: delayed.count)
    }
}

/// Where the model's voice comes out.
struct CallRouteInfo: Equatable, Sendable {
    var label: String
    /// A headset/car took over; the speaker toggle no longer applies.
    var isExternal: Bool

    static func current(
        _ session: AVAudioSession = .sharedInstance()
    ) -> CallRouteInfo? {
        guard let output = session.currentRoute.outputs.first else {
            return nil
        }
        switch output.portType {
        case .builtInSpeaker:
            return CallRouteInfo(label: "扬声器", isExternal: false)
        case .builtInReceiver:
            return CallRouteInfo(label: "听筒", isExternal: false)
        case .headphones, .headsetMic:
            return CallRouteInfo(label: "耳机", isExternal: true)
        case .bluetoothHFP, .bluetoothA2DP, .bluetoothLE:
            return CallRouteInfo(
                label: output.portName.isEmpty ? "蓝牙" : output.portName,
                isExternal: true)
        case .carAudio:
            return CallRouteInfo(
                label: output.portName.isEmpty ? "车载" : output.portName,
                isExternal: true)
        case .airPlay:
            return CallRouteInfo(label: "AirPlay", isExternal: true)
        default:
            return CallRouteInfo(
                label: output.portName.isEmpty ? "其它" : output.portName,
                isExternal: true)
        }
    }

    static func hasExternalOutput(
        _ session: AVAudioSession = .sharedInstance()
    ) -> Bool {
        let external: Set<AVAudioSession.Port> = [
            .headphones, .headsetMic, .bluetoothHFP, .bluetoothA2DP,
            .bluetoothLE, .carAudio, .usbAudio,
        ]
        return session.currentRoute.outputs.contains {
            external.contains($0.portType)
        } || (session.availableInputs ?? []).contains {
            external.contains($0.portType)
        }
    }
}

/// The call's audio: microphone → 40 ms PCM16 16 kHz frames (gated,
/// zeros while muted), and the model's 24 kHz voice → speaker.
/// Voice processing removes the speaker's echo; the session mixes
/// with other apps (no CallKit) so a game keeps its sound.
/// Callbacks arrive off the main thread.
final class CallAudioEngine {
    struct Handlers {
        var frame: (Data, Float) -> Void
        var botLevel: (Float) -> Void
        /// True while another app (a phone call, Siri) holds audio.
        var interrupted: (Bool) -> Void
        var route: (CallRouteInfo?) -> Void
    }

    enum Failure: Error { case microphone }

    private let handlers: Handlers
    private let queue = DispatchQueue(
        label: "octopnative.call-audio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let synthesizer = AVSpeechSynthesizer()
    private let lock = NSLock()
    private var muted = false
    private var speaker: Bool
    private var running = false
    private var framer = PCMFramer()
    private var gate: MicGate
    private var resampler: PCMResampler?
    private var observers: [NSObjectProtocol] = []
    /// Zeros go up while interrupted so the model keeps its timing.
    private var silenceTimer: DispatchSourceTimer?

    init(
        handlers: Handlers,
        speaker: Bool = true,
        sensitivity: CallSensitivity = .medium
    ) {
        self.handlers = handlers
        self.speaker = speaker
        gate = MicGate(sensitivity: sensitivity)
    }

    func start() throws {
        try queue.sync {
            try configureSession()
            engine.attach(player)
            do {
                try engine.inputNode.setVoiceProcessingEnabled(true)
                // AGC turns side talk up to the holder's level.
                engine.inputNode.isVoiceProcessingAGCEnabled = false
                engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                    AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                        enableAdvancedDucking: false, duckingLevel: .min)
            } catch {
                // Simulator / some routes refuse voice processing;
                // the call still works, with echo.
            }
            try startEngine()
            running = true
            handlers.route(CallRouteInfo.current())
        }
        observe()
    }

    func stop() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        synthesizer.stopSpeaking(at: .immediate)
        queue.sync {
            guard running else { return }
            running = false
            silenceTimer?.cancel()
            silenceTimer = nil
            player.stop()
            engine.inputNode.removeTap(onBus: 0)
            player.removeTap(onBus: 0)
            engine.stop()
        }
        DispatchQueue.global().async {
            try? AVAudioSession.sharedInstance().setActive(
                false, options: .notifyOthersOnDeactivation)
        }
    }

    func setMuted(_ value: Bool) {
        lock.lock()
        muted = value
        gate.reset()
        lock.unlock()
    }

    /// Speaker or earpiece; headphones/Bluetooth win either way.
    func setSpeaker(_ on: Bool) {
        queue.async { [self] in
            guard speaker != on else { return }
            speaker = on
            guard running else { return }
            fade(to: 0, over: 0.06)
            try? configureSession()
            fade(to: 1, over: 0.12)
            handlers.route(CallRouteInfo.current())
        }
    }

    /// One downlink chunk (PCM16LE 24 kHz), queued in order.
    func play(_ pcm: Data) {
        guard let buffer = CallPCM.playbackBuffer(pcm) else { return }
        queue.async { [self] in
            guard running, engine.isRunning else { return }
            player.scheduleBuffer(buffer)
            if !player.isPlaying {
                player.play()
            }
        }
    }

    /// Drop everything queued (the user cut in), short fade, no click.
    func flush() {
        synthesizer.stopSpeaking(at: .immediate)
        queue.async { [self] in
            guard running else { return }
            if player.isPlaying {
                fade(to: 0, over: 0.03)
            }
            player.stop()
            if engine.isRunning {
                player.play()
            }
            engine.mainMixerNode.outputVolume = 1
            handlers.botLevel(0)
        }
    }

    /// Saver mode: the system voice reads a sentence of the reply.
    func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// Back in foreground after an interruption we could not retake.
    func resumeIfNeeded() {
        queue.async { [self] in
            guard running, !engine.isRunning || silenceTimer != nil
            else {
                return
            }
            restartOnQueue()
        }
    }

    // MARK: - Engine

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = [
            .mixWithOthers, .allowBluetoothHFP,
        ]
        if speaker {
            options.insert(.defaultToSpeaker)
        }
        // voiceChat keeps echo cancellation in both routes.
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
        try? session.setPreferredSampleRate(48_000)
        try? session.setPreferredIOBufferDuration(0.02)
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)
        try? session.overrideOutputAudioPort(
            speaker && !CallRouteInfo.hasExternalOutput(session)
                ? .speaker : .none)
    }

    private func startEngine() throws {
        engine.connect(
            player, to: engine.mainMixerNode, format: CallPCM.playbackFormat)
        player.removeTap(onBus: 0)
        let botLevel = handlers.botLevel
        player.installTap(
            onBus: 0, bufferSize: 1024, format: CallPCM.playbackFormat
        ) { buffer, _ in
            botLevel(CallPCM.level(buffer))
        }
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let resampler = PCMResampler(from: format)
        else {
            throw Failure.microphone
        }
        self.resampler = resampler
        lock.lock()
        framer.reset()
        gate.reset()
        lock.unlock()
        input.installTap(onBus: 0, bufferSize: 1024, format: format) {
            [weak self] buffer, _ in
            self?.captured(buffer)
        }
        engine.prepare()
        try engine.start()
        player.play()
    }

    private func captured(_ buffer: AVAudioPCMBuffer) {
        guard let resampler else { return }
        let samples = resampler.convert(buffer)
        lock.lock()
        let frames = framer.push(samples)
        let isMuted = muted
        var gated: [[Int16]] = []
        for frame in frames {
            gated.append(gate.push(frame))
        }
        lock.unlock()
        for frame in gated {
            if isMuted {
                handlers.frame(Data(count: frame.count * 2), 0)
            } else {
                handlers.frame(
                    CallPCM.data(frame[...]),
                    CallPCM.level(rms: CallPCM.rms(frame)))
            }
        }
    }

    private func fade(to target: Float, over seconds: TimeInterval) {
        guard engine.isRunning else {
            engine.mainMixerNode.outputVolume = target
            return
        }
        let mixer = engine.mainMixerNode
        let start = mixer.outputVolume
        let steps = 6
        for step in 1...steps {
            mixer.outputVolume =
                start + (target - start) * Float(step) / Float(steps)
            usleep(useconds_t(seconds / Double(steps) * 1_000_000))
        }
    }

    private func restart() {
        queue.async { [self] in
            guard running else { return }
            restartOnQueue()
        }
    }

    private func restartOnQueue() {
        engine.stop()
        do {
            try configureSession()
            if engine.inputNode.isVoiceProcessingEnabled {
                engine.inputNode.isVoiceProcessingAGCEnabled = false
            }
            engine.mainMixerNode.outputVolume = 0
            try startEngine()
            fade(to: 1, over: 0.12)
            stopSilence()
            handlers.interrupted(false)
        } catch {
            startSilence()
            handlers.interrupted(true)
        }
        handlers.route(CallRouteInfo.current())
    }

    private func startSilence() {
        guard silenceTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let frame = Data(count: CallPCM.frameSamples * 2)
        let handler = handlers.frame
        timer.schedule(
            deadline: .now(), repeating: .milliseconds(40),
            leeway: .milliseconds(5))
        timer.setEventHandler { handler(frame, 0) }
        silenceTimer = timer
        timer.resume()
    }

    private func stopSilence() {
        silenceTimer?.cancel()
        silenceTimer = nil
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil, queue: nil
        ) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey]
                      as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw)
            else {
                return
            }
            if type == .began {
                self.queue.async {
                    guard self.running else { return }
                    self.player.stop()
                    self.startSilence()
                }
                self.handlers.botLevel(0)
                self.handlers.interrupted(true)
            } else {
                // Resume even without .shouldResume: call is live.
                self.restart()
            }
        })
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: nil
        ) { [weak self] _ in
            self?.restart()
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            self?.restart()
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: nil
        ) { [weak self] note in
            guard let self else { return }
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey]
                as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            self.queue.async {
                guard self.running else { return }
                if reason == .oldDeviceUnavailable
                    || reason == .newDeviceAvailable {
                    try? AVAudioSession.sharedInstance()
                        .overrideOutputAudioPort(
                            self.speaker
                                && !CallRouteInfo.hasExternalOutput()
                                ? .speaker : .none)
                }
                if !self.engine.isRunning {
                    self.restartOnQueue()
                }
                self.handlers.route(CallRouteInfo.current())
            }
        })
    }
}
