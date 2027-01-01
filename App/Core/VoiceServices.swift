import AVFoundation
import Foundation
import Speech
import SwiftUI

/// Pure dictation decisions, unit-tested without audio hardware.
enum DictationLogic {
    enum Route: Equatable {
        case onDevice
        case cloud
        case disabled
    }

    /// Hybrid STT routing, mirroring the fork: `browser` (or an
    /// unconfigured/unknown server) uses the system recogniser, a
    /// named cloud provider uploads to `POST /api/voice/stt`, and
    /// `none`/`disabled` means the server turned STT off.
    nonisolated static func route(activeStt: String?) -> Route {
        let stt = (activeStt ?? "")
            .trimmingCharacters(in: .whitespaces).lowercased()
        switch stt {
        case "", "browser":
            return .onDevice
        case "none", "disabled":
            return .disabled
        default:
            return .cloud
        }
    }

    /// Join a confirmed segment with the next partial/final text.
    /// Long dictation rotates recogniser segments; the new segment
    /// often re-hears the tail of the old one, so the longest
    /// suffix/prefix overlap is dropped instead of duplicated.
    nonisolated static func mergeSegments(
        confirmed: String, next: String
    ) -> String {
        let next = next.trimmingCharacters(in: .whitespaces)
        if confirmed.isEmpty { return next }
        if next.isEmpty { return confirmed }
        if next.hasPrefix(confirmed) { return next }
        let confirmedChars = Array(confirmed)
        let nextChars = Array(next)
        var overlap = 0
        let maxOverlap = min(confirmedChars.count, nextChars.count)
        if maxOverlap >= 2 {
            for length in stride(from: maxOverlap, through: 2, by: -1) {
                if Array(confirmedChars.suffix(length))
                    == Array(nextChars.prefix(length)) {
                    overlap = length
                    break
                }
            }
        }
        let tail = String(nextChars.dropFirst(overlap))
        if tail.isEmpty { return confirmed }
        // Space only between two ASCII word characters; CJK joins
        // directly, matching how the recogniser punctuates.
        let last = confirmedChars.last
        let first = tail.first
        let needsSpace = last.map { $0.isASCII && ($0.isLetter || $0.isNumber) } == true
            && first.map { $0.isASCII && ($0.isLetter || $0.isNumber) } == true
        return confirmed + (needsSpace ? " " : "") + tail
    }

    /// Draft + dictated text, one separating space when needed.
    nonisolated static func joinDraft(base: String, spoken: String) -> String {
        if base.isEmpty || spoken.isEmpty { return base + spoken }
        if base.hasSuffix(" ") || base.hasSuffix("\n") {
            return base + spoken
        }
        return base + " " + spoken
    }
}

/// Composer dictation, hybrid like the fork (`useVoiceInput`):
/// server-configured cloud STT records and uploads to
/// `POST /api/voice/stt`; `browser`/unconfigured uses the system
/// recogniser with hotwords + punctuation + partial results.
/// Cloud failure falls back to recognising the same recording
/// on-device. Long on-device dictation rotates segments before
/// the ~1 minute recogniser limit and splices confirmed text;
/// silence ends the session with an explicit status. Errors are
/// always surfaced — never a silent stop.
@MainActor
final class SpeechDictation: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var isTranscribing = false
    /// A start is warming up: route fetch, permission prompts,
    /// engine spin-up. `installTap` raises an ObjC exception Swift
    /// cannot catch when a second start double-installs the input
    /// tap, so warm-up must be serialized — every entry point sets
    /// this flag synchronously before spawning the start task.
    @Published private(set) var isWarming = false
    @Published private(set) var transcript = ""
    /// Live status line: listening / cloud transcribing / silence
    /// auto-end / fallback notice. Nil when idle.
    @Published private(set) var statusText: String?
    /// Mic level 0...1 for the waveform feedback.
    @Published private(set) var level: Double = 0
    @Published private(set) var elapsed: TimeInterval = 0
    @Published var errorMessage: String?

    var isBusy: Bool { isRecording || isTranscribing || isWarming }

    private let recognizer = SFSpeechRecognizer(
        locale: Locale(identifier: "zh-CN")
    ) ?? SFSpeechRecognizer()
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var route: DictationLogic.Route = .onDevice
    private var hotwords: [String] = []
    /// A hold-to-talk requested a start that is still warming up
    /// (permission prompt, route fetch). The release callback runs
    /// through this flag, so lifting the finger during start-up
    /// aborts instead of recording to nobody.
    private var holdRequested = false
    private var confirmedText = ""
    private var segmentText = ""
    private var segmentStartedAt = Date()
    private var lastSpeechAt = Date()
    private var startedAt = Date()
    private var sessionActive = false
    private var tickTask: Task<Void, Never>?
    private var cachedActiveStt: String?
    private var cachedActiveServer: String?

    private static let segmentLimit: TimeInterval = 50
    private static let silenceLimit: TimeInterval = 4
    private static let noSpeechLimit: TimeInterval = 7

    func toggle(api: APIClient?, hotwords: [String]) {
        if isRecording {
            stop()
        } else if !isTranscribing, !isWarming {
            // A plain tap is not a hold: clear any stale hold flag so
            // the release checkpoints inside start() never abort it.
            holdRequested = false
            isWarming = true
            Task {
                await start(api: api, hotwords: hotwords)
                isWarming = false
            }
        }
    }

    /// Hold-to-talk entry (WeChat): dictation runs while the finger
    /// is down; `endHold()` on release finishes and transcribes.
    /// `isWarming` is set synchronously — the gesture action can fire
    /// again before an unstructured Task takes its first hop, and a
    /// second concurrent start would crash the tap install.
    func beginHold(api: APIClient?, hotwords: [String]) {
        guard !isBusy else { return }
        holdRequested = true
        isWarming = true
        Task {
            await start(api: api, hotwords: hotwords)
            isWarming = false
            // start() bailed (denied / disabled / failed): clear the
            // hold so the later release is a no-op.
            if !isRecording { holdRequested = false }
        }
    }

    /// Finger lifted: end the session. If start-up had not finished
    /// recording yet, the pending start is cancelled instead.
    func endHold() {
        holdRequested = false
        guard isRecording else { return }
        stop()
    }

    func start(api: APIClient?, hotwords: [String]) async {
        // Serialization lives at the entry points (toggle / beginHold
        // set isWarming synchronously); isWarming is deliberately not
        // checked here so the owner's own start is never refused.
        guard !isRecording, !isTranscribing else { return }
        errorMessage = nil
        statusText = nil
        transcript = ""
        confirmedText = ""
        segmentText = ""
        self.hotwords = hotwords.filter { !$0.isEmpty }

        // Route on the cached active provider first so the mic
        // starts immediately; refresh for the next tap (fork rule).
        let serverKey = api?.baseURL.absoluteString
        if cachedActiveServer != serverKey {
            cachedActiveStt = nil
            cachedActiveServer = serverKey
        }
        let isHold = holdRequested
        if let api {
            if cachedActiveStt == nil {
                // First use on this server: resolve synchronously so
                // this session routes correctly. One request — the
                // old code fired this fetch twice concurrently.
                if let active: ActiveVoice = try? await api.send(
                    method: "GET", path: "/api/voice/active") {
                    cachedActiveStt = active.stt
                    cachedActiveServer = serverKey
                }
            } else {
                // Known route: refresh in the background for next time.
                Task { [weak self] in
                    if let active: ActiveVoice = try? await api.send(
                        method: "GET", path: "/api/voice/active"
                    ) {
                        self?.cachedActiveStt = active.stt
                        self?.cachedActiveServer = serverKey
                    }
                }
            }
            // Released during the route fetch: nothing to record to.
            if isHold, !holdRequested { return }
        }
        route = DictationLogic.route(activeStt: cachedActiveStt)
        if route == .disabled {
            errorMessage = "服务器未启用语音识别（STT 已关闭），可在语音设置中开启。"
            return
        }
        guard await requestMicPermission() else { return }
        if isHold, !holdRequested { return }
        if route == .cloud, api != nil {
            await startCloud(api: api)
        } else {
            await startOnDevice(isHold: isHold)
        }
    }

    /// Finish and keep the transcript (cloud: upload + transcribe).
    func stop() {
        guard isRecording else { return }
        if route == .cloud {
            finishCloud()
        } else {
            sessionActive = false
            confirmedText = DictationLogic.mergeSegments(
                confirmed: confirmedText, next: segmentText)
            transcript = confirmedText
            teardownAudio()
            statusText = nil
        }
    }

    /// Discard the session; the composer restores its pre-dictation
    /// draft. Nothing is transcribed or uploaded.
    func cancel() {
        sessionActive = false
        transcript = ""
        confirmedText = ""
        segmentText = ""
        statusText = nil
        if route == .cloud {
            recorder?.stop()
            recorder = nil
            if let recordingURL {
                try? FileManager.default.removeItem(at: recordingURL)
            }
            recordingURL = nil
            isRecording = false
            deactivateSession()
        } else {
            teardownAudio()
        }
        stopTicking()
    }

    // MARK: - Permissions / session

    private func requestMicPermission() async -> Bool {
        let granted = await AVAudioApplication.requestRecordPermission()
        if !granted {
            errorMessage = "未获得麦克风权限，请在系统设置中允许后重试。"
        }
        return granted
    }

    private func activateSession() -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            return true
        } catch {
            errorMessage = "无法启动录音：\(error.localizedDescription)"
            return false
        }
    }

    private func deactivateSession() {
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - On-device (segmented)

    private func startOnDevice(isHold: Bool) async {
        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            errorMessage = "未获得语音识别权限，请在系统设置中允许后重试。"
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "当前设备语音识别不可用，请检查网络或稍后再试。"
            return
        }
        // Released while the speech-permission prompt was up: the
        // finger is gone, nothing to record to.
        if isHold, !holdRequested { return }
        guard activateSession() else { return }

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        // A 0 Hz format means no input route; installing a tap with
        // it raises an ObjC exception Swift cannot catch — the one
        // crash this whole flow cannot recover from. Bail instead.
        guard format.sampleRate > 0 else {
            errorMessage = "无法访问麦克风，请检查设备后重试。"
            return
        }
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) {
            [weak self] buffer, _ in
            Task { @MainActor in
                guard let self, self.sessionActive else { return }
                self.request?.append(buffer)
                self.level = Self.level(of: buffer)
            }
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            errorMessage = "无法启动录音：\(error.localizedDescription)"
            return
        }
        sessionActive = true
        isRecording = true
        startedAt = Date()
        lastSpeechAt = Date()
        statusText = "正在听写…"
        beginSegment()
        startTicking()
    }

    private func beginSegment() {
        guard let recognizer else { return }
        segmentText = ""
        segmentStartedAt = Date()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if !hotwords.isEmpty {
            request.contextualStrings = hotwords
        }
        self.request = request
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.sessionActive else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    if text != self.segmentText {
                        self.segmentText = text
                        self.lastSpeechAt = Date()
                        self.transcript = DictationLogic.mergeSegments(
                            confirmed: self.confirmedText, next: text)
                    }
                    if result.isFinal {
                        self.rotateSegment()
                    }
                }
                if error != nil {
                    self.handleSegmentError()
                }
            }
        }
    }

    /// Segment ended (final result or ~1 min limit): confirm its
    /// text and immediately continue in a fresh segment so long
    /// dictation never loses or repeats words.
    private func rotateSegment() {
        guard sessionActive else { return }
        confirmedText = DictationLogic.mergeSegments(
            confirmed: confirmedText, next: segmentText)
        transcript = confirmedText
        task?.cancel()
        request?.endAudio()
        beginSegment()
    }

    private func handleSegmentError() {
        guard sessionActive else { return }
        let heard = !confirmedText.isEmpty || !segmentText.isEmpty
        if heard {
            // Recogniser gave up after speech (silence/timeout):
            // keep the text, say so, end cleanly.
            confirmedText = DictationLogic.mergeSegments(
                confirmed: confirmedText, next: segmentText)
            transcript = confirmedText
            sessionActive = false
            teardownAudio()
            statusText = "静默已自动结束，文字已保留"
        } else if Date().timeIntervalSince(startedAt) > Self.noSpeechLimit {
            sessionActive = false
            teardownAudio()
            statusText = nil
            errorMessage = "没听到语音，请靠近麦克风再试一次。"
        } else {
            rotateSegment()
        }
    }

    private func teardownAudio() {
        isRecording = false
        level = 0
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        stopTicking()
        deactivateSession()
    }

    // MARK: - Cloud STT

    private func startCloud(api: APIClient?) async {
        guard activateSession() else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-" + UUID().uuidString + ".m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.record() else {
                errorMessage = "无法启动录音，请稍后再试。"
                return
            }
            self.recorder = recorder
            recordingURL = url
            cloudAPI = api
            sessionActive = true
            isRecording = true
            startedAt = Date()
            lastSpeechAt = Date()
            statusText = "正在录音，结束时云端转写…"
            startTicking()
        } catch {
            errorMessage = "无法启动录音：\(error.localizedDescription)"
        }
    }

    private var cloudAPI: APIClient?
    private var fileTask: SFSpeechRecognitionTask?

    private func finishCloud() {
        isRecording = false
        sessionActive = false
        recorder?.stop()
        recorder = nil
        stopTicking()
        level = 0
        guard let url = recordingURL, let api = cloudAPI else {
            statusText = nil
            deactivateSession()
            return
        }
        recordingURL = nil
        isTranscribing = true
        statusText = "云端转写中…"
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isTranscribing = false
                self.deactivateSession()
                try? FileManager.default.removeItem(at: url)
            }
            struct TranscribeReply: Decodable { var text: String? }
            do {
                let data = try Data(contentsOf: url)
                guard data.count > 1024 else {
                    self.statusText = nil
                    self.errorMessage = "录音太短，没听到语音，请再试一次。"
                    return
                }
                // Fork contract: multipart `audio` + `language`;
                // no hotwords field is documented, so none is sent.
                let reply: TranscribeReply = try await api.uploadMultipart(
                    path: "/api/voice/stt",
                    fieldName: "audio",
                    filename: "dictation.m4a",
                    mimeType: "audio/mp4",
                    fileData: data,
                    extraFields: ["language": "zh-CN"]
                )
                let text = (reply.text ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    self.statusText = nil
                    self.errorMessage = "云端没识别到语音，请靠近麦克风再试一次。"
                } else {
                    self.transcript = text
                    self.statusText = nil
                }
            } catch {
                // Cloud failed: recognise the same recording
                // on-device instead of losing the utterance.
                self.statusText = "云端转写失败，改用端侧识别…"
                if let text = await self.recognizeFileOnDevice(url: url),
                   !text.isEmpty {
                    self.transcript = text
                    self.statusText = "已用端侧识别完成"
                } else {
                    self.statusText = nil
                    self.errorMessage =
                        "云端转写失败，端侧识别也未成功，请检查网络后重试。"
                }
            }
        }
    }

    private func recognizeFileOnDevice(url: URL) async -> String? {
        guard let recognizer, recognizer.isAvailable else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.addsPunctuation = true
        if !hotwords.isEmpty {
            request.contextualStrings = hotwords
        }
        return await withCheckedContinuation { continuation in
            var resumed = false
            self.fileTask = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal, !resumed {
                    resumed = true
                    continuation.resume(
                        returning: result.bestTranscription.formattedString)
                } else if error != nil, !resumed {
                    resumed = true
                    continuation.resume(returning: result?
                        .bestTranscription.formattedString)
                }
            }
        }
    }

    // MARK: - Level / elapsed / silence tick

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, !Task.isCancelled, self.isRecording
                else { return }
                self.elapsed = Date().timeIntervalSince(self.startedAt)
                if self.route == .cloud, let recorder = self.recorder {
                    recorder.updateMeters()
                    let power = recorder.averagePower(forChannel: 0)
                    self.level = Self.normalizedLevel(decibels: power)
                }
                guard self.route == .onDevice, self.sessionActive
                else { continue }
                let segmentAge = Date().timeIntervalSince(self.segmentStartedAt)
                if segmentAge >= Self.segmentLimit {
                    self.rotateSegment()
                    continue
                }
                let silence = Date().timeIntervalSince(self.lastSpeechAt)
                let heard = !self.confirmedText.isEmpty
                    || !self.segmentText.isEmpty
                if heard, silence >= Self.silenceLimit {
                    self.confirmedText = DictationLogic.mergeSegments(
                        confirmed: self.confirmedText, next: self.segmentText)
                    self.transcript = self.confirmedText
                    self.sessionActive = false
                    self.teardownAudio()
                    self.statusText = "静默已自动结束，文字已保留"
                } else if !heard,
                          Date().timeIntervalSince(self.startedAt)
                              >= Self.noSpeechLimit {
                    self.sessionActive = false
                    self.teardownAudio()
                    self.statusText = nil
                    self.errorMessage = "没听到语音，请靠近麦克风再试一次。"
                }
            }
        }
    }

    private func stopTicking() {
        tickTask?.cancel()
        tickTask = nil
        elapsed = 0
    }

    private nonisolated static func level(of buffer: AVAudioPCMBuffer) -> Double {
        guard let channel = buffer.floatChannelData?[0],
              buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        let count = Int(buffer.frameLength)
        for index in 0..<count {
            sum += channel[index] * channel[index]
        }
        let rms = sqrt(sum / Float(count))
        if rms <= 0.0001 { return 0 }
        let decibels = 20.0 * log10(Double(rms))
        return normalizedLevel(decibels: Float(decibels))
    }

    private nonisolated static func normalizedLevel(decibels: Float) -> Double {
        // -50 dB floor .. 0 dB ceiling, slightly lifted curve.
        let clamped = min(max(Double(decibels), -50.0), 0.0)
        return pow((clamped + 50.0) / 50.0, 1.5)
    }
}

/// Reply read-aloud via `POST /api/voice/tts`. When the server leaves
/// speech to the client (`tts: "browser"`), the built-in keyless
/// `edge` preset is borrowed, as the web dashboard does.
@MainActor
final class TTSPlayer: ObservableObject {
    @Published private(set) var isSpeaking = false
    @Published private(set) var speakingMessageId: String?
    /// Read-aloud failures surface here instead of a silent stop;
    /// the chat page forwards them to its error alert, same as
    /// dictation.
    @Published var errorMessage: String?

    private var player: AVAudioPlayer?
    private var playTask: Task<Void, Never>?

    private struct TTSBody: Encodable {
        var text: String
        var provider: String?
    }

    func toggle(api: APIClient, text: String, messageId: String) {
        if isSpeaking, speakingMessageId == messageId {
            stop()
            return
        }
        stop()
        let trimmed = String(
            text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8000)
        )
        guard !trimmed.isEmpty else { return }
        isSpeaking = true
        speakingMessageId = messageId
        playTask = Task { [weak self] in
            guard let self else { return }
            do {
                var provider: String?
                if let active: ActiveVoice = try? await api.send(
                    method: "GET", path: "/api/voice/active"
                ) {
                    let tts = active.tts.trimmingCharacters(in: .whitespaces)
                    if tts == "browser" {
                        provider = "edge"
                    } else if tts.isEmpty || tts == "none" || tts == "disabled" {
                        self.errorMessage =
                            "服务器未启用语音朗读（TTS 已关闭），可在语音设置中开启。"
                        self.stop()
                        return
                    }
                }
                let bodyData = try JSONEncoder().encode(
                    TTSBody(text: trimmed, provider: provider)
                )
                let audio = try await api.requestData(
                    method: "POST", path: "/api/voice/tts",
                    bodyData: bodyData, timeout: 120
                )
                guard !Task.isCancelled else {
                    self.stop()
                    return
                }
                guard !audio.isEmpty else {
                    self.errorMessage =
                        "语音朗读失败，服务器未返回音频，请稍后再试。"
                    self.stop()
                    return
                }
                let audioSession = AVAudioSession.sharedInstance()
                try audioSession.setCategory(.playback, mode: .spokenAudio)
                try audioSession.setActive(true)
                let player = try AVAudioPlayer(data: audio)
                self.player = player
                player.prepareToPlay()
                player.play()
                // Poll for natural finish; AVAudioPlayerDelegate would
                // need an NSObject shim for one callback.
                while !Task.isCancelled, player.isPlaying {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                if !Task.isCancelled {
                    self.stop()
                }
            } catch {
                // Route fetch aside, every failure here reached the
                // user's tap: name the cause instead of a silent stop.
                if !Task.isCancelled {
                    self.errorMessage =
                        "语音朗读失败：\(error.localizedDescription)"
                }
                self.stop()
            }
        }
    }

    func stop() {
        playTask?.cancel()
        playTask = nil
        player?.stop()
        player = nil
        isSpeaking = false
        speakingMessageId = nil
    }
}
