import AVFoundation
import Foundation
import SwiftUI

enum CallPhase: Equatable, Sendable {
    case connecting
    case live
    case reconnecting
    case ended
}

enum CallTalkState: Equatable, Sendable {
    case listening
    case userSpeaking
    case thinking
    case botSpeaking
}

struct CallCaption: Identifiable, Equatable, Sendable {
    var id: String
    var isUser: Bool
    var text: String
    var isFinal: Bool
}

enum CallTaskStatus: Equatable, Sendable {
    case running
    case confirm
    case done
    case failed
    case cancelled
}

struct CallTaskView: Identifiable, Equatable, Sendable {
    var id: Int
    var status: CallTaskStatus
    var title: String
    var step: String
    var summary: String

    var isActive: Bool { status == .running || status == .confirm }
}

/// One live voice call with the current expert.
///
/// The phone talks to the realtime model directly (user's DashScope
/// key); real work is handed back to this expert as an ordinary turn
/// of the current thread — official Octop logic, no dispatching to
/// other experts. Reconnects quietly after the model's idle close
/// (telling the new session what was said), loudly after a drop,
/// and stops at 60 minutes.
@MainActor
final class VoiceCallEngine: ObservableObject {
    static let maxCallSeconds = 60 * 60
    static let timeLimitWarningSeconds = 60
    private static let maxDrops = 3
    private static let dropWindow: TimeInterval = 60
    private static let captionLimit = 60

    @Published private(set) var phase: CallPhase = .connecting
    @Published private(set) var talkState: CallTalkState = .listening
    @Published private(set) var captions: [CallCaption] = []
    @Published private(set) var task: CallTaskView?
    @Published private(set) var elapsedSeconds = 0
    @Published private(set) var muted = false
    @Published private(set) var speakerOn: Bool
    @Published private(set) var route: CallRouteInfo?
    @Published private(set) var audioInterrupted = false
    @Published private(set) var errorCode: CallErrorCode?
    @Published private(set) var endedByTimeLimit = false
    @Published private(set) var timeLimitWarning = false
    @Published private(set) var voiceId: String
    @Published private(set) var micLevel: Float = 0
    @Published private(set) var botLevel: Float = 0

    let agent: AgentSummary
    let thread: ThreadSummary

    private let api: APIClient
    private let recent: [CallLine]
    /// Whether the thread is mid-turn outside this call's task.
    private let threadBusy: () -> Bool

    private var prefs: CallPrefs
    private var endpoint: CallEndpoint
    private var persona: [String: String] = [:]
    private var timezone = TimeZone.current

    private var client: RealtimeClient?
    /// Uplink frames reach the client from the audio thread.
    private let clientBox = RealtimeClientBox()
    private var audio: CallAudioEngine?
    private var startedAt: Date?
    private var timerTask: Task<Void, Never>?
    private var switching = false
    private var idleClosed = false
    private var drops: [Date] = []

    private var currentResponseId: String?
    private var droppedResponses: Set<String> = []
    private var playbackUntil = Date.distantPast
    private var listenTask: Task<Void, Never>?
    private var notes: [CallPrompts.Note] = []
    private var answerAfterResponse = false
    /// Saver mode: characters of the current reply already spoken.
    private var saverSpokenCount = 0
    private var saverReplyId: String?

    // Task handoff state.
    private var taskSocket: ChatSocket?
    private var taskFrameTask: Task<Void, Never>?
    private var taskSerial = 0
    private var taskTitle = ""
    private var taskStep = ""
    private var taskAnswer = ""
    private var taskError: String?
    private var taskCancelled = false
    private var taskTurnStarted = false
    private var pendingHitl: HitlRequest?
    private var decidingHitl = false

    init(
        agent: AgentSummary,
        thread: ThreadSummary,
        api: APIClient,
        recent: [CallLine],
        threadBusy: @escaping () -> Bool
    ) {
        self.agent = agent
        self.thread = thread
        self.api = api
        self.recent = recent
        self.threadBusy = threadBusy
        let prefs = CallSettings.loadPrefs()
        self.prefs = prefs
        endpoint = CallSettings.loadEndpoint()
        speakerOn = prefs.speaker
        voiceId = prefs.voice(for: agent.agentId)
    }

    var statusText: String {
        switch phase {
        case .connecting:
            return "正在拨号…"
        case .reconnecting:
            return "连接中断，正在重连…"
        case .ended:
            if let errorCode { return errorCode.message }
            return endedByTimeLimit ? "通话已达 60 分钟上限" : "通话结束"
        case .live:
            if audioInterrupted { return "已暂停（其它应用占用音频）" }
            if task?.status == .confirm { return "任务等待你确认" }
            switch talkState {
            case .userSpeaking:
                return "在听你说…"
            case .thinking:
                return "思考中…"
            case .botSpeaking:
                return "正在说话，插话即可打断"
            case .listening:
                return muted ? "已静音" : "在听…"
            }
        }
    }

    var clockText: String {
        let total = max(0, elapsedSeconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: - Lifecycle

    func start() async {
        guard phase == .connecting, startedAt == nil else { return }
        guard let key = CallSettings.apiKey else {
            end(error: .keyRequired)
            return
        }
        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            end(error: .micDenied)
            return
        }
        await loadPersonaAndTimezone()
        guard phase == .connecting else { return }

        let audio = CallAudioEngine(
            handlers: CallAudioEngine.Handlers(
                frame: { [weak self, box = clientBox] data, level in
                    box.client?.sendAudio(data)
                    Task { @MainActor in
                        self?.setMicLevel(level)
                    }
                },
                botLevel: { [weak self] level in
                    Task { @MainActor in
                        self?.setBotLevel(level)
                    }
                },
                interrupted: { [weak self] interrupted in
                    Task { @MainActor in
                        self?.audioInterrupted = interrupted
                    }
                },
                route: { [weak self] route in
                    Task { @MainActor in
                        self?.route = route
                    }
                }
            ),
            speaker: speakerOn,
            sensitivity: prefs.sensitivity
        )
        self.audio = audio
        do {
            try audio.start()
        } catch {
            end(error: .micUnavailable)
            return
        }
        connectTaskSocket()
        do {
            try await connectRealtime(
                key: key, voice: voiceId, greeting: prefs.greeting)
        } catch let code as CallErrorCode {
            end(error: code)
            return
        } catch {
            end(error: .network)
            return
        }
        guard phase == .connecting else { return }
        phase = .live
        startedAt = Date()
        startTimer()
    }

    func hangup() {
        end(error: nil)
    }

    private func end(error: CallErrorCode?, timeLimit: Bool = false) {
        guard phase != .ended else { return }
        phase = .ended
        errorCode = error
        endedByTimeLimit = timeLimit
        timerTask?.cancel()
        timerTask = nil
        listenTask?.cancel()
        listenTask = nil
        client?.close()
        client = nil
        clientBox.client = nil
        audio?.stop()
        audio = nil
        // The task turn carries on in the chat; stop following it.
        taskFrameTask?.cancel()
        taskFrameTask = nil
        taskSocket?.disconnect()
        taskSocket = nil
        micLevel = 0
        botLevel = 0
    }

    private func startTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled,
                      let startedAt = self.startedAt
                else {
                    return
                }
                self.elapsedSeconds = Int(Date().timeIntervalSince(startedAt))
                if self.elapsedSeconds
                    >= Self.maxCallSeconds - Self.timeLimitWarningSeconds {
                    self.timeLimitWarning = true
                }
                if self.elapsedSeconds >= Self.maxCallSeconds {
                    self.end(error: nil, timeLimit: true)
                    return
                }
            }
        }
    }

    // MARK: - Persona / timezone

    private struct WorkspaceFile: Decodable {
        var content: String?
    }

    private struct TimezoneReply: Decodable {
        var timezone: String?
    }

    private func loadPersonaAndTimezone() async {
        async let timezoneReply: TimezoneReply? = try? api.send(
            method: "GET", path: "/api/settings/timezone", timeout: 4)
        var files: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            for file in CallPrompts.personaFiles {
                group.addTask { [api, agent] in
                    let reply: WorkspaceFile? = try? await api.send(
                        method: "GET",
                        path: APIClient.agentPath(agent.agentId)
                            + "/workspace/file",
                        query: [URLQueryItem(name: "path", value: file.path)],
                        timeout: 4
                    )
                    return (file.path, reply?.content)
                }
            }
            for await (path, content) in group {
                if let content,
                   !content.trimmingCharacters(in: .whitespacesAndNewlines)
                       .isEmpty {
                    files[path] = content
                }
            }
        }
        persona = files
        if let identifier = await timezoneReply?.timezone,
           let zone = TimeZone(identifier: identifier) {
            timezone = zone
        }
    }

    // MARK: - Realtime connection

    private func instructions(greeting: Bool) -> String {
        CallPrompts.buildInstructions(
            name: agent.name,
            now: Date(),
            timezone: timezone,
            persona: persona,
            recent: recent + callLines(),
            tasksEnabled: true,
            greeting: greeting
        )
    }

    private func callLines() -> [CallLine] {
        captions
            .filter { $0.isFinal }
            .map { CallLine(isUser: $0.isUser, text: $0.text) }
    }

    private func connectRealtime(
        key: String, voice: String, greeting: Bool
    ) async throws {
        let client = RealtimeClient()
        client.onEvent = { [weak self] event in
            self?.handleRealtime(event)
        }
        client.onClose = { [weak self] in
            self?.handleRealtimeClosed()
        }
        self.client = client
        clientBox.client = client
        try await client.connect(
            endpoint: endpoint,
            apiKey: key,
            instructions: instructions(greeting: greeting),
            voice: voice,
            sensitivity: prefs.sensitivity,
            textOnly: prefs.costMode == .saver,
            tasksEnabled: true
        )
        voiceId = voice
        if greeting {
            client.createResponse()
        }
    }

    private func handleRealtimeClosed() {
        guard phase == .live || phase == .reconnecting, !switching
        else {
            return
        }
        let now = Date()
        drops = drops.filter { now.timeIntervalSince($0) < Self.dropWindow }
            + [now]
        if drops.count > Self.maxDrops {
            end(error: .network)
            return
        }
        let quiet = idleClosed
        idleClosed = false
        Task { await reconnect(voice: voiceId, quiet: quiet) }
    }

    private func reconnect(voice: String, quiet: Bool) async {
        guard !switching, phase != .ended,
              let key = CallSettings.apiKey
        else {
            if CallSettings.apiKey == nil {
                end(error: .keyRequired)
            }
            return
        }
        switching = true
        if !quiet {
            phase = .reconnecting
        }
        cutIn(cancel: false)
        client?.close()
        client = nil
        clientBox.client = nil
        do {
            try await connectRealtime(key: key, voice: voice, greeting: false)
        } catch let code as CallErrorCode {
            switching = false
            end(error: code)
            return
        } catch {
            switching = false
            end(error: .network)
            return
        }
        switching = false
        guard phase != .ended else { return }
        phase = .live
        talkState = .listening
        flushNotes()
    }

    /// A new voice needs a new model session, told what was said.
    func switchVoice(_ voice: String) {
        let known = CallVoices.knownID(voice)
        guard known != voiceId, phase == .live, !switching else { return }
        prefs.agentVoices[agent.agentId] = known
        CallSettings.savePrefs(prefs)
        audio?.flush()
        Task { await reconnect(voice: known, quiet: false) }
    }

    // MARK: - Controls

    func setMuted(_ value: Bool) {
        muted = value
        audio?.setMuted(value)
    }

    func setSpeaker(_ on: Bool) {
        speakerOn = on
        audio?.setSpeaker(on)
        prefs.speaker = on
        CallSettings.savePrefs(prefs)
    }

    /// Tap the portrait: stop the current answer now.
    func interrupt() {
        guard phase == .live else { return }
        cutIn(cancel: true)
        talkState = .listening
    }

    func resumeAudioIfNeeded() {
        audio?.resumeIfNeeded()
    }

    private func cutIn(cancel: Bool) {
        if let currentResponseId {
            droppedResponses.insert(currentResponseId)
            if cancel {
                client?.cancelResponse()
            }
        }
        audio?.flush()
        saverSpokenCount = 0
        saverReplyId = nil
        currentResponseId = nil
        playbackUntil = .distantPast
        botLevel = 0
    }

    private func setMicLevel(_ level: Float) {
        let stepped = (level * 20).rounded() / 20
        if stepped != micLevel {
            micLevel = stepped
        }
    }

    private func setBotLevel(_ level: Float) {
        let stepped = (level * 20).rounded() / 20
        if stepped != botLevel {
            botLevel = stepped
        }
    }

    // MARK: - Realtime events

    private func upsertCaption(
        id: String, isUser: Bool, text: String, isFinal: Bool
    ) {
        guard !text.isEmpty, !id.isEmpty else { return }
        if let index = captions.firstIndex(where: { $0.id == id }) {
            captions[index] = CallCaption(
                id: id, isUser: isUser, text: text, isFinal: isFinal)
        } else {
            captions.append(CallCaption(
                id: id, isUser: isUser, text: text, isFinal: isFinal))
            if captions.count > Self.captionLimit {
                captions.removeFirst(captions.count - Self.captionLimit)
            }
        }
    }

    private func handleRealtime(_ event: RealtimeEvent) {
        switch event.type {
        case "response.audio.delta":
            let responseId = event.string("response_id")
            guard !droppedResponses.contains(responseId),
                  let data = Data(base64Encoded: event.string("delta")),
                  !data.isEmpty
            else {
                return
            }
            talkState = .botSpeaking
            // 24 kHz PCM16: 48 bytes per millisecond.
            let duration = Double(data.count) / 48_000
            playbackUntil = max(Date(), playbackUntil)
                .addingTimeInterval(duration)
            audio?.play(data)
        case "input_audio_buffer.speech_started":
            // A real turn started; the model cancels its answer and
            // the phone drops queued audio.
            cutIn(cancel: false)
            talkState = .userSpeaking
        case "input_audio_buffer.speech_stopped":
            talkState = .thinking
        case "conversation.item.input_audio_transcription.delta":
            upsertCaption(
                id: event.string("item_id"), isUser: true,
                text: event.string("text") + event.string("stash"),
                isFinal: false)
        case "conversation.item.input_audio_transcription.completed":
            upsertCaption(
                id: event.string("item_id"), isUser: true,
                text: event.string("transcript"), isFinal: true)
        case "response.created":
            let response = event.fields["response"] as? [String: Any]
            currentResponseId = response?["id"] as? String
            talkState = .thinking
        case "response.audio_transcript.delta":
            let id = event.string("response_id")
            guard !droppedResponses.contains(id) else { return }
            let existing = captions.first(where: { $0.id == id })?.text ?? ""
            upsertCaption(
                id: id, isUser: false,
                text: existing + event.string("delta"), isFinal: false)
        case "response.audio_transcript.done":
            let id = event.string("response_id")
            guard !droppedResponses.contains(id) else { return }
            upsertCaption(
                id: id, isUser: false,
                text: event.string("transcript"), isFinal: true)
        case "response.text.delta":
            // Saver mode: text reply, read aloud on device by sentence.
            let id = event.string("response_id")
            guard !droppedResponses.contains(id) else { return }
            talkState = .botSpeaking
            let existing = captions.first(where: { $0.id == id })?.text ?? ""
            let text = existing + event.string("delta")
            upsertCaption(id: id, isUser: false, text: text, isFinal: false)
            speakSaverSentences(id: id, text: text, isFinal: false)
        case "response.text.done":
            let id = event.string("response_id")
            guard !droppedResponses.contains(id) else { return }
            let text = event.string("text")
            if !text.isEmpty {
                upsertCaption(id: id, isUser: false, text: text, isFinal: true)
                speakSaverSentences(id: id, text: text, isFinal: true)
            }
        case "response.done":
            let response = event.fields["response"] as? [String: Any]
            let id = (response?["id"] as? String) ?? currentResponseId ?? ""
            if let index = captions.firstIndex(where: { $0.id == id }) {
                captions[index].isFinal = true
            }
            if currentResponseId == id {
                currentResponseId = nil
            }
            if answerAfterResponse {
                answerAfterResponse = false
                client?.createResponse()
            } else {
                flushNotes()
            }
            scheduleListening()
        case "response.function_call_arguments.done":
            handleFunctionCall(
                callId: event.string("call_id"),
                name: event.string("name"),
                rawArguments: event.fields["arguments"])
        case "error":
            if CallErrorCode.isIdleClose(event.errorFields) {
                idleClosed = true
            }
        default:
            break
        }
    }

    private func scheduleListening() {
        listenTask?.cancel()
        let delay = max(0, playbackUntil.timeIntervalSinceNow)
        listenTask = Task { [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if self.currentResponseId == nil,
               self.talkState == .botSpeaking
                   || self.talkState == .thinking {
                self.talkState = .listening
                self.botLevel = 0
            }
        }
    }

    private func speakSaverSentences(id: String, text: String, isFinal: Bool) {
        if saverReplyId != id {
            saverReplyId = id
            saverSpokenCount = 0
        }
        let characters = Array(text)
        guard saverSpokenCount <= characters.count else { return }
        var start = saverSpokenCount
        let terminators: Set<Character> = ["。", "！", "？", ".", "!", "?", "\n"]
        for index in start..<characters.count
        where terminators.contains(characters[index]) {
            let sentence = String(characters[start...index])
            audio?.speak(sentence)
            start = index + 1
        }
        if isFinal, start < characters.count {
            audio?.speak(String(characters[start...]))
            start = characters.count
        }
        saverSpokenCount = start
    }

    // MARK: - Notes to the model

    private func note(_ note: CallPrompts.Note) {
        notes.append(note)
        flushNotes()
    }

    /// Tell the model between answers; never over the user.
    private func flushNotes() {
        guard !notes.isEmpty, let client, client.isReady,
              currentResponseId == nil, !answerAfterResponse,
              talkState != .userSpeaking, phase == .live
        else {
            return
        }
        let pending = notes
        notes = []
        for note in pending {
            client.sendNote(CallPrompts.noteText(note))
        }
        client.createResponse()
    }

    // MARK: - Task handoff (ordinary turn of this thread)

    private func connectTaskSocket() {
        guard taskSocket == nil else { return }
        let socket = ChatSocket(
            baseURL: api.baseURL, agentId: agent.agentId
        ) { [weak self] in
            self?.api.token ?? ""
        }
        taskSocket = socket
        socket.connect()
        socket.subscribe(threadId: thread.threadId)
        taskFrameTask = Task { [weak self] in
            for await frame in socket.frames {
                guard let self, !Task.isCancelled else { return }
                self.handleTaskFrame(frame)
            }
        }
    }

    private func handleFunctionCall(
        callId: String, name: String, rawArguments: Any?
    ) {
        guard !callId.isEmpty else { return }
        let output = runTool(
            name: name, args: CallPrompts.taskArguments(rawArguments))
        client?.sendFunctionOutput(callId: callId, output: output)
        if currentResponseId == nil {
            client?.createResponse()
        } else {
            answerAfterResponse = true
        }
    }

    private func toolOutput(_ fields: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: fields),
              let text = String(data: data, encoding: .utf8)
        else {
            return "{\"ok\":false}"
        }
        return text
    }

    private func runTool(name: String, args: [String: Any]) -> String {
        switch name {
        case CallPrompts.taskRunName:
            let text = (args["task"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                return toolOutput(["ok": false, "error": "empty task"])
            }
            if let task, task.isActive {
                return toolOutput([
                    "ok": false, "error": "another task is running",
                    "running": task.title,
                ])
            }
            if threadBusy() {
                return toolOutput([
                    "ok": false,
                    "error": "the Bot is busy answering in the chat",
                ])
            }
            connectTaskSocket()
            taskSerial += 1
            taskTitle = CallPrompts.taskTitle(text)
            taskStep = ""
            taskAnswer = ""
            taskError = nil
            taskCancelled = false
            taskTurnStarted = false
            pendingHitl = nil
            showTask(status: .running)
            let sent = taskSocket?.sendUserTurn(
                text: text, threadId: thread.threadId) ?? false
            guard sent else {
                showTask(status: .failed, summary: "发送失败")
                return toolOutput([
                    "ok": false, "error": "could not start the task",
                ])
            }
            return toolOutput([
                "ok": true, "status": "started",
                "note": "The Bot is on it. Say so in a few words; "
                    + "the result will come as a message.",
            ])
        case CallPrompts.taskCancelName:
            guard let task, task.isActive else {
                return toolOutput([
                    "ok": false, "error": "no task is running",
                ])
            }
            cancelTaskTurn()
            return toolOutput(["ok": true, "status": "cancelled"])
        case CallPrompts.taskConfirmName:
            guard decideHitl(approve: (args["approve"] as? Bool) == true)
            else {
                return toolOutput([
                    "ok": false,
                    "error": "nothing is waiting for approval",
                ])
            }
            return toolOutput(["ok": true, "status": "continuing"])
        default:
            return toolOutput([
                "ok": false, "error": "unknown function " + name,
            ])
        }
    }

    private func showTask(status: CallTaskStatus, summary: String = "") {
        task = CallTaskView(
            id: taskSerial, status: status, title: taskTitle,
            step: taskStep, summary: summary)
    }

    /// 取消 button on the task card.
    func cancelTaskOnScreen() {
        guard let task, task.isActive else { return }
        cancelTaskTurn()
        note(.cancelledOnScreen)
    }

    private func cancelTaskTurn() {
        taskCancelled = true
        taskSocket?.cancel(threadId: thread.threadId)
        let path = APIClient.threadPath(agentId: agent.agentId, threadId: thread.threadId)
            + "/cancel"
        Task { try? await api.sendVoid(method: "POST", path: path) }
    }

    /// 同意 / 拒绝 buttons on the task card.
    func confirmTaskOnScreen(approve: Bool) {
        guard decideHitl(approve: approve) else { return }
        note(approve ? .approvedOnScreen : .rejectedOnScreen)
    }

    @discardableResult
    private func decideHitl(approve: Bool) -> Bool {
        guard let hitl = pendingHitl, !decidingHitl else { return false }
        decidingHitl = true
        pendingHitl = nil
        showTask(status: .running)
        let decisions = hitl.actionRequests.map { request -> HitlDecision in
            if request.isQuestion {
                return .respond(approve ? "同意" : "不同意")
            }
            return approve ? .approve() : .reject()
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let stream = self.api.hitlResumeStream(
                    agentId: self.agent.agentId,
                    threadId: self.thread.threadId,
                    decisions: decisions.isEmpty
                        ? [approve ? .approve() : .reject()] : decisions,
                    pendingId: hitl.pendingId.isEmpty
                        ? nil : hitl.pendingId)
                for try await frame in stream {
                    self.handleTaskFrame(frame)
                }
            } catch {
                // A broken stream does not stop the turn; the chat
                // socket still reports turn.ended.
            }
            self.decidingHitl = false
        }
        return true
    }

    private func hitlSummary(_ request: HitlRequest) -> String {
        if let message = request.message, !message.isEmpty {
            return CallPrompts.shortResult(message)
        }
        let parts = request.actionRequests.map { action -> String in
            if action.isQuestion,
               let question = action.questions.first {
                return question.question
            }
            let args = action.argsDisplayText
            return args.isEmpty ? action.name : action.name + "：" + args
        }
        return CallPrompts.shortResult(parts.joined(separator: "；"))
    }

    private func handleTaskFrame(_ frame: ServerFrame) {
        guard let task, task.isActive else { return }
        switch frame {
        case .token(let content, let threadId):
            guard isTaskThread(threadId) else { return }
            taskAnswer += content
        case .toolCallChunk(let name, _, _, let displayName, let threadId):
            guard isTaskThread(threadId) else { return }
            taskStep = displayName ?? name
            if task.status == .running {
                showTask(status: .running)
            }
        case .hitlRequired(let request, let threadId):
            guard isTaskThread(threadId) else { return }
            pendingHitl = request
            let summary = hitlSummary(request)
            showTask(status: .confirm, summary: summary)
            note(.confirm(summary: summary))
        case .error(let message, _, let threadId):
            guard isTaskThread(threadId) else { return }
            taskError = message
        case .turnStarted(_, let threadId), .turnResumed(let threadId):
            guard isTaskThread(threadId) else { return }
            taskTurnStarted = true
        case .turnEnded(_, let hitlPaused, let threadId):
            guard isTaskThread(threadId), !hitlPaused else { return }
            finishTask()
        case .turnStatus(let active, let threadId):
            guard isTaskThread(threadId) else { return }
            if active {
                taskTurnStarted = true
            } else if taskTurnStarted, pendingHitl == nil {
                finishTask()
            }
        default:
            break
        }
    }

    private func isTaskThread(_ threadId: String?) -> Bool {
        guard let threadId, !threadId.isEmpty else { return true }
        return threadId == thread.threadId
    }

    private func finishTask() {
        guard let task, task.isActive else { return }
        pendingHitl = nil
        if taskCancelled {
            showTask(status: .cancelled)
            return
        }
        let answer = taskAnswer.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if !answer.isEmpty {
            let result = CallPrompts.shortResult(answer)
            showTask(status: .done, summary: result)
            note(.done(result: result))
        } else {
            let error = CallPrompts.shortResult(taskError ?? "")
            showTask(status: .failed, summary: error)
            note(.failed(error: error))
        }
    }
}


/// Lock-guarded holder so the audio thread can reach the current
/// realtime client without hopping through the main actor.
final class RealtimeClientBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: RealtimeClient?

    var client: RealtimeClient? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}
