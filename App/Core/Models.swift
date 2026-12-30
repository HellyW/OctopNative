import Foundation

// MARK: - Flexible JSON value

/// Tolerant JSON tree for payloads whose shape we only display (tool args,
/// tool output, HITL args). Unknown fields anywhere else are ignored by
/// Codable synthesis / custom decoders below.
indirect enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    /// Human-readable rendering for tool cards.
    var displayText: String {
        switch self {
        case .null:
            return ""
        case .bool(let value):
            return value ? "true" : "false"
        case .number(let value):
            if value == value.rounded() && abs(value) < 1e15 {
                return String(Int64(value))
            }
            return String(value)
        case .string(let value):
            return value
        case .array, .object:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(self),
               let text = String(data: data, encoding: .utf8) {
                return text
            }
            return ""
        }
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }
}

// MARK: - Tolerant decoding helpers

enum FlexibleDecode {
    static func string<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> String? {
        if let value = try? container.decodeIfPresent(String.self, forKey: key) {
            return value
        }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
            return String(value)
        }
        return nil
    }

    static func int<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Int? {
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) {
            return Int(value)
        }
        if let value = try? container.decodeIfPresent(String.self, forKey: key) {
            return Int(value)
        }
        return nil
    }

    static func bool<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Bool? {
        if let value = try? container.decodeIfPresent(Bool.self, forKey: key) {
            return value
        }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
            return value != 0
        }
        return nil
    }

    /// Epoch seconds, epoch milliseconds, or an ISO-8601 string. `0` means
    /// "never" on thread rows and decodes to nil.
    static func date<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Date? {
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) {
            return date(fromEpoch: value)
        }
        if let value = try? container.decodeIfPresent(String.self, forKey: key) {
            if let number = Double(value) {
                return date(fromEpoch: number)
            }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let parsed = formatter.date(from: value) {
                return parsed
            }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: value)
        }
        return nil
    }

    static func date(fromEpoch value: Double) -> Date? {
        guard value > 0 else { return nil }
        // Values past ~2286 in seconds are really milliseconds.
        let seconds = value > 10_000_000_000 ? value / 1000 : value
        return Date(timeIntervalSince1970: seconds)
    }
}

// MARK: - Auth

struct OctopUser: Codable, Equatable, Hashable, Sendable {
    var id: String
    var username: String
    var role: String?
    var displayName: String?
    var locale: String?
    var permissions: [String]
    var hasPassword: Bool?
    var avatarIcon: String?
    var avatarURL: String?

    var displayTitle: String {
        if let displayName, !displayName.isEmpty { return displayName }
        return username
    }

    private enum CodingKeys: String, CodingKey {
        case id, username, role, locale, permissions
        case displayName = "display_name"
        case hasPassword = "has_password"
        case avatarIcon = "avatar_icon"
        case avatarURL = "avatar_url"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = FlexibleDecode.string(container, .id) ?? ""
        username = FlexibleDecode.string(container, .username) ?? ""
        role = FlexibleDecode.string(container, .role)
        displayName = FlexibleDecode.string(container, .displayName)
        locale = FlexibleDecode.string(container, .locale)
        permissions = (try? container.decodeIfPresent([String].self, forKey: .permissions)) ?? []
        hasPassword = FlexibleDecode.bool(container, .hasPassword)
        avatarIcon = FlexibleDecode.string(container, .avatarIcon)
        avatarURL = FlexibleDecode.string(container, .avatarURL)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(username, forKey: .username)
        try container.encodeIfPresent(role, forKey: .role)
        try container.encodeIfPresent(displayName, forKey: .displayName)
        try container.encodeIfPresent(locale, forKey: .locale)
        try container.encode(permissions, forKey: .permissions)
        try container.encodeIfPresent(hasPassword, forKey: .hasPassword)
        try container.encodeIfPresent(avatarIcon, forKey: .avatarIcon)
        try container.encodeIfPresent(avatarURL, forKey: .avatarURL)
    }
}

/// `POST /api/auth/login` and `POST /api/auth/mfa/verify` share this shape:
/// either a token payload or an MFA challenge.
struct LoginResponse: Decodable, Sendable {
    var accessToken: String?
    var tokenType: String?
    var expiresIn: Int?
    var user: OctopUser?
    var mfaRequired: Bool
    var mfaToken: String?
    var methods: [String]
    var userHint: String?

    private enum CodingKeys: String, CodingKey {
        case user, methods
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case mfaRequired = "mfa_required"
        case mfaToken = "mfa_token"
        case userHint = "user_hint"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = FlexibleDecode.string(container, .accessToken)
        tokenType = FlexibleDecode.string(container, .tokenType)
        expiresIn = FlexibleDecode.int(container, .expiresIn)
        user = try? container.decodeIfPresent(OctopUser.self, forKey: .user)
        mfaRequired = FlexibleDecode.bool(container, .mfaRequired) ?? false
        mfaToken = FlexibleDecode.string(container, .mfaToken)
        methods = (try? container.decodeIfPresent([String].self, forKey: .methods)) ?? []
        userHint = FlexibleDecode.string(container, .userHint)
    }
}

struct CaptchaConfig: Decodable, Sendable {
    var provider: String
    var siteKey: String?

    var isConfigured: Bool {
        let value = provider.trimmingCharacters(in: .whitespaces).lowercased()
        return !value.isEmpty && value != "none" && value != "disabled"
    }

    private enum CodingKeys: String, CodingKey {
        case provider
        case siteKey = "site_key"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = FlexibleDecode.string(container, .provider) ?? ""
        siteKey = FlexibleDecode.string(container, .siteKey)
    }
}

struct HealthStatus: Decodable, Sendable {
    var ok: Bool
    var setupRequired: Bool

    private enum CodingKeys: String, CodingKey {
        case ok
        case setupRequired = "setup_required"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = FlexibleDecode.bool(container, .ok) ?? false
        setupRequired = FlexibleDecode.bool(container, .setupRequired) ?? false
    }
}

// MARK: - Agents & threads

struct AgentSummary: Decodable, Equatable, Hashable, Identifiable, Sendable {
    var rowID: String
    var agentId: String
    var name: String
    var description: String?
    var kind: String?
    var state: String?
    var defaultModel: String?
    var iconName: String?
    var iconURL: String?
    var color: String?
    var welcomeMessage: String?
    var isShared: Bool
    var ownerUsername: String?
    var memberIds: [String]
    var unreadCount: Int
    var bridge: Bool

    var id: String { agentId }

    private enum CodingKeys: String, CodingKey {
        case id, name, description, kind, state, color, bridge
        case agentId = "agent_id"
        case defaultModel = "default_model"
        case iconName = "icon_name"
        case iconURL = "icon_url"
        case welcomeMessage = "welcome_message"
        case isShared = "is_shared"
        case ownerUsername = "owner_username"
        case memberIds = "member_ids"
        case unreadCount = "unread_count"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rowID = FlexibleDecode.string(container, .id) ?? ""
        agentId = FlexibleDecode.string(container, .agentId) ?? rowID
        name = FlexibleDecode.string(container, .name) ?? agentId
        description = FlexibleDecode.string(container, .description)
        kind = FlexibleDecode.string(container, .kind)
        state = FlexibleDecode.string(container, .state)
        defaultModel = FlexibleDecode.string(container, .defaultModel)
        iconName = FlexibleDecode.string(container, .iconName)
        iconURL = FlexibleDecode.string(container, .iconURL)
        color = FlexibleDecode.string(container, .color)
        welcomeMessage = FlexibleDecode.string(container, .welcomeMessage)
        isShared = FlexibleDecode.bool(container, .isShared) ?? false
        ownerUsername = FlexibleDecode.string(container, .ownerUsername)
        memberIds = (try? container.decodeIfPresent([String].self, forKey: .memberIds)) ?? []
        unreadCount = FlexibleDecode.int(container, .unreadCount) ?? 0
        bridge = FlexibleDecode.bool(container, .bridge) ?? false
    }
}

struct ThreadSummary: Decodable, Equatable, Hashable, Identifiable, Sendable {
    var threadId: String
    var title: String?
    var lastActive: Date?
    var createdAt: Date?
    var pinned: Bool
    var unreadCount: Int
    var turnActive: Bool
    var awaitingUser: Bool
    var conversationMode: String?
    var reasoningMode: String?
    var reasoningEffort: String?
    var modelRef: String?
    var isActive: Bool
    var hasMessages: Bool

    var id: String { threadId }

    init(threadId: String) {
        self.threadId = threadId
        title = nil
        lastActive = nil
        createdAt = nil
        pinned = false
        unreadCount = 0
        turnActive = false
        awaitingUser = false
        conversationMode = nil
        reasoningMode = nil
        reasoningEffort = nil
        modelRef = nil
        isActive = false
        hasMessages = false
    }

    var displayTitle: String {
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "新对话"
    }

    private enum CodingKeys: String, CodingKey {
        case title, pinned
        case threadId = "thread_id"
        case lastActive = "last_active"
        case createdAt = "created_at"
        case unreadCount = "unread_count"
        case turnActive = "turn_active"
        case awaitingUser = "awaiting_user"
        case conversationMode = "conversation_mode"
        case reasoningMode = "reasoning_mode"
        case reasoningEffort = "reasoning_effort"
        case modelRef = "model_ref"
        case isActive = "is_active"
        case hasMessages = "has_messages"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        threadId = FlexibleDecode.string(container, .threadId) ?? ""
        title = FlexibleDecode.string(container, .title)
        lastActive = FlexibleDecode.date(container, .lastActive)
        createdAt = FlexibleDecode.date(container, .createdAt)
        pinned = FlexibleDecode.bool(container, .pinned) ?? false
        unreadCount = FlexibleDecode.int(container, .unreadCount) ?? 0
        turnActive = FlexibleDecode.bool(container, .turnActive) ?? false
        awaitingUser = FlexibleDecode.bool(container, .awaitingUser) ?? false
        conversationMode = FlexibleDecode.string(container, .conversationMode)
        reasoningMode = FlexibleDecode.string(container, .reasoningMode)
        reasoningEffort = FlexibleDecode.string(container, .reasoningEffort)
        modelRef = FlexibleDecode.string(container, .modelRef)
        isActive = FlexibleDecode.bool(container, .isActive) ?? false
        hasMessages = FlexibleDecode.bool(container, .hasMessages) ?? false
    }
}

struct CreatedThread: Decodable, Sendable {
    var threadId: String
    var sessionKey: String?

    private enum CodingKeys: String, CodingKey {
        case threadId = "thread_id"
        case sessionKey = "session_key"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        threadId = FlexibleDecode.string(container, .threadId) ?? ""
        sessionKey = FlexibleDecode.string(container, .sessionKey)
    }

    func asSummary() -> ThreadSummary {
        ThreadSummary(threadId: threadId)
    }
}

/// Navigation route into a chat page.
struct ChatRoute: Hashable, Identifiable {
    var agent: AgentSummary
    var thread: ThreadSummary
    var id: String { agent.agentId + "/" + thread.threadId }
}

// MARK: - History

enum ContentBlock: Decodable, Equatable, Sendable {
    case text(String)
    case thinking(String)
    case toolUse(name: String, id: String, inputText: String)
    case toolResult(name: String, id: String, outputText: String, errorCode: String?)
    case file(kind: String, workspacePath: String, filename: String?, mediaType: String?)
    case unknown(type: String)

    private enum CodingKeys: String, CodingKey {
        case type, text, thinking, name, id, input, output, filename
        case errorCode = "error_code"
        case workspacePath = "workspace_path"
        case mediaType = "media_type"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = FlexibleDecode.string(container, .type) ?? ""
        switch type {
        case "text":
            self = .text(FlexibleDecode.string(container, .text) ?? "")
        case "thinking":
            self = .thinking(FlexibleDecode.string(container, .thinking) ?? "")
        case "tool_use":
            let input = try? container.decodeIfPresent(JSONValue.self, forKey: .input)
            self = .toolUse(
                name: FlexibleDecode.string(container, .name) ?? "tool",
                id: FlexibleDecode.string(container, .id) ?? "",
                inputText: input?.displayText ?? ""
            )
        case "tool_result":
            let output = try? container.decodeIfPresent(JSONValue.self, forKey: .output)
            self = .toolResult(
                name: FlexibleDecode.string(container, .name) ?? "tool",
                id: FlexibleDecode.string(container, .id) ?? "",
                outputText: output?.displayText ?? "",
                errorCode: FlexibleDecode.string(container, .errorCode)
            )
        case "image", "file", "video", "audio":
            self = .file(
                kind: type,
                workspacePath: FlexibleDecode.string(container, .workspacePath) ?? "",
                filename: FlexibleDecode.string(container, .filename),
                mediaType: FlexibleDecode.string(container, .mediaType)
            )
        default:
            self = .unknown(type: type)
        }
    }

    var textValue: String {
        if case .text(let value) = self { return value }
        return ""
    }
}

struct InboundAttachment: Decodable, Equatable, Sendable {
    var filename: String
    var mediaType: String?
    var kind: String?
    var workspacePath: String?

    private enum CodingKeys: String, CodingKey {
        case filename, kind
        case mediaType = "media_type"
        case workspacePath = "workspace_path"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        filename = FlexibleDecode.string(container, .filename) ?? "附件"
        mediaType = FlexibleDecode.string(container, .mediaType)
        kind = FlexibleDecode.string(container, .kind)
        workspacePath = FlexibleDecode.string(container, .workspacePath)
    }
}

struct HistoryMessage: Decodable, Equatable, Sendable {
    var messageId: String?
    var role: String
    var content: [ContentBlock]
    var createdAt: String?
    var timestamp: Date?
    var status: String?
    var errorCode: String?
    var agentId: String?
    var inboundAttachments: [InboundAttachment]

    /// Stable identity for paging de-duplication (id when present).
    var stableID: String {
        if let messageId, !messageId.isEmpty { return messageId }
        let text = content.map { $0.textValue }.joined()
        let stamp = timestamp.map { String(Int($0.timeIntervalSince1970)) } ?? (createdAt ?? "")
        return role + "|" + stamp + "|" + String(text.prefix(120))
    }

    var readableText: String {
        content.map { $0.textValue }.joined()
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, content, timestamp, status
        case createdAt = "created_at"
        case errorCode = "error_code"
        case agentId = "agent_id"
        case inboundAttachments = "inbound_attachments"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        messageId = FlexibleDecode.string(container, .id)
        role = FlexibleDecode.string(container, .role) ?? "assistant"
        if let blocks = try? container.decodeIfPresent([ContentBlock].self, forKey: .content) {
            content = blocks ?? []
        } else if let text = FlexibleDecode.string(container, .content) {
            content = [.text(text)]
        } else {
            content = []
        }
        createdAt = FlexibleDecode.string(container, .createdAt)
        timestamp = FlexibleDecode.date(container, .timestamp)
        status = FlexibleDecode.string(container, .status)
        errorCode = FlexibleDecode.string(container, .errorCode)
        agentId = FlexibleDecode.string(container, .agentId)
        inboundAttachments =
            (try? container.decodeIfPresent([InboundAttachment].self, forKey: .inboundAttachments)) ?? []
    }
}

struct HistoryPage: Decodable, Sendable {
    var threadId: String
    var messages: [HistoryMessage]
    var hasMore: Bool
    var limit: Int?
    var offset: Int?
    var historyLoading: Bool
    var historyRetryAfterMs: Int?
    var turnActive: Bool
    var hitlPending: HitlRequest?

    private enum CodingKeys: String, CodingKey {
        case messages, limit, offset
        case threadId = "thread_id"
        case hasMore = "has_more"
        case historyLoading = "history_loading"
        case historyRetryAfterMs = "history_retry_after_ms"
        case turnActive = "turn_active"
        case hitlPending = "hitl_pending"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        threadId = FlexibleDecode.string(container, .threadId) ?? ""
        messages = (try? container.decodeIfPresent([HistoryMessage].self, forKey: .messages)) ?? []
        hasMore = FlexibleDecode.bool(container, .hasMore) ?? false
        limit = FlexibleDecode.int(container, .limit)
        offset = FlexibleDecode.int(container, .offset)
        historyLoading = FlexibleDecode.bool(container, .historyLoading) ?? false
        historyRetryAfterMs = FlexibleDecode.int(container, .historyRetryAfterMs)
        turnActive = FlexibleDecode.bool(container, .turnActive) ?? false
        // Older servers sent a bare boolean here; without a pending_id
        // there is nothing to answer, so it decodes to nil.
        hitlPending = try? container.decodeIfPresent(HitlRequest.self, forKey: .hitlPending)
    }
}

// MARK: - HITL

struct HitlOption: Equatable, Sendable {
    var label: String
    var description: String?
}

struct HitlQuestion: Equatable, Sendable {
    var question: String
    var header: String?
    var options: [HitlOption]
    var multiSelect: Bool
}

struct HitlActionRequest: Decodable, Equatable, Sendable {
    var name: String
    var args: JSONValue?

    private enum CodingKeys: String, CodingKey {
        case name, args
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = FlexibleDecode.string(container, .name) ?? "tool"
        args = try? container.decodeIfPresent(JSONValue.self, forKey: .args)
    }

    var isQuestion: Bool { name == "ask_user_question" }

    var questions: [HitlQuestion] {
        guard let object = args?.objectValue,
              let rawQuestions = object["questions"]?.arrayValue else {
            return []
        }
        return rawQuestions.compactMap { item in
            guard let fields = item.objectValue,
                  let question = fields["question"]?.stringValue else {
                return nil
            }
            var options: [HitlOption] = []
            if let rawOptions = fields["options"]?.arrayValue {
                for rawOption in rawOptions {
                    if let optionFields = rawOption.objectValue,
                       let label = optionFields["label"]?.stringValue {
                        options.append(HitlOption(
                            label: label,
                            description: optionFields["description"]?.stringValue
                        ))
                    } else if let label = rawOption.stringValue {
                        options.append(HitlOption(label: label, description: nil))
                    }
                }
            }
            var multiSelect = false
            if case .bool(let value)? = fields["multi_select"] {
                multiSelect = value
            }
            return HitlQuestion(
                question: question,
                header: fields["header"]?.stringValue,
                options: options,
                multiSelect: multiSelect
            )
        }
    }

    var argsDisplayText: String {
        args?.displayText ?? ""
    }
}

struct HitlReviewConfig: Decodable, Equatable, Sendable {
    var actionName: String?
    var allowedDecisions: [String]

    private enum CodingKeys: String, CodingKey {
        case actionName = "action_name"
        case allowedDecisions = "allowed_decisions"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        actionName = FlexibleDecode.string(container, .actionName)
        allowedDecisions =
            (try? container.decodeIfPresent([String].self, forKey: .allowedDecisions)) ?? []
    }
}

struct HitlRequest: Decodable, Equatable, Sendable {
    var pendingId: String
    var actionRequests: [HitlActionRequest]
    var reviewConfigs: [HitlReviewConfig]
    var message: String?

    private enum CodingKeys: String, CodingKey {
        case message
        case pendingId = "pending_id"
        case actionRequests = "action_requests"
        case reviewConfigs = "review_configs"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pendingId = FlexibleDecode.string(container, .pendingId) ?? ""
        actionRequests =
            (try? container.decodeIfPresent([HitlActionRequest].self, forKey: .actionRequests)) ?? []
        reviewConfigs =
            (try? container.decodeIfPresent([HitlReviewConfig].self, forKey: .reviewConfigs)) ?? []
        message = FlexibleDecode.string(container, .message)
    }
}

struct HitlDecision: Encodable, Sendable {
    var type: String
    var message: String?

    static func approve() -> HitlDecision { HitlDecision(type: "approve", message: nil) }
    static func reject() -> HitlDecision { HitlDecision(type: "reject", message: nil) }
    static func respond(_ message: String) -> HitlDecision {
        HitlDecision(type: "respond", message: String(message.prefix(8000)))
    }

    private enum CodingKeys: String, CodingKey {
        case type, message
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encodeIfPresent(message, forKey: .message)
    }
}

// MARK: - Server WebSocket frames

/// One decoded server frame. Decoding never fails: anything unrecognised
/// becomes `.unknown` so newer servers cannot crash the client.
enum ServerFrame: Equatable, Sendable {
    case token(content: String, threadId: String?)
    case reasoning(content: String, threadId: String?)
    case toolCallChunk(name: String, args: String, index: Int, displayName: String?, threadId: String?)
    case toolResult(name: String, outputText: String, threadId: String?)
    case hitlRequired(request: HitlRequest, threadId: String?)
    case done(hitlPaused: Bool, threadId: String?)
    case error(message: String, code: String?, threadId: String?)
    case turnStarted(turnId: String?, threadId: String?)
    case turnResumed(threadId: String?)
    case turnEnded(failed: Bool, hitlPaused: Bool, threadId: String?)
    case threadTitle(title: String, threadId: String?)
    case attachment(kind: String, url: String?, filename: String?, mimeType: String?, path: String?, threadId: String?)
    case user(content: String, threadId: String?, clientPendingId: String? = nil, messageId: String? = nil)
    case turnStatus(active: Bool, threadId: String?)
    case dashboardPush(agentId: String?, threadId: String?, text: String, agentName: String?)
    case deviceToolCall(callId: String, name: String, threadId: String?)
    case pong
    case unknown(type: String)

    static func decode(from data: Data) -> ServerFrame {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let type = dict.jsonString("type") else {
            return .unknown(type: "")
        }
        return decode(from: dict, type: type)
    }

    static func decode(from dict: [String: Any], type: String) -> ServerFrame {
        let threadId = dict.jsonString("thread_id")
        switch type {
        case "token":
            return .token(content: dict.jsonString("content") ?? "", threadId: threadId)
        case "reasoning":
            return .reasoning(content: dict.jsonString("content") ?? "", threadId: threadId)
        case "tool_call_chunk":
            return .toolCallChunk(
                name: dict.jsonString("name") ?? "tool",
                args: extractText(dict["args"]),
                index: (dict["index"] as? NSNumber)?.intValue ?? 0,
                displayName: dict.jsonString("display_name"),
                threadId: threadId
            )
        case "tool_result":
            return decodeToolResult(dict, threadId: threadId)
        case "hitl_required":
            if let requestDict = dict.jsonDict("request"),
               let requestData = try? JSONSerialization.data(withJSONObject: requestDict),
               let request = try? JSONDecoder().decode(HitlRequest.self, from: requestData) {
                return .hitlRequired(request: request, threadId: threadId)
            }
            return .unknown(type: type)
        case "done":
            return .done(hitlPaused: dict.jsonBool("hitl_paused") ?? false, threadId: threadId)
        case "error":
            return .error(
                message: dict.jsonString("message") ?? "出错了",
                code: dict.jsonString("error_code"),
                threadId: threadId
            )
        case "turn.started":
            return .turnStarted(turnId: dict.jsonString("turn_id"), threadId: threadId)
        case "turn.resumed":
            return .turnResumed(threadId: threadId)
        case "turn.ended":
            return .turnEnded(
                failed: dict.jsonBool("failed") ?? false,
                hitlPaused: dict.jsonBool("hitl_paused") ?? false,
                threadId: threadId
            )
        case "thread_title":
            return .threadTitle(title: dict.jsonString("title") ?? "", threadId: threadId)
        case "attachment":
            return .attachment(
                kind: dict.jsonString("kind") ?? "file",
                url: (dict.jsonString("url")) ?? (dict.jsonString("preview_url")),
                filename: dict.jsonString("filename"),
                mimeType: dict.jsonString("mime_type"),
                path: dict.jsonString("path"),
                threadId: threadId
            )
        case "user":
            // client_pending_id/message_id are optional: older servers
            // echo bare content only, so both decode to nil.
            return .user(
                content: extractText(dict["content"]),
                threadId: threadId,
                clientPendingId: dict.jsonString("client_pending_id"),
                messageId: dict.jsonString("message_id")
            )
        case "turn_status":
            return .turnStatus(active: dict.jsonBool("active") ?? false, threadId: threadId)
        case "dashboard_push":
            return .dashboardPush(
                agentId: dict.jsonString("agent_id"),
                threadId: threadId,
                text: dict.jsonString("text") ?? "",
                agentName: dict.jsonString("agent_name")
            )
        case "device_tool_call":
            return .deviceToolCall(
                callId: dict.jsonString("call_id") ?? "",
                name: dict.jsonString("name") ?? "",
                threadId: threadId
            )
        case "pong":
            return .pong
        default:
            return .unknown(type: type)
        }
    }

    private static func decodeToolResult(_ dict: [String: Any], threadId: String?) -> ServerFrame {
        // Harness form: messages[] of finished tool messages.
        if let messages = dict.jsonDictArray("messages"), !messages.isEmpty {
            let name = messages.first?.jsonString("name")
                ?? (dict.jsonString("display_name")) ?? "tool"
            let output = messages.map { extractText($0["content"]) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            return .toolResult(name: name, outputText: output, threadId: threadId)
        }
        // Flat form.
        return .toolResult(
            name: (dict.jsonString("name")) ?? (dict.jsonString("display_name")) ?? "tool",
            outputText: extractText(dict["output"]),
            threadId: threadId
        )
    }

    /// Pulls readable text out of a string / content-block list / JSON value.
    static func extractText(_ value: Any?) -> String {
        guard let value else { return "" }
        if let text = value as? String { return text }
        if let list = value as? [Any] {
            return list.map { extractText($0) }.filter { !$0.isEmpty }.joined(separator: "\n")
        }
        if let dict = value as? [String: Any] {
            if let text = dict.jsonString("text") { return text }
            if let content = dict["content"] { return extractText(content) }
            if let data = try? JSONSerialization.data(
                withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                return text
            }
            return ""
        }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }
}
