import Foundation
import SwiftUI

struct ToolCallDisplay: Identifiable, Equatable {
    var id: String
    var name: String
    var argsText: String
    var resultText: String?
    var isError: Bool

    var isFinished: Bool { resultText != nil }
}

struct AttachmentDisplay: Identifiable, Equatable {
    var id: String
    var kind: String
    var filename: String
    var url: String?
    var workspacePath: String? = nil
    var mediaType: String? = nil
    /// Local bytes for a just-picked image, shown before/without download.
    var localData: Data? = nil
}

/// One composer attachment: a local pick plus its upload state.
struct PendingAttachment: Identifiable, Equatable {
    enum Status: Equatable {
        case uploading
        case ready
        case failed(String)
    }

    var id: String
    var filename: String
    var mediaType: String
    var data: Data
    var status: Status
    var uploaded: TurnAttachment?

    var isImage: Bool { mediaType.hasPrefix("image/") }
}

struct DisplayMessage: Identifiable, Equatable {
    var id: String
    var role: String
    var text: String
    var reasoning: String
    var tools: [ToolCallDisplay]
    var attachments: [AttachmentDisplay]
    var isStreaming: Bool
    var errorText: String?
    var sendFailed: Bool = false
    /// Waiting in the local send queue (turn busy / HITL pending).
    var isQueued: Bool = false
    /// Delivery state for local user messages; history rows are .sent.
    var sendState: MessageSendState = .sent
    /// Wall-clock time for stream separators (history decode or
    /// local arrival); nil rows never start a separator.
    var date: Date? = nil

    var isUser: Bool { role == "user" }
}

/// Drives one chat thread: history paging, WebSocket streaming, HITL.
///
/// Busy rule from the contract: a turn is busy until `turn.ended`
/// (`done` arrives earlier, before the turn is released), or until a
/// `turn_status` reply says inactive.
@MainActor
final class ChatViewModel: ObservableObject {
    @Published private(set) var messages: [DisplayMessage] = []
    @Published private(set) var isBusy = false {
        didSet {
            if !isBusy && oldValue {
                drainQueue()
            }
        }
    }
    /// Turns typed while busy, sent one by one as each turn ends.
    /// Octop runs one turn per thread; the queue makes continuous
    /// sending feel like Muse without breaking official logic.
    @Published private(set) var queuedCount = 0
    @Published private(set) var isLoadingHistory = false
    @Published private(set) var hasMoreHistory = false
    @Published private(set) var pendingHitl: HitlRequest?
    @Published private(set) var isAnsweringHitl = false
    @Published var errorMessage: String?
    @Published private(set) var threadTitle: String?
    @Published private(set) var pendingAttachments: [PendingAttachment] = []
    /// nil = endpoint missing / not loaded yet: model picker stays hidden.
    @Published private(set) var modelCatalog: [ResolvedModel]?
    /// True once the catalog request finished; nil catalog after
    /// that means the server lacks the endpoint (greyed picker).
    @Published private(set) var modelCatalogLoaded = false
    @Published private(set) var selectedModelRef: String?
    /// Server upload cap in bytes from `/api/settings/upload`.
    /// nil = endpoint missing / request failed: fail-open, the server
    /// still rejects oversized uploads with its own error.
    @Published private(set) var maxUploadBytes: Int?
    @Published private(set) var conversationMode: String
    @Published private(set) var reasoningMode: String
    /// Socket liveness for the header avatar. `ChatSocket.isConnected`
    /// is not published, so a 1 s poll mirrors it here; a drop shows
    /// as `.reconnecting` until the socket's backoff reopens it.
    @Published private(set) var isSocketConnected = true
    @Published private(set) var connectionState: ChatConnectionState = .disconnected
    @Published private(set) var isCancelling = false
    /// Stop pressed but server never confirmed within the ladder
    /// (CancelEscalation): UI offers retry-stop / force-unlock
    /// instead of an endless cancelling spinner.
    @Published private(set) var cancelUnconfirmed = false
    /// Local force-unlock after an unconfirmed stop. Server may
    /// still be executing: send queue stays held (QueueGate) until
    /// user confirms or thread proven idle — no double submission.
    @Published private(set) var forceUnlocked = false
    /// Busy turn, no frame for TurnWatchdog.threshold seconds.
    @Published private(set) var isStalled = false
    /// Short-lived mood (`.done` / `.error`) shown for ~2 s after a
    /// turn ends, then the derived mood takes over again.
    @Published private(set) var transientMood: AvatarMood?

    let agent: AgentSummary
    let thread: ThreadSummary

    // Capture this login's objects. Old tasks must not look up a replacement
    // user's token or cache after a suspension point.
    private weak var api: APIClient?
    private var cache: CacheStore?
    private var socket: ChatSocket?
    private var frameTask: Task<Void, Never>?
    private var nextOffset = 0
    private var loadedHistoryIDs: Set<String> = []
    private var streamingMessageID: String?
    private var pendingEcho: PendingUserEcho?
    /// Accept legacy streams without a start frame until the server confirms idle.
    private var streamClosed = false
    /// HITL pauses already answered, so a history restore of the
    /// same pending_id can never be answered twice.
    private var answeredHitlIds: Set<String> = []
    private var cancelTimeoutTask: Task<Void, Never>?
    private var lastFrameAt = Date()
    private var didStart = false
    /// Payloads of local user messages, for resend after a failure.
    private var sentPayloads: [String: (text: String, attachments: [TurnAttachment])] = [:]
    private var queuedTurns: [(messageId: String, text: String,
                               attachments: [TurnAttachment],
                               localDataByPath: [String: Data])] = []
    private var isDrainingQueue = false
    /// Streamed token/reasoning text waiting to be published. Tokens can
    /// arrive many times per frame; publishing each one re-renders the
    /// bubble (and re-parses its Markdown) per token, which reads as
    /// jitter. Buffers flush at most every `streamCoalesceInterval`
    /// (leading edge immediate, so the first token is never delayed)
    /// and synchronously before any other frame, so ordering and
    /// content are preserved exactly.
    private var pendingTextBuffer = ""
    private var pendingReasoningBuffer = ""
    private var streamFlushTask: Task<Void, Never>?
    private var connectionPollTask: Task<Void, Never>?
    private var transientMoodTask: Task<Void, Never>?
    private var turnHadError = false
    private var lastStreamFlushAt = Date.distantPast

    private static let streamCoalesceInterval: TimeInterval = 0.05

    private static let pageLimit = 50

    init(agent: AgentSummary, thread: ThreadSummary) {
        self.agent = agent
        self.thread = thread
        threadTitle = thread.title
        selectedModelRef = thread.modelRef ?? agent.defaultModel
        conversationMode = thread.conversationMode ?? "craft"
        reasoningMode = thread.reasoningMode ?? "auto"
    }

    /// The session arrives via the environment, after init. Kept
    /// weak: channel switches replace `session.api`, so `api` must
    /// be re-captured through the session instead of going stale.
    private weak var session: AppSession?

    func attach(session: AppSession) {
        self.session = session
        api = session.api
        cache = session.cache
    }

    /// 通道切换（ChatView 监听 session.channelEpoch）：换绑 api/cache
    /// 并重建 socket。先停旧帧循环与旧 socket（防双帧循环）；历史走
    /// loadHistory merge 校准 turn 状态；QueueGate 扣住、绝不重发
    /// user_turn（F15，与 resyncAfterReconnect 同语义）。
    func handleChannelSwitch(session: AppSession) {
        guard session.api !== api else { return }
        frameTask?.cancel()
        frameTask = nil
        socket?.disconnect()
        socket = nil
        api = session.api
        cache = session.cache
        guard didStart else { return }
        connectSocket()
        socket?.subscribe(threadId: thread.threadId)
        Task { await loadHistory() }
    }

    var canSend: Bool {
        QueueGate.canDrain(
            isBusy: isBusy,
            hasPendingHitl: pendingHitl != nil,
            isAnsweringHitl: isAnsweringHitl,
            heldAfterForceUnlock: forceUnlocked
        )
    }

    /// Composer stays usable while a turn runs: extra messages queue
    /// locally and send automatically when the turn ends.
    var canCompose: Bool {
        !isAnsweringHitl
    }

    /// Derived turn phase for display; see ChatTurnState.derive.
    var turnState: ChatTurnState {
        let streaming = messages.last(where: { $0.isStreaming })
        let hasContent = streaming.map {
            !$0.text.isEmpty || !$0.reasoning.isEmpty || !$0.tools.isEmpty
        } ?? false
        return ChatTurnState.derive(
            isBusy: isBusy,
            hasPendingHitl: pendingHitl != nil,
            isCancelling: isCancelling,
            turnHadError: turnHadError,
            hasStreamedContent: hasContent
        )
    }

    /// Header avatar/capsule state, derived from turn state only —
    /// this expert's own phase, never a dispatch/routing state.
    /// Priority: HITL wait > reconnecting > executing/thinking >
    /// transient done/error > idle.
    var avatarMood: AvatarMood {
        if pendingHitl != nil {
            return .waitingConfirmation
        }
        if socket != nil && !isSocketConnected {
            return .reconnecting
        }
        if isBusy {
            if let tool = messages.last(where: { $0.isStreaming })?
                .tools.last(where: { $0.resultText == nil }) {
                return .executing(toolName: tool.name)
            }
            return .thinking
        }
        return transientMood ?? .idle
    }

    /// One line of plain language under the expert name in the
    /// navigation bar. Base priority follows `avatarMood` (HITL >
    /// reconnect > busy > transient) so the dot never contradicts
    /// the words; the cancelling / local-unlock / stall lines have
    /// no mood of their own and simply read over the busy or idle
    /// dot, adding context the dot cannot encode.
    var statusText: String {
        if pendingHitl != nil {
            return "等待你的确认"
        }
        if socket != nil && !isSocketConnected {
            return "连接中断，重连中"
        }
        if isCancelling {
            return "正在停止…"
        }
        if isBusy {
            if let streaming = messages.last(where: { $0.isStreaming }),
               let tool = streaming.tools.last(where: { $0.resultText == nil }) {
                return "正在执行 \(tool.name)"
            }
            let streaming = messages.last(where: { $0.isStreaming })
            let hasContent = streaming.map {
                !$0.text.isEmpty || !$0.reasoning.isEmpty
            } ?? false
            if queuedCount > 0 {
                return hasContent
                    ? "回复中 · 排队 \(queuedCount) 条"
                    : "思考中 · 排队 \(queuedCount) 条"
            }
            return hasContent ? "正在回复…" : "思考中…"
        }
        if forceUnlocked {
            return queuedCount > 0
                ? "已本地解锁 · 排队 \(queuedCount) 条暂停"
                : "已本地解锁"
        }
        if isStalled {
            return "长时间无响应"
        }
        switch transientMood {
        case .done:
            return "已完成"
        case .error:
            return "出错了"
        default:
            break
        }
        return "空闲"
    }

    private func showTransientMood(_ mood: AvatarMood) {
        transientMoodTask?.cancel()
        transientMood = mood
        transientMoodTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.transientMood = nil
        }
    }

    private func clearTransientMood() {
        transientMoodTask?.cancel()
        transientMoodTask = nil
        transientMood = nil
    }

    // MARK: - Lifecycle

    func start() async {
        guard !didStart else { return }
        didStart = true
        connectSocket()
        startConnectionPoll()
        Task { await loadModelCatalog() }
        Task { await loadUploadLimit() }
        await loadHistory()
        socket?.subscribe(threadId: thread.threadId)
        markRead()
    }

    func stop() {
        flushStreamBuffers()
        cancelTimeoutTask?.cancel()
        cancelTimeoutTask = nil
        isCancelling = false
        cancelUnconfirmed = false
        isStalled = false
        connectionPollTask?.cancel()
        connectionPollTask = nil
        clearTransientMood()
        frameTask?.cancel()
        frameTask = nil
        socket?.disconnect()
        socket = nil
        didStart = false
    }

    /// Creates a fresh thread for this expert. Returns the new thread's
    /// summary so the owner can switch the page to it; nil when there
    /// is no session or the server refused.
    func createThread() async -> ThreadSummary? {
        guard let api else { return nil }
        do {
            let created = try await api.createThread(agentId: agent.agentId)
            return created.asSummary()
        } catch let error as APIError {
            errorMessage = error.displayMessage
            return nil
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Latest threads of this expert, for the thread switcher. The
    /// raw bytes are cached on success; on failure nil is returned
    /// and the error surfaces through `errorMessage` — the caller
    /// decides whether to fall back to `cachedThreads()`.
    func fetchThreads() async -> [ThreadSummary]? {
        guard let api else { return nil }
        let path = APIClient.agentPath(agent.agentId) + "/threads"
        do {
            let data = try await api.requestData(
                method: "GET", path: path,
                query: [URLQueryItem(name: "limit", value: "50")]
            )
            guard let threads = try? JSONDecoder().decode(
                [ThreadSummary].self, from: data)
            else {
                throw APIError(
                    status: 0, code: "DECODE",
                    message: "服务器返回了无法识别的数据")
            }
            // Cancelled view task (back-out / sign-out teardown):
            // skip the write, see fetchHistory. The departing actor
            // rejects the write itself once invalidated.
            if !Task.isCancelled {
                await cache?.save(
                    key: CacheKey.threads(agentId: agent.agentId),
                    data: data)
            }
            return threads
        } catch let error as APIError {
            errorMessage = error.displayMessage
            return nil
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Cached thread list, decoded through the same pipeline. The
    /// drawer shows this instantly while `fetchThreads` refreshes.
    func cachedThreads() async -> [ThreadSummary]? {
        guard let cache,
              let data = await cache.load(
                key: CacheKey.threads(agentId: agent.agentId)),
            let threads = try? JSONDecoder().decode(
                [ThreadSummary].self, from: data)
        else { return nil }
        return threads
    }

    private func connectSocket() {
        guard let api else { return }
        // Weak api, not the session: a sign-in that replaces the
        // client must not leak the new token into this old socket.
        let socket = ChatSocket(baseURL: api.baseURL, agentId: agent.agentId) { [weak api] in
            api?.token ?? ""
        }
        self.socket = socket
        socket.onStateChange = { [weak self] state in
            self?.connectionState = state
            self?.isSocketConnected = state == .connected
        }
        socket.onReconnect = { [weak self] in
            self?.resyncAfterReconnect()
        }
        socket.onReconnectFailure = { [weak self] attempt in
            self?.session?.channelMonitor.noteSocketReconnectFailure(attempt: attempt)
        }
        socket.connect()
        frameTask = Task { [weak self] in
            for await frame in socket.frames {
                guard let self, !Task.isCancelled else { return }
                self.handle(frame)
            }
        }
    }

    private func startConnectionPoll() {
        connectionPollTask?.cancel()
        connectionPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                let connected = self.socket?.isConnected ?? true
                if connected != self.isSocketConnected {
                    self.isSocketConnected = connected
                }
                let stalled = TurnWatchdog.isStalled(
                    isBusy: self.isBusy,
                    hasPendingHitl: self.pendingHitl != nil,
                    lastFrameAt: self.lastFrameAt,
                    now: Date()
                )
                if stalled != self.isStalled {
                    self.isStalled = stalled
                }
            }
        }
    }

    /// Reconnect recovery: the socket already re-subscribed (its
    /// turn_status reply calibrates busy); sync the newest history
    /// page too, merging instead of replacing local state. A queued
    /// turn only drains once the thread is confirmed idle — the
    /// original user_turn is never resent automatically.
    private func resyncAfterReconnect() {
        Task { await loadHistory() }
    }

    /// Foreground return: re-subscribe for a fresh turn_status and,
    /// when idle, refresh history. Safe to call repeatedly.
    func resync() {
        Task { await syncHistory() }
    }

    /// Explicit async sync entry point for pull-to-refresh or user actions.
    func syncHistory() async {
        socket?.subscribe(threadId: thread.threadId)
        await loadHistory()
    }

    /// Watchdog banner action: turn_status + history sync. Never
    /// ends the turn locally, never resends anything.
    func refreshTurnStatus() {
        socket?.subscribe(threadId: thread.threadId)
        Task { await loadHistory() }
    }

    private func markRead() {
        guard let api else { return }
        let path = APIClient.threadPath(agentId: agent.agentId, threadId: thread.threadId) + "/read"
        Task { try? await api.sendVoid(method: "POST", path: path) }
    }

    // MARK: - History

    private var historyPath: String {
        APIClient.threadPath(agentId: agent.agentId, threadId: thread.threadId) + "/history"
    }

    private func fetchHistory(offset: Int) async throws -> HistoryPage {
        guard let api else {
            throw APIError(status: 0, code: "NO_SESSION", message: "未登录")
        }
        // history_loading: the server is still projecting this thread;
        // poll with its hint (clamped) instead of showing an empty chat.
        for _ in 0..<20 {
            // Raw bytes (not `send`) so the newest page can be cached
            // verbatim — reads then run through the same decoder.
            let data = try await api.requestData(
                method: "GET", path: historyPath,
                query: [
                    URLQueryItem(name: "limit", value: String(Self.pageLimit)),
                    URLQueryItem(name: "offset", value: String(offset)),
                ]
            )
            guard let page = try? JSONDecoder().decode(
                HistoryPage.self, from: data)
            else {
                throw APIError(
                    status: 0, code: "DECODE",
                    message: "服务器返回了无法识别的数据")
            }
            if !page.historyLoading {
                // Skip the write when the view's task was cancelled
                // (back-out / sign-out teardown): a dying fetch must
                // not resurrect data the sign-out just cleared.
                if offset == 0, !Task.isCancelled {
                    await cache?.save(
                        key: CacheKey.historyPage(
                            agentId: agent.agentId,
                            threadId: thread.threadId),
                        data: data)
                }
                return page
            }
            let hintMs = page.historyRetryAfterMs ?? 1500
            let clampedMs = min(max(hintMs, 500), 5000)
            try await Task.sleep(nanoseconds: UInt64(clampedMs) * 1_000_000)
        }
        throw APIError(status: 0, code: "HISTORY_LOADING", message: "历史记录加载超时，请重试。")
    }

    /// The newest cached page, decoded the same way as the network
    /// response. A contract change makes this nil — the cache is
    /// ignored, never misread.
    private func cachedNewestPage() async -> HistoryPage? {
        guard let cache,
              let data = await cache.load(
                key: CacheKey.historyPage(
                    agentId: agent.agentId,
                    threadId: thread.threadId)),
            let page = try? JSONDecoder().decode(
                HistoryPage.self, from: data)
        else { return nil }
        return page
    }

    func loadHistory() async {
        // Cold open only: show the cached newest page instantly, then
        // let the network refresh below replace it. Later refreshes
        // (turn end, reconnect, foreground) already have messages and
        // skip this.
        var usedCache = false
        if messages.isEmpty, let cached = await cachedNewestPage() {
            applyNewestPage(cached, fromCache: true)
            usedCache = true
        }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        do {
            let page = try await fetchHistory(offset: 0)
            applyNewestPage(page)
        } catch let error as APIError {
            errorMessage = error.displayMessage
            dropStalePagination(usedCache: usedCache)
        } catch {
            errorMessage = error.localizedDescription
            dropStalePagination(usedCache: usedCache)
        }
    }

    /// The live refresh failed while cached messages are on screen:
    /// the cached pagination state (offsets counted against a
    /// possibly-grown thread) cannot be trusted, so the pager hides
    /// instead of fetching from a stale offset that could skip rows.
    /// A later successful refresh restores real pagination.
    private func dropStalePagination(usedCache: Bool) {
        guard usedCache else { return }
        hasMoreHistory = false
    }

    private func applyNewestPage(_ page: HistoryPage, fromCache: Bool = false) {
        loadedHistoryIDs = Set(page.messages.map { $0.stableID })
        let history = Self.displayMessages(from: page.messages)
        // Cached pages can carry stale turn/HITL state — only the
        // live response may mark the thread busy, keep a streaming
        // bubble alive or raise a HITL.
        let turnActive = fromCache ? false : page.turnActive
        // Merge, never wholesale-replace: local queued / sending /
        // failed bubbles and a live streaming bubble survive a
        // history refresh (turn end, reconnect, foreground).
        let keepStreaming = turnActive || isBusy
        messages = Self.mergeNewest(
            history: history, local: messages, keepStreaming: keepStreaming
        )
        if let streamingMessageID,
           !messages.contains(where: { $0.id == streamingMessageID }) {
            self.streamingMessageID = nil
        }
        hasMoreHistory = page.hasMore
        nextOffset = Self.pageLimit
        if turnActive {
            markBusyFromServer()
            ensureStreamingMessage()
        }
        if !fromCache,
           let hitl = page.hitlPending, !hitl.pendingId.isEmpty,
           !answeredHitlIds.contains(hitl.pendingId) {
            pendingHitl = hitl
            isBusy = true
        }
    }

    /// Newest history page + local-only messages. A local user
    /// bubble is dropped only when history already carries it
    /// (matched by id, or — for a sent bubble — by identical text
    /// with no attachments, since the server assigns its own id);
    /// queued and failed bubbles are always kept. Order: history
    /// first, then kept locals in their original order.
    nonisolated static func mergeNewest(
        history: [DisplayMessage],
        local: [DisplayMessage],
        keepStreaming: Bool
    ) -> [DisplayMessage] {
        let historyIds = Set(history.map { $0.id })
        var historyUserTexts: [String: Int] = [:]
        for message in history where message.isUser {
            historyUserTexts[message.text, default: 0] += 1
        }
        var kept: [DisplayMessage] = []
        for message in local {
            if historyIds.contains(message.id) {
                continue
            }
            if message.isStreaming {
                if keepStreaming {
                    kept.append(message)
                }
                continue
            }
            guard message.isUser else { continue }
            if message.isQueued || message.sendFailed
                || message.sendState == .queued
                || message.sendState == .failed {
                kept.append(message)
                continue
            }
            // Sent/sending local bubble: drop when history has the
            // same text (consume one match per bubble so identical
            // repeated sends are not over-merged).
            if message.attachments.isEmpty,
               let count = historyUserTexts[message.text], count > 0 {
                historyUserTexts[message.text] = count - 1
                continue
            }
            kept.append(message)
        }
        return history + kept
    }

    func loadEarlier() async {
        guard hasMoreHistory, !isLoadingHistory else { return }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        do {
            let page = try await fetchHistory(offset: nextOffset)
            // Every stored row counts toward limit, so advance by limit,
            // never by messages.count. Overlap is dropped by stable id.
            nextOffset += Self.pageLimit
            hasMoreHistory = page.hasMore
            let fresh = page.messages.filter { !loadedHistoryIDs.contains($0.stableID) }
            for message in fresh {
                loadedHistoryIDs.insert(message.stableID)
            }
            let existingIds = Set(messages.map { $0.id })
            let earlier = Self.displayMessages(from: fresh)
                .filter { !existingIds.contains($0.id) }
            messages = earlier + messages
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Converts stored rows into display bubbles: tool rows fold into the
    /// preceding assistant bubble.
    nonisolated static func displayMessages(from history: [HistoryMessage]) -> [DisplayMessage] {
        var result: [DisplayMessage] = []
        for message in history {
            if message.role == "tool" {
                for block in message.content {
                    if case .toolResult(let name, let id, let output, let errorCode) = block {
                        attachToolResult(
                            name: name, id: id, output: output,
                            isError: errorCode != nil, to: &result
                        )
                    }
                }
                continue
            }
            var display = DisplayMessage(
                id: message.stableID,
                role: message.role,
                text: "",
                reasoning: "",
                tools: [],
                attachments: [],
                isStreaming: false,
                errorText: message.status == "error" ? "这条回复出错了" : nil,
                date: message.timestamp
            )
            for block in message.content {
                switch block {
                case .text(let text):
                    display.text += text
                case .thinking(let thinking):
                    display.reasoning += thinking
                case .toolUse(let name, let id, let inputText):
                    display.tools.append(ToolCallDisplay(
                        id: id.isEmpty ? UUID().uuidString : id,
                        name: name, argsText: inputText,
                        resultText: nil, isError: false
                    ))
                case .toolResult(let name, let id, let output, let errorCode):
                    display.tools.append(ToolCallDisplay(
                        id: id.isEmpty ? UUID().uuidString : id,
                        name: name, argsText: "",
                        resultText: output, isError: errorCode != nil
                    ))
                case .file(let kind, let workspacePath, let filename, let mediaType):
                    display.attachments.append(AttachmentDisplay(
                        id: workspacePath + (filename ?? ""),
                        kind: kind,
                        filename: filename ?? workspacePath,
                        url: nil,
                        workspacePath: workspacePath.isEmpty ? nil : workspacePath,
                        mediaType: mediaType
                    ))
                case .unknown:
                    break
                }
            }
            for attachment in message.inboundAttachments {
                display.attachments.append(AttachmentDisplay(
                    id: (attachment.workspacePath ?? "") + attachment.filename,
                    kind: attachment.kind ?? "file",
                    filename: attachment.filename,
                    url: nil,
                    workspacePath: attachment.workspacePath,
                    mediaType: attachment.mediaType
                ))
            }
            // Skip empty assistant rows (pure tool scaffolding).
            if display.role != "user" && display.text.isEmpty
                && display.reasoning.isEmpty && display.tools.isEmpty
                && display.attachments.isEmpty && display.errorText == nil {
                continue
            }
            result.append(display)
        }
        return result
    }

    private nonisolated static func attachToolResult(
        name: String, id: String, output: String, isError: Bool,
        to messages: inout [DisplayMessage]
    ) {
        if let messageIndex = messages.lastIndex(where: { $0.role != "user" }) {
            if let toolIndex = messages[messageIndex].tools.firstIndex(where: {
                (!id.isEmpty && $0.id == id) || ($0.name == name && $0.resultText == nil)
            }) {
                messages[messageIndex].tools[toolIndex].resultText = output
                messages[messageIndex].tools[toolIndex].isError = isError
                return
            }
            messages[messageIndex].tools.append(ToolCallDisplay(
                id: id.isEmpty ? UUID().uuidString : id,
                name: name, argsText: "", resultText: output, isError: isError
            ))
            return
        }
        messages.append(DisplayMessage(
            id: UUID().uuidString, role: "assistant", text: "", reasoning: "",
            tools: [ToolCallDisplay(
                id: id.isEmpty ? UUID().uuidString : id,
                name: name, argsText: "", resultText: output, isError: isError
            )],
            attachments: [], isStreaming: false, errorText: nil,
            date: Date()
        ))
    }

    // MARK: - Sending

    var hasReadyAttachments: Bool {
        pendingAttachments.contains { $0.status == .ready }
    }

    var hasUnreadyAttachments: Bool {
        pendingAttachments.contains { $0.status != .ready }
    }

    /// Uploads a picked file immediately; the chip shows progress and
    /// can be removed or retried before sending.
    func addAttachment(data: Data, filename: String, mediaType: String) {
        if let message = Self.uploadRejectionMessage(
            dataBytes: data.count, maxUploadBytes: maxUploadBytes
        ) {
            errorMessage = message
            return
        }
        let pending = PendingAttachment(
            id: UUID().uuidString, filename: filename,
            mediaType: mediaType, data: data, status: .uploading, uploaded: nil
        )
        pendingAttachments.append(pending)
        Task { await upload(pendingId: pending.id) }
    }

    func retryAttachment(id: String) {
        guard let index = pendingAttachments.firstIndex(where: { $0.id == id }) else {
            return
        }
        pendingAttachments[index].status = .uploading
        Task { await upload(pendingId: id) }
    }

    func removeAttachment(id: String) {
        pendingAttachments.removeAll { $0.id == id }
    }

    private func upload(pendingId: String) async {
        guard let api,
              let pending = pendingAttachments.first(where: { $0.id == pendingId }) else {
            return
        }
        do {
            let result: UploadResult = try await api.uploadMultipart(
                path: APIClient.agentPath(agent.agentId) + "/upload",
                fieldName: "file",
                filename: pending.filename,
                mimeType: pending.mediaType,
                fileData: pending.data
            )
            if let index = pendingAttachments.firstIndex(where: { $0.id == pendingId }) {
                pendingAttachments[index].uploaded = TurnAttachment(upload: result)
                pendingAttachments[index].status = .ready
            }
        } catch let error as APIError {
            if let index = pendingAttachments.firstIndex(where: { $0.id == pendingId }) {
                pendingAttachments[index].status = .failed(error.displayMessage)
            }
        } catch {
            if let index = pendingAttachments.firstIndex(where: { $0.id == pendingId }) {
                pendingAttachments[index].status = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Upload size gate

    /// nil = 放行；非 nil = 拒选提示文案。纯函数供选择入口两处
    /// （文件读入内存前、附件入队前）与单测共用。
    nonisolated static func uploadRejectionMessage(
        dataBytes: Int, maxUploadBytes: Int?
    ) -> String? {
        guard let maxUploadBytes, maxUploadBytes > 0 else { return nil }
        guard dataBytes > maxUploadBytes else { return nil }
        let mb = max(maxUploadBytes / (1024 * 1024), 1)
        return "文件超过服务端上传限制 \(mb) MB，未添加。"
    }

    private struct UploadSettingsReply: Decodable {
        var maxUploadMB: Int?
        enum CodingKeys: String, CodingKey {
            case maxUploadMB = "max_upload_mb"
        }
    }

    /// 请求失败静默保持 nil（fail-open）：能力判定口径一致，
    /// 网络错误不当作「服务端不支持」，超限最终由服务端兜底拒绝。
    func loadUploadLimit() async {
        guard let api else { return }
        guard let reply: UploadSettingsReply = try? await api.send(
            method: "GET", path: "/api/settings/upload", timeout: 4
        ), let mb = reply.maxUploadMB, mb > 0 else {
            return
        }
        maxUploadBytes = mb * 1024 * 1024
    }

    func send(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = pendingAttachments.compactMap { $0.uploaded }
        guard canCompose, !hasUnreadyAttachments,
              !trimmed.isEmpty || !attachments.isEmpty else { return }
        let localDataByPath = Dictionary(
            pendingAttachments.compactMap { pending -> (String, Data)? in
                guard let uploaded = pending.uploaded else { return nil }
                return (uploaded.workspacePath, pending.data)
            },
            uniquingKeysWith: { first, _ in first }
        )
        pendingAttachments = []
        if canSend {
            deliver(text: trimmed, attachments: attachments, localDataByPath: localDataByPath)
        } else {
            enqueue(text: trimmed, attachments: attachments, localDataByPath: localDataByPath)
        }
    }

    private func enqueue(
        text: String,
        attachments: [TurnAttachment],
        localDataByPath: [String: Data]
    ) {
        let messageId = "local-" + UUID().uuidString
        let displays = attachments.map { attachment in
            AttachmentDisplay(
                id: attachment.id, kind: attachment.kind,
                filename: attachment.filename, url: attachment.url,
                workspacePath: attachment.workspacePath,
                mediaType: attachment.mediaType,
                localData: attachment.isImage ? localDataByPath[attachment.workspacePath] : nil
            )
        }
        messages.append(DisplayMessage(
            id: messageId, role: "user", text: text,
            reasoning: "", tools: [], attachments: displays,
            isStreaming: false, errorText: nil, isQueued: true,
            sendState: .queued, date: Date()
        ))
        sentPayloads[messageId] = (text: text, attachments: attachments)
        queuedTurns.append((messageId: messageId, text: text,
                            attachments: attachments,
                            localDataByPath: localDataByPath))
        queuedCount = queuedTurns.count
    }

    /// Sends the next queued turn once the thread is free. Called on
    /// every busy -> idle transition; one at a time, in order.
    private func drainQueue() {
        guard !isDrainingQueue, canSend, !queuedTurns.isEmpty else { return }
        isDrainingQueue = true
        defer { isDrainingQueue = false }
        let next = queuedTurns.removeFirst()
        queuedCount = queuedTurns.count
        if let index = messages.firstIndex(where: { $0.id == next.messageId }) {
            messages[index].isQueued = false
        }
        deliver(text: next.text, attachments: next.attachments,
                localDataByPath: next.localDataByPath,
                existingMessageId: next.messageId)
    }

    /// Removes a still-queued message before it is sent.
    func cancelQueued(messageId: String) {
        guard let index = queuedTurns.firstIndex(where: { $0.messageId == messageId })
        else { return }
        queuedTurns.remove(at: index)
        queuedCount = queuedTurns.count
        messages.removeAll { $0.id == messageId }
        sentPayloads[messageId] = nil
    }

    private func deliver(
        text: String,
        attachments: [TurnAttachment],
        localDataByPath: [String: Data] = [:],
        existingMessageId: String? = nil
    ) {
        let messageId = existingMessageId ?? ("local-" + UUID().uuidString)
        let displays = attachments.map { attachment in
            AttachmentDisplay(
                id: attachment.id, kind: attachment.kind,
                filename: attachment.filename, url: attachment.url,
                workspacePath: attachment.workspacePath,
                mediaType: attachment.mediaType,
                localData: attachment.isImage ? localDataByPath[attachment.workspacePath] : nil
            )
        }
        if let index = messages.firstIndex(where: { $0.id == messageId }) {
            messages[index].sendFailed = false
            messages[index].errorText = nil
            messages[index].isQueued = false
            messages[index].sendState = .sending
        } else {
            messages.append(DisplayMessage(
                id: messageId, role: "user", text: text,
                reasoning: "", tools: [], attachments: displays,
                isStreaming: false, errorText: nil, sendState: .sending,
                date: Date()
            ))
        }
        sentPayloads[messageId] = (text: text, attachments: attachments)
        pendingEcho = PendingUserEcho(localID: messageId, text: text)
        lastFrameAt = Date()
        isStalled = false
        turnHadError = false
        clearTransientMood()
        isBusy = true
        ensureStreamingMessage()
        if socket == nil {
            connectSocket()
            socket?.subscribe(threadId: thread.threadId)
        }
        let sent = socket?.sendUserTurn(
            text: text,
            threadId: thread.threadId,
            clientPendingId: messageId,
            attachments: attachments,
            model: selectedModelRef == agent.defaultModel ? nil : selectedModelRef,
            reasoningMode: reasoningMode,
            conversationMode: conversationMode
        ) ?? false
        if !sent {
            markSendFailed(messageId: messageId)
        }
    }

    private func markSendFailed(messageId: String) {
        finishStreaming()
        isBusy = false
        showTransientMood(.error)
        pendingEcho = nil
        if let index = messages.firstIndex(where: { $0.id == messageId }) {
            messages[index].sendFailed = true
            messages[index].sendState = .failed
        }
    }

    /// Resends a failed local user message with its attachments.
    /// Guarded by canSend + sendFailed so a double tap cannot
    /// submit the same turn twice; the same client_pending_id
    /// (the local message id) is reused on retry.
    func resend(messageId: String) {
        guard canSend, let payload = sentPayloads[messageId],
              messages.first(where: { $0.id == messageId })?.sendFailed == true
        else { return }
        deliver(
            text: payload.text, attachments: payload.attachments,
            existingMessageId: messageId
        )
    }

    // MARK: - Model & modes

    func loadModelCatalog() async {
        guard let api else { return }
        do {
            let models: [ResolvedModel] = try await api.send(
                method: "GET", path: "/api/providers/resolved"
            )
            modelCatalog = models.filter {
                !$0.providerName.isEmpty && !$0.model.isEmpty
            }
        } catch let error as APIError where error.isMissingEndpoint {
            modelCatalog = nil
        } catch {
            modelCatalog = nil
        }
        modelCatalogLoaded = true
    }

    var modelPickerUnsupported: Bool {
        modelCatalogLoaded && modelCatalog == nil
    }

    var modelPickerAvailable: Bool {
        guard let modelCatalog, !modelCatalog.isEmpty else { return false }
        return !agent.agentId.hasPrefix("bridge:") && agent.kind != "managed"
    }

    var selectedModelName: String {
        guard let selectedModelRef else { return "自动" }
        if let match = modelCatalog?.first(where: { $0.ref == selectedModelRef }) {
            return match.displayName
        }
        let parts = selectedModelRef.split(separator: "/", maxSplits: 1)
        return parts.count == 2 ? String(parts[1]) : selectedModelRef
    }

    func selectModel(ref: String?) {
        selectedModelRef = ref
        patchThread(fields: ["model_ref": ref.map(JSONValue.string) ?? .null])
    }

    func selectConversationMode(_ mode: String) {
        conversationMode = mode
        patchThread(fields: ["conversation_mode": .string(mode)])
    }

    func selectReasoningMode(_ mode: String) {
        reasoningMode = mode
        patchThread(fields: ["reasoning_mode": .string(mode)])
    }

    private func patchThread(fields: [String: JSONValue]) {
        guard let api,
              let bodyData = try? JSONEncoder().encode(JSONValue.object(fields)) else {
            return
        }
        let path = APIClient.threadPath(agentId: agent.agentId, threadId: thread.threadId)
        Task { [weak self] in
            do {
                let _: ThreadSummary = try await api.send(
                    method: "PATCH", path: path, bodyData: bodyData
                )
            } catch let error as APIError {
                self?.errorMessage = error.displayMessage
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    /// Stop with an escalation ladder so a lost frame or ignored
    /// cancel never wedges the thread in "executing": WS + HTTP
    /// cancel now, re-subscribe at 3 s, both again at 8 s, at 15 s
    /// cancelling clears into `cancelUnconfirmed` for retry /
    /// force-unlock. See CancelEscalation.
    func stopTurn() {
        guard isBusy || forceUnlocked, !isCancelling else { return }
        isCancelling = true
        cancelUnconfirmed = false
        if forceUnlocked {
            forceUnlocked = false
            isBusy = true
        }
        sendCancel()
        cancelTimeoutTask?.cancel()
        cancelTimeoutTask = Task { [weak self] in
            let started = Date()
            var resubscribed = false
            var retried = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled else { return }
                switch CancelEscalation.dueStep(
                    elapsed: Date().timeIntervalSince(started),
                    isBusy: self.isBusy,
                    isCancelling: self.isCancelling,
                    resubscribed: resubscribed,
                    retried: retried
                ) {
                case .resubscribe:
                    resubscribed = true
                    self.socket?.subscribe(threadId: self.thread.threadId)
                    Task { await self.loadHistory() }
                case .retryCancel:
                    retried = true
                    self.sendCancel()
                case .giveUp:
                    self.isCancelling = false
                    self.cancelUnconfirmed = true
                    return
                case nil:
                    if !self.isCancelling || !self.isBusy { return }
                }
            }
        }
    }

    /// WS + HTTP cancel together. HTTP `{cancelled:false}` means
    /// no live turn server-side: calibrate via turn_status.
    private func sendCancel() {
        socket?.cancel(threadId: thread.threadId)
        guard let api else { return }
        let path = APIClient.threadPath(
            agentId: agent.agentId, threadId: thread.threadId) + "/cancel"
        let threadId = thread.threadId
        Task { [weak self] in
            struct CancelReply: Decodable { var cancelled: Bool? }
            if let reply: CancelReply = try? await api.send(
                method: "POST", path: path
            ), reply.cancelled == false {
                self?.socket?.subscribe(threadId: threadId)
            }
        }
    }

    /// Local-only escape after unconfirmed stop / stall: clears
    /// busy + cancelling, syncs history, holds the send queue
    /// because the server may still be executing. Queued messages
    /// release only on explicit confirmation or proven idle.
    func forceUnlock() {
        guard cancelUnconfirmed || isStalled else { return }
        cancelTimeoutTask?.cancel()
        cancelTimeoutTask = nil
        isCancelling = false
        cancelUnconfirmed = false
        isStalled = false
        // Hold queue before busy drops so didSet drain cannot fire
        // into a possibly-live server turn.
        forceUnlocked = true
        finishStreaming()
        isBusy = false
        socket?.subscribe(threadId: thread.threadId)
        Task { await loadHistory() }
    }

    func confirmSendQueuedAfterForceUnlock() {
        guard forceUnlocked else { return }
        forceUnlocked = false
        drainQueue()
    }

    /// Server proved idle: release all stop holds, drain queue.
    private func confirmIdleFromServer() {
        clearCancelling()
        cancelUnconfirmed = false
        isStalled = false
        let wasForceUnlocked = forceUnlocked
        forceUnlocked = false
        if wasForceUnlocked && !isBusy {
            drainQueue()
        }
    }

    /// Server busy truth, suppressed while force-unlocked so a
    /// turn_status active cannot re-lock the escaped UI; the held
    /// queue still prevents double submission, stop stays usable.
    private func markBusyFromServer() {
        if !forceUnlocked {
            isBusy = true
        }
    }

    private func clearCancelling() {
        isCancelling = false
        cancelTimeoutTask?.cancel()
        cancelTimeoutTask = nil
    }

    // MARK: - HITL

    func answerHitl(decisions: [HitlDecision]) async {
        guard let hitl = pendingHitl, let api, !isAnsweringHitl else { return }
        isAnsweringHitl = true
        defer { isAnsweringHitl = false }
        // The pause is resolved server-side once streaming starts; the
        // card must not be answerable twice.
        pendingHitl = nil
        if !hitl.pendingId.isEmpty {
            answeredHitlIds.insert(hitl.pendingId)
        }
        turnHadError = false
        clearTransientMood()
        lastFrameAt = Date()
        isStalled = false
        isBusy = true
        ensureStreamingMessage()
        do {
            let stream = api.hitlResumeStream(
                agentId: agent.agentId,
                threadId: thread.threadId,
                decisions: decisions,
                pendingId: hitl.pendingId.isEmpty ? nil : hitl.pendingId
            )
            for try await frame in stream {
                handle(frame)
            }
        } catch {
            // A broken stream does not stop the turn; reload history to
            // see where it landed instead of offering the card again.
            errorMessage = "连接中断，已刷新对话。"
            await loadHistory()
        }
    }

    // MARK: - Frame handling

    private func ensureStreamingMessage() {
        if let streamingMessageID,
           messages.contains(where: { $0.id == streamingMessageID }) {
            return
        }
        let id = "stream-" + UUID().uuidString
        streamingMessageID = id
        messages.append(DisplayMessage(
            id: id, role: "assistant", text: "", reasoning: "",
            tools: [], attachments: [], isStreaming: true, errorText: nil,
            date: Date()
        ))
    }

    private func updateStreaming(_ mutate: (inout DisplayMessage) -> Void) {
        ensureStreamingMessage()
        guard let streamingMessageID,
              let index = messages.firstIndex(where: { $0.id == streamingMessageID }) else {
            return
        }
        mutate(&messages[index])
    }

    private func finishStreaming() {
        flushStreamBuffers()
        if let streamingMessageID,
           let index = messages.firstIndex(where: { $0.id == streamingMessageID }) {
            messages[index].isStreaming = false
            // Drop a bubble that never received anything.
            let message = messages[index]
            if message.text.isEmpty && message.reasoning.isEmpty
                && message.tools.isEmpty && message.attachments.isEmpty
                && message.errorText == nil {
                messages.remove(at: index)
            }
        }
        streamingMessageID = nil
    }

    /// Buffers one streamed chunk and publishes it on the coalescing
    /// schedule described at `pendingTextBuffer`.
    private func bufferStream(text: String = "", reasoning: String = "") {
        if transientMood == .error {
            turnHadError = false
            clearTransientMood()
        }
        pendingTextBuffer += text
        pendingReasoningBuffer += reasoning
        ensureStreamingMessage()
        let elapsed = Date().timeIntervalSince(lastStreamFlushAt)
        if elapsed >= Self.streamCoalesceInterval {
            flushStreamBuffers()
        } else if streamFlushTask == nil {
            let remaining = Self.streamCoalesceInterval - elapsed
            streamFlushTask = Task { [weak self] in
                try? await Task.sleep(
                    nanoseconds: UInt64(remaining * 1_000_000_000)
                )
                guard !Task.isCancelled else { return }
                self?.flushStreamBuffers()
            }
        }
    }

    /// Publishes buffered stream text now. Safe to call anytime;
    /// a no-op when nothing is buffered.
    private func flushStreamBuffers() {
        streamFlushTask?.cancel()
        streamFlushTask = nil
        guard !pendingTextBuffer.isEmpty || !pendingReasoningBuffer.isEmpty else {
            return
        }
        let text = pendingTextBuffer
        let reasoning = pendingReasoningBuffer
        pendingTextBuffer = ""
        pendingReasoningBuffer = ""
        lastStreamFlushAt = Date()
        updateStreaming { message in
            message.text += text
            message.reasoning += reasoning
        }
    }

    func handle(_ frame: ServerFrame) {
        switch frame {
        case .pong, .unknown, .dashboardPush:
            break
        default:
            lastFrameAt = Date()
            if isStalled { isStalled = false }
        }
        // Any non-stream frame (tool call, HITL, turn end, error…)
        // must observe all text streamed before it, in order.
        switch frame {
        case .token(_, _), .reasoning(_, _):
            break
        default:
            flushStreamBuffers()
        }
        switch frame {
        case .token(let content, let threadId):
            guard isForThisThread(threadId), !streamClosed else { return }
            markBusyFromServer()
            bufferStream(text: content)
        case .reasoning(let content, let threadId):
            guard isForThisThread(threadId), !streamClosed else { return }
            markBusyFromServer()
            bufferStream(reasoning: content)
        case .toolCallChunk(let name, let args, let index, let displayName, let threadId):
            guard isForThisThread(threadId) else { return }
            markBusyFromServer()
            let toolName = displayName ?? name
            updateStreaming { message in
                if let toolIndex = message.tools.firstIndex(where: {
                    $0.id == "chunk-\(index)" && $0.resultText == nil
                }) {
                    message.tools[toolIndex].argsText += args
                    if message.tools[toolIndex].name == "tool" {
                        message.tools[toolIndex].name = toolName
                    }
                } else {
                    message.tools.append(ToolCallDisplay(
                        id: "chunk-\(index)", name: toolName, argsText: args,
                        resultText: nil, isError: false
                    ))
                }
            }
        case .toolResult(let name, let outputText, let threadId):
            guard isForThisThread(threadId) else { return }
            updateStreaming { message in
                if let toolIndex = message.tools.firstIndex(where: {
                    $0.resultText == nil && ($0.name == name || message.tools.count == 1)
                }) {
                    message.tools[toolIndex].resultText = outputText
                } else if let toolIndex = message.tools.firstIndex(where: { $0.resultText == nil }) {
                    message.tools[toolIndex].resultText = outputText
                } else {
                    message.tools.append(ToolCallDisplay(
                        id: UUID().uuidString, name: name, argsText: "",
                        resultText: outputText, isError: false
                    ))
                }
            }
        case .attachment(let kind, let url, let filename, let mimeType, let path, let threadId):
            guard isForThisThread(threadId) else { return }
            updateStreaming { message in
                message.attachments.append(AttachmentDisplay(
                    id: UUID().uuidString, kind: kind,
                    filename: filename ?? path ?? "附件", url: url,
                    workspacePath: path, mediaType: mimeType
                ))
            }
        case .hitlRequired(let request, let threadId):
            guard isForThisThread(threadId) else { return }
            clearTransientMood()
            pendingHitl = request
            markBusyFromServer()
            finishStreaming()
        case .user(let content, let threadId, let clientPendingId, let messageId):
            guard isForThisThread(threadId) else { return }
            // Echo of this device's pending send: an explicit
            // client_pending_id wins; only then may a normalised
            // text match stand in (older servers send no ids).
            if let echo = pendingEcho,
               echo.matches(
                    content: content,
                    clientID: clientPendingId,
                    serverID: messageId) {
                pendingEcho = nil
                // Adopt the server's message id so a later history
                // page carrying the same row cannot duplicate us.
                if let messageId, !messageId.isEmpty,
                   let index = messages.firstIndex(where: { $0.id == echo.localID }) {
                    if messages.contains(where: { $0.id == messageId }) {
                        messages.remove(at: index)
                    } else {
                        messages[index].id = messageId
                    }
                }
                markPendingEchoSent(echoId: echo.localID)
                return
            }
            // Another device's message (or a resend of one): the
            // server id keeps duplicate frames and history one row.
            if let messageId, !messageId.isEmpty,
               messages.contains(where: { $0.id == messageId }) {
                return
            }
            if !content.isEmpty {
                messages.append(DisplayMessage(
                    id: messageId ?? ("echo-" + UUID().uuidString),
                    role: "user", text: content,
                    reasoning: "", tools: [], attachments: [],
                    isStreaming: false, errorText: nil, date: Date()
                ))
            }
        case .turnStarted(_, let threadId), .turnResumed(let threadId):
            guard isForThisThread(threadId) else { return }
            streamClosed = false
            markPendingEchoSent()
            turnHadError = false
            clearTransientMood()
            markBusyFromServer()
            ensureStreamingMessage()
        case .done(let hitlPaused, let threadId):
            guard isForThisThread(threadId) else { return }
            if hitlPaused {
                finishStreaming()
            }
            // Busy clears on turn.ended, not here.
        case .turnEnded(_, _, let threadId):
            guard isForThisThread(threadId) else { return }
            confirmIdleFromServer()
            let wasBusy = isBusy
            finishStreaming()
            if pendingHitl == nil {
                isBusy = false
                if wasBusy {
                    showTransientMood(turnHadError ? .error : .done)
                }
            }
            pendingEcho = nil
            streamClosed = true
            markRead()
            // The stored prompt+answer now exist; refresh the newest page
            // unless the user paged deep into history.
            if nextOffset <= Self.pageLimit {
                Task { await loadHistory() }
            }
        case .turnStatus(let active, let threadId):
            guard isForThisThread(threadId) else { return }
            if active {
                streamClosed = false
                markBusyFromServer()
                ensureStreamingMessage()
            } else if pendingHitl == nil {
                confirmIdleFromServer()
                finishStreaming()
                isBusy = false
                streamClosed = true
                pendingEcho = nil
            }
        case .error(let message, _, let threadId):
            guard isForThisThread(threadId) else { return }
            turnHadError = true
            showTransientMood(.error)
            let streamingEmpty = streamingMessageID.flatMap { id in
                messages.first(where: { $0.id == id })
            }.map { $0.text.isEmpty && $0.tools.isEmpty } ?? true
            updateStreaming { $0.errorText = message }
            errorMessage = message
            if streamingEmpty,
               let lastUser = messages.last(where: { $0.isUser }),
               sentPayloads[lastUser.id] != nil {
                if let index = messages.firstIndex(where: { $0.id == lastUser.id }) {
                    messages[index].sendFailed = true
                }
            }
        case .threadTitle(let title, let threadId):
            guard isForThisThread(threadId) else { return }
            if !title.isEmpty {
                threadTitle = title
            }
        case .pong, .unknown, .dashboardPush, .deviceToolCall:
            break
        }
    }

    /// The turn started: the bubble is on the wire, but the echo
    /// match window stays open until the echo frame or turn end.
    private func markPendingEchoSent() {
        guard let echo = pendingEcho else { return }
        markPendingEchoSent(echoId: echo.localID)
    }

    private func markPendingEchoSent(echoId: String) {
        if let index = messages.firstIndex(where: { $0.id == echoId }) {
            messages[index].sendState = .sent
        }
    }

    private func isForThisThread(_ threadId: String?) -> Bool {
        guard let threadId, !threadId.isEmpty else { return true }
        return threadId == thread.threadId
    }
}
