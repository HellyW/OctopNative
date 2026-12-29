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
    private(set) var isConnected = false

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
        isConnected = false
    }

    private func socketURL() -> URL? {
        WebSocketURL.make(
            baseURL: baseURL,
            path: APIClient.agentPath(agentId) + "/chat/ws",
            token: tokenProvider()
        )
    }

    private func openSocket() {
        guard let url = socketURL() else { return }
        let socket = URLSession.shared.webSocketTask(with: url)
        task = socket
        socket.resume()
        isConnected = true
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
            }
        }
    }

    private func receiveLoop(on socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success(let message):
                    self.reconnectAttempt = 0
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
                        self.task = nil
                        self.isConnected = false
                        self.pingTask?.cancel()
                        self.pingTask = nil
                        self.scheduleReconnect()
                    }
                }
            }
        }
    }

    private func scheduleReconnect() {
        guard !intentionalClose else { return }
        reconnectAttempt += 1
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

    @discardableResult
    private func sendJSON(_ object: [String: Any]) -> Bool {
        guard let task,
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return false
        }
        task.send(.string(text)) { _ in }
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
            "client_pending_id": UUID().uuidString,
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
