import Foundation

/// Chat WebSocket for one agent: `WS /api/agents/{id}/chat/ws?token=`.
///
/// - Application-level `ping` heartbeat every 25 s (server sends none).
/// - Exponential-backoff reconnect (1 s → 30 s cap); on reconnect the
///   current thread is re-subscribed so `turn_status` re-syncs the UI.
/// - Disconnecting never cancels a running turn server-side; `cancel`
///   is the explicit stop.
/// - A refused handshake often arrives as a codeless close; callers that
///   need the reason probe over HTTP (see docs/API.md).
@MainActor
final class ChatSocket {
    let frames: AsyncStream<ServerFrame>
    private let continuation: AsyncStream<ServerFrame>.Continuation

    private let baseURL: URL
    private let agentId: String
    private let tokenProvider: @MainActor () -> String

    private var task: URLSessionWebSocketTask?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var intentionalClose = false
    private var reconnectAttempt = 0
    private var subscribedThreadId: String?
    /// Last inbound frame, refreshed by the receive loop; the
    /// heartbeat watchdog compares it against the wall clock.
    private var lastInboundAt = Date()
    private(set) var isConnected = false
    private(set) var state: ChatConnectionState = .disconnected
    /// Notified on every connection phase change (main actor).
    var onStateChange: ((ChatConnectionState) -> Void)?
    /// Fired when a dropped socket reconnects (not on first connect),
    /// so the owner can re-sync turn status and history.
    var onReconnect: (() -> Void)?
    /// Fired after each failed reconnect attempt (attempt ≥ 1); the
    /// channel monitor uses it to trigger a re-probe. Reset to 0 on
    /// any inbound frame alongside `reconnectAttempt`.
    var onReconnectFailure: ((Int) -> Void)?
    private var hasConnectedOnce = false

    private func setState(_ newState: ChatConnectionState) {
        guard state != newState else { return }
        state = newState
        isConnected = newState == .connected
        onStateChange?(newState)
    }

    init(baseURL: URL, agentId: String, tokenProvider: @escaping @MainActor () -> String) {
        self.baseURL = baseURL
        self.agentId = agentId
        self.tokenProvider = tokenProvider
        var captured: AsyncStream<ServerFrame>.Continuation?
        frames = AsyncStream { continuation in
            captured = continuation
        }
        // AsyncStream's build closure runs synchronously.
        continuation = captured!
    }

    func connect() {
        intentionalClose = false
        guard task == nil else { return }
        setState(hasConnectedOnce ? .reconnecting : .connecting)
        openSocket()
    }

    func disconnect() {
        intentionalClose = true
        pingTask?.cancel()
        pingTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        setState(.disconnected)
    }

    private func socketURL() -> URL? {
        WebSocketURL.make(
            baseURL: baseURL,
            path: APIClient.agentPath(agentId) + "/chat/ws",
            token: tokenProvider()
        )
    }

    private func openSocket() {
        guard task == nil else { return }
        guard let url = socketURL() else {
            setState(.failed)
            return
        }
        let socket = URLSession.shared.webSocketTask(with: url)
        task = socket
        socket.resume()
        lastInboundAt = Date()
        // Not connected yet: the handshake may still be refused
        // (often as a codeless close). The first received frame —
        // normally the turn_status reply to subscribe — proves it.
        startPing()
        receiveLoop(on: socket)
        if let threadId = subscribedThreadId {
            sendJSON(["type": "subscribe", "thread_id": threadId])
        }
    }

    private func startPing() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: SocketReconnectPolicy.heartbeatNanoseconds)
                guard let self, !Task.isCancelled else { return }
                self.sendJSON(["type": "ping"])
                // Half-open watchdog: `send` can succeed into the
                // kernel buffer of a dead peer (NAT dropped the
                // mapping, the server vanished), and the receive
                // loop then never hears anything again. If no frame
                // has arrived within the watchdog window, tear the
                // socket down and reconnect instead of pretending.
                if SocketReconnectPolicy.isSilent(
                    since: self.lastInboundAt, now: Date()) {
                    self.teardownBroken(self.task)
                }
            }
        }
    }

    /// One shared teardown for every "this socket is dead" path
    /// (receive failure, send failure, watchdog): cancels the task,
    /// stops the heartbeat and schedules the backoff reconnect.
    private func teardownBroken(_ socket: URLSessionWebSocketTask?) {
        guard task == nil || task === socket else { return }
        socket?.cancel(with: .goingAway, reason: nil)
        task = nil
        pingTask?.cancel()
        pingTask = nil
        if !intentionalClose {
            setState(.reconnecting)
        }
        scheduleReconnect()
    }

    private func receiveLoop(on socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success(let message):
                    self.lastInboundAt = Date()
                    self.reconnectAttempt = 0
                    if self.state != .connected {
                        let wasReconnect = self.hasConnectedOnce
                        self.hasConnectedOnce = true
                        self.setState(.connected)
                        if wasReconnect {
                            self.onReconnect?()
                        }
                    }
                    switch message {
                    case .string(let text):
                        if let data = text.data(using: .utf8) {
                            self.continuation.yield(ServerFrame.decode(from: data))
                        }
                    case .data(let data):
                        self.continuation.yield(ServerFrame.decode(from: data))
                    @unknown default:
                        break
                    }
                    if self.task === socket {
                        self.receiveLoop(on: socket)
                    }
                case .failure:
                    if self.task === socket {
                        self.teardownBroken(socket)
                    }
                }
            }
        }
    }

    private func scheduleReconnect() {
        guard !intentionalClose else { return }
        reconnectAttempt += 1
        onReconnectFailure?(reconnectAttempt)
        let attempt = reconnectAttempt
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(
                nanoseconds: SocketReconnectPolicy.sleepNanoseconds(attempt: attempt)
            )
            guard let self, !Task.isCancelled, !self.intentionalClose else { return }
            self.openSocket()
        }
    }

    // MARK: - Sending

    /// Sends one frame. Returns false synchronously when there is no
    /// socket; an asynchronous send failure (dead socket that has
    /// not surfaced a receive error yet) tears the socket down and
    /// starts reconnect instead of silently dropping the frame.
    @discardableResult
    private func sendJSON(_ object: [String: Any]) -> Bool {
        guard let task,
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return false
        }
        task.send(.string(text)) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in
                guard let self, self.task === task else { return }
                self.teardownBroken(task)
            }
        }
        return true
    }

    func subscribe(threadId: String) {
        subscribedThreadId = threadId
        if task == nil {
            connect()
        } else {
            sendJSON(["type": "subscribe", "thread_id": threadId])
        }
    }

    /// Sends one user turn. Attachments are embedded in
    /// `messages[].content` (a top-level `attachments` field is dropped
    /// by the server); image blocks carry the preview URL as their
    /// source and every block carries `workspace_path`.
    /// Returns false when there is no live socket to send on, so the
    /// caller can mark the message failed and offer resend.
    @discardableResult
    func sendUserTurn(
        text: String,
        threadId: String,
        clientPendingId: String? = nil,
        attachments: [TurnAttachment] = [],
        model: String? = nil,
        reasoningMode: String? = nil,
        conversationMode: String? = nil
    ) -> Bool {
        if task == nil {
            connect()
        }
        var frame: [String: Any] = [
            "type": "user_turn",
            "thread_id": threadId,
            "client_pending_id": clientPendingId ?? UUID().uuidString,
        ]
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            frame["text"] = trimmed
        }
        if !attachments.isEmpty {
            var blocks: [[String: Any]] = []
            if !trimmed.isEmpty {
                blocks.append(["type": "text", "text": trimmed])
            }
            for attachment in attachments {
                if attachment.isImage {
                    var source: [String: Any] = [
                        "type": "url",
                        "url": attachment.url ?? "",
                        "media_type": attachment.mediaType,
                    ]
                    if attachment.url == nil {
                        source["url"] = ""
                    }
                    var block: [String: Any] = [
                        "type": "image",
                        "source": source,
                        "workspace_path": attachment.workspacePath,
                        "filename": attachment.filename,
                    ]
                    if let url = attachment.url {
                        block["preview_url"] = url
                    }
                    blocks.append(block)
                } else {
                    blocks.append([
                        "type": "file",
                        "filename": attachment.filename,
                        "media_type": attachment.mediaType,
                        "workspace_path": attachment.workspacePath,
                    ])
                }
            }
            frame["messages"] = [["role": "user", "content": blocks]]
        }
        if let model, !model.isEmpty {
            frame["model"] = model
        }
        if let reasoningMode, !reasoningMode.isEmpty {
            frame["reasoning_mode"] = reasoningMode
        }
        if let conversationMode, !conversationMode.isEmpty {
            frame["conversation_mode"] = conversationMode
        }
        return sendJSON(frame)
    }

    func cancel(threadId: String) {
        sendJSON(["type": "cancel", "thread_id": threadId])
    }
}
