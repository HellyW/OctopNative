import Foundation

/// Fatal call failures; the call screen explains each in plain words.
enum CallErrorCode: String, Equatable, Sendable, Error {
    case keyRequired
    case keyInvalid
    case keyNoBalance
    case unavailable
    case busy
    case network
    case micDenied
    case micUnavailable

    var message: String {
        switch self {
        case .keyRequired:
            return "还没有填写 DashScope Key，去「设置 → 语音通话」填一下就能打了。"
        case .keyInvalid:
            return "DashScope Key 无效或没有这个模型的权限，检查一下 Key。"
        case .keyNoBalance:
            return "DashScope 账户欠费或额度用完了，去百炼控制台看一下。"
        case .unavailable:
            return "实时语音服务暂时不可用，稍后再试。"
        case .busy:
            return "实时语音服务正忙，稍后再拨。"
        case .network:
            return "网络连接失败，检查网络后重试。"
        case .micDenied:
            return "未获得麦克风权限，请在系统设置中允许 Octop 使用麦克风。"
        case .micUnavailable:
            return "麦克风启动失败，关掉占用麦克风的应用后重试。"
        }
    }

    var isKeyProblem: Bool {
        self == .keyRequired || self == .keyInvalid || self == .keyNoBalance
    }

    /// A refused handshake, by its HTTP status.
    static func fromHandshakeStatus(_ status: Int) -> CallErrorCode {
        switch status {
        case 401, 403:
            return .keyInvalid
        case 402:
            return .keyNoBalance
        case 429:
            return .busy
        case 404, 501, 503:
            return .unavailable
        default:
            return .network
        }
    }

    /// An `error` event while the session starts.
    static func fromEventError(_ error: [String: Any]?) -> CallErrorCode {
        let code = (error?["code"] as? String ?? "").lowercased()
        let keyInvalid: Set<String> = [
            "invalidapikey", "invalid_api_key", "accessdenied", "unauthorized",
        ]
        let noBalance: Set<String> = [
            "arrearage", "insufficient_quota", "accessdenied.unpurchased",
        ]
        if keyInvalid.contains(code) { return .keyInvalid }
        if noBalance.contains(code) { return .keyNoBalance }
        return .unavailable
    }

    /// The model closes a session after a few silent minutes;
    /// reconnect quietly instead of failing the call.
    static func isIdleClose(_ error: [String: Any]?) -> Bool {
        (error?["code"] as? String) == "response_idle_timeout"
    }
}

/// One realtime-model event frame (JSON object). Field access is
/// tolerant: anything unexpected reads as empty.
struct RealtimeEvent {
    var fields: [String: Any]

    var type: String { fields["type"] as? String ?? "" }

    func string(_ key: String) -> String {
        fields[key] as? String ?? ""
    }

    var errorFields: [String: Any]? {
        fields["error"] as? [String: Any]
    }

    static func parse(_ text: String) -> RealtimeEvent? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any]
        else {
            return nil
        }
        return RealtimeEvent(fields: dict)
    }
}

/// The realtime model's side of a call: DashScope WebSocket with the
/// user's own key (`Authorization: Bearer`), the model's own event
/// protocol (`session.update`, `input_audio_buffer.append`,
/// `response.audio.delta`, …). Nothing goes through the Octop server.
@MainActor
final class RealtimeClient: NSObject {
    /// Events after the session is ready.
    var onEvent: ((RealtimeEvent) -> Void)?
    /// The socket closed after being ready (drop or idle close).
    var onClose: (() -> Void)?

    /// Accessed from the audio thread under `sendLock`.
    private nonisolated(unsafe) var task: URLSessionWebSocketTask?
    private var session: URLSession?
    /// Guards `task`/`isReady` for the audio thread's uplink sends.
    private nonisolated let sendLock = NSLock()
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var readyTimeout: Task<Void, Never>?
    private(set) nonisolated(unsafe) var isReady = false
    private var intentionalClose = false

    /// The `session.update` body: semantic turns, built-in
    /// transcription, web search on, task functions when enabled.
    /// `smart_turn_v2` keeps side conversations out of the user's turn.
    nonisolated static func sessionConfig(
        instructions: String,
        voice: String,
        vadThreshold: Double,
        textOnly: Bool,
        tasksEnabled: Bool
    ) -> [String: Any] {
        var config: [String: Any] = [
            "modalities": textOnly ? ["text"] : ["text", "audio"],
            "voice": voice,
            "instructions": instructions,
            "turn_detection": [
                "type": "smart_turn_v2",
                "threshold": vadThreshold,
            ],
            // History is re-read (and re-billed) every turn.
            "max_history_turns": textOnly ? 8 : 20,
            "enable_search": true,
        ]
        if tasksEnabled {
            config["tools"] = CallPrompts.taskToolSpecs()
        }
        return config
    }

    /// Opens a session and resolves once `session.updated` arrives.
    func connect(
        endpoint: CallEndpoint,
        apiKey: String,
        instructions: String,
        voice: String,
        sensitivity: CallSensitivity,
        textOnly: Bool,
        tasksEnabled: Bool
    ) async throws {
        guard let url = endpoint.socketURL() else {
            throw CallErrorCode.unavailable
        }
        intentionalClose = false
        sendLock.lock()
        isReady = false
        sendLock.unlock()
        var request = URLRequest(url: url)
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        let session = URLSession(
            configuration: .default, delegate: self, delegateQueue: nil
        )
        self.session = session
        let socket = session.webSocketTask(with: request)
        sendLock.lock()
        task = socket
        sendLock.unlock()
        socket.resume()
        receiveLoop(on: socket)
        sendJSON([
            "type": "session.update",
            "session": Self.sessionConfig(
                instructions: instructions,
                voice: voice,
                vadThreshold: sensitivity.vadThreshold,
                textOnly: textOnly,
                tasksEnabled: tasksEnabled
            ),
        ])
        try await withCheckedThrowingContinuation { continuation in
            readyContinuation = continuation
            readyTimeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.finishReady(.failure(CallErrorCode.network))
            }
        }
    }

    private func finishReady(_ result: Result<Void, Error>) {
        guard let continuation = readyContinuation else { return }
        readyContinuation = nil
        readyTimeout?.cancel()
        readyTimeout = nil
        switch result {
        case .success:
            sendLock.lock()
            isReady = true
            sendLock.unlock()
            continuation.resume()
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    func close() {
        intentionalClose = true
        finishReady(.failure(CallErrorCode.network))
        sendLock.lock()
        let socket = task
        task = nil
        isReady = false
        sendLock.unlock()
        socket?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
        session = nil
    }

    // MARK: - Sending

    private nonisolated func sendJSON(_ object: [String: Any]) {
        sendLock.lock()
        let socket = task
        sendLock.unlock()
        guard let socket,
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8)
        else {
            return
        }
        socket.send(.string(text)) { _ in }
    }

    /// One 40 ms frame of 16 kHz PCM16LE. Called from the audio
    /// thread; must not hop through the main actor (ordering/latency).
    nonisolated func sendAudio(_ pcm: Data) {
        sendLock.lock()
        let ready = isReady
        sendLock.unlock()
        guard ready else { return }
        sendJSON([
            "type": "input_audio_buffer.append",
            "audio": pcm.base64EncodedString(),
        ])
    }

    func createResponse() {
        sendJSON(["type": "response.create"])
    }

    func cancelResponse() {
        sendJSON(["type": "response.cancel"])
    }

    /// A system note the model should speak about, between answers.
    func sendNote(_ text: String) {
        sendJSON([
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [["type": "input_text", "text": text]],
            ],
        ])
    }

    func sendFunctionOutput(callId: String, output: String) {
        sendJSON([
            "type": "conversation.item.create",
            "item": [
                "type": "function_call_output",
                "call_id": callId,
                "output": output,
            ],
        ])
    }

    // MARK: - Receiving

    private func receiveLoop(on socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.task === socket else { return }
                switch result {
                case .success(let message):
                    let text: String?
                    switch message {
                    case .string(let value):
                        text = value
                    case .data(let data):
                        text = String(data: data, encoding: .utf8)
                    @unknown default:
                        text = nil
                    }
                    if let text, let event = RealtimeEvent.parse(text) {
                        self.handle(event)
                    }
                    if self.task === socket {
                        self.receiveLoop(on: socket)
                    }
                case .failure:
                    self.handleSocketFailure(socket)
                }
            }
        }
    }

    private func handle(_ event: RealtimeEvent) {
        if !isReady {
            if event.type == "session.updated" {
                finishReady(.success(()))
            } else if event.type == "error" {
                finishReady(.failure(
                    CallErrorCode.fromEventError(event.errorFields)))
            }
            return
        }
        onEvent?(event)
    }

    private func handleSocketFailure(_ socket: URLSessionWebSocketTask) {
        sendLock.lock()
        let wasReady = isReady
        if task === socket {
            task = nil
        }
        isReady = false
        sendLock.unlock()
        if !wasReady {
            // Refused handshake: the HTTP status explains why.
            if let http = socket.response as? HTTPURLResponse,
               http.statusCode >= 400 {
                finishReady(.failure(
                    CallErrorCode.fromHandshakeStatus(http.statusCode)))
            } else {
                finishReady(.failure(CallErrorCode.network))
            }
            return
        }
        if !intentionalClose {
            onClose?()
        }
    }
}

extension RealtimeClient: URLSessionWebSocketDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        // The receive loop's failure path drives state; nothing here.
    }
}

/// Opens a session with this key and closes it again; no audio, so
/// nothing is billed. Returns nil when the key works.
@MainActor
func testRealtimeKey(
    endpoint: CallEndpoint, apiKey: String
) async -> CallErrorCode? {
    let client = RealtimeClient()
    do {
        try await client.connect(
            endpoint: endpoint,
            apiKey: apiKey,
            instructions: "",
            voice: CallVoices.defaultID,
            sensitivity: .medium,
            textOnly: true,
            tasksEnabled: false
        )
        client.close()
        return nil
    } catch let code as CallErrorCode {
        client.close()
        return code
    } catch {
        client.close()
        return .network
    }
}
