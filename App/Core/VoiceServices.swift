import AVFoundation
import Foundation
import Speech
import SwiftUI

/// On-device dictation for the composer (Speech framework). The
/// transcript streams into `transcript`; the composer appends it to
/// the draft. Cloud STT (`POST /api/voice/stt`) is not used for
/// dictation in this version — the server default is the on-device
/// recogniser anyway.
@MainActor
final class SpeechDictation: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var transcript = ""
    @Published var errorMessage: String?

    private let recognizer = SFSpeechRecognizer(
        locale: Locale(identifier: "zh-CN")
    ) ?? SFSpeechRecognizer()
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func toggle() {
        if isRecording {
            stop()
        } else {
            Task { await start() }
        }
    }

    func start() async {
        errorMessage = nil
        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            errorMessage = "未获得语音识别权限，请在系统设置中允许。"
            return
        }
        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            errorMessage = "未获得麦克风权限，请在系统设置中允许。"
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "当前设备语音识别不可用。"
            return
        }

        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(
                .playAndRecord, mode: .measurement, options: .duckOthers
            )
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorMessage = "无法启动录音：\(error.localizedDescription)"
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request
        transcript = ""

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            errorMessage = "无法启动录音：\(error.localizedDescription)"
            return
        }

        isRecording = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.stop()
                    }
                }
                if error != nil, self.isRecording {
                    self.stop()
                }
            }
        }
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Reply read-aloud via `POST /api/voice/tts`. When the server leaves
/// speech to the client (`tts: "browser"`), the built-in keyless
/// `edge` preset is borrowed, as the web dashboard does.
@MainActor
final class TTSPlayer: ObservableObject {
    @Published private(set) var isSpeaking = false
    @Published private(set) var speakingMessageId: String?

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
                guard !Task.isCancelled, !audio.isEmpty else {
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
