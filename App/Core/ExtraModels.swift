import Foundation

// MARK: - Models / providers

/// One row of `GET /api/providers/resolved`. The wire ref a turn carries
/// is `provider_name/model`; `null` model on a turn means Auto.
struct ResolvedModel: Decodable, Equatable, Hashable, Identifiable, Sendable {
    var providerName: String
    var model: String
    var name: String?
    var reasoning: Bool?

    var id: String { ref }
    var ref: String { providerName + "/" + model }
    var displayName: String {
        if let name, !name.isEmpty { return name }
        return model
    }

    private enum CodingKeys: String, CodingKey {
        case model, name, reasoning
        case providerName = "provider_name"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        providerName = FlexibleDecode.string(container, .providerName) ?? ""
        model = FlexibleDecode.string(container, .model) ?? ""
        name = FlexibleDecode.string(container, .name)
        reasoning = FlexibleDecode.bool(container, .reasoning)
    }
}

// MARK: - Uploads / attachments

/// `POST /api/agents/{id}/upload` response.
struct UploadResult: Decodable, Equatable, Sendable {
    var workspacePath: String
    var url: String?
    var filename: String
    var mediaType: String
    var path: String?

    private enum CodingKeys: String, CodingKey {
        case url, filename, path
        case workspacePath = "workspace_path"
        case accessURL = "access_url"
        case mediaType = "media_type"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workspacePath = FlexibleDecode.string(container, .workspacePath) ?? ""
        url = FlexibleDecode.string(container, .url)
            ?? FlexibleDecode.string(container, .accessURL)
        filename = FlexibleDecode.string(container, .filename) ?? "附件"
        mediaType = FlexibleDecode.string(container, .mediaType) ?? "application/octet-stream"
        path = FlexibleDecode.string(container, .path)
    }
}

/// An uploaded file a `user_turn` references by workspace path. Embedded
/// in `messages[].content`; a top-level `attachments` field is dropped
/// by the server (docs/API.md).
struct TurnAttachment: Equatable, Hashable, Identifiable, Sendable {
    var workspacePath: String
    var filename: String
    var mediaType: String
    var url: String?

    var id: String { workspacePath + "|" + filename }
    var kind: String { mediaType.hasPrefix("image/") ? "image" : "file" }
    var isImage: Bool { kind == "image" }

    init(upload: UploadResult) {
        workspacePath = upload.workspacePath
        filename = upload.filename
        mediaType = upload.mediaType
        url = upload.url
    }

    init(workspacePath: String, filename: String, mediaType: String, url: String?) {
        self.workspacePath = workspacePath
        self.filename = filename
        self.mediaType = mediaType
        self.url = url
    }
}

// MARK: - Preferences

struct Preferences: Decodable, Equatable, Sendable {
    var locale: String?
    var preferredModel: String?
    var timezone: String?

    private enum CodingKeys: String, CodingKey {
        case locale, timezone
        case preferredModel = "preferred_model"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        locale = FlexibleDecode.string(container, .locale)
        preferredModel = FlexibleDecode.string(container, .preferredModel)
        timezone = FlexibleDecode.string(container, .timezone)
    }
}

// MARK: - Usage

struct UsageBucket: Decodable, Equatable, Identifiable, Sendable {
    var key: String
    var label: String
    var totalTokens: Int
    var inputTokens: Int
    var outputTokens: Int
    var turns: Int

    var id: String { key }
    var displayLabel: String { label.isEmpty ? key : label }

    private enum CodingKeys: String, CodingKey {
        case key, label, turns
        case totalTokens = "total_tokens"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = FlexibleDecode.string(container, .key) ?? ""
        label = FlexibleDecode.string(container, .label) ?? ""
        totalTokens = FlexibleDecode.int(container, .totalTokens) ?? 0
        inputTokens = FlexibleDecode.int(container, .inputTokens) ?? 0
        outputTokens = FlexibleDecode.int(container, .outputTokens) ?? 0
        turns = FlexibleDecode.int(container, .turns) ?? 0
    }
}

/// `GET /api/usage/summary`. A server without the usage ledger answers
/// 404, which the UI reports as "not supported".
struct UsageSummary: Decodable, Equatable, Sendable {
    var window: String
    var granularity: String
    var inputTokens: Int
    var outputTokens: Int
    var reasoningTokens: Int
    var totalTokens: Int
    var modelCalls: Int
    var turns: Int
    var cacheHitPercent: Int
    var avgPerTurn: Double
    var buckets: [UsageBucket]

    private enum CodingKeys: String, CodingKey {
        case window, granularity, turns, buckets
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case reasoningTokens = "reasoning_tokens"
        case totalTokens = "total_tokens"
        case modelCalls = "model_calls"
        case cacheHitPercent = "cache_hit_percent"
        case avgPerTurn = "avg_per_turn"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        window = FlexibleDecode.string(container, .window) ?? ""
        granularity = FlexibleDecode.string(container, .granularity) ?? ""
        inputTokens = FlexibleDecode.int(container, .inputTokens) ?? 0
        outputTokens = FlexibleDecode.int(container, .outputTokens) ?? 0
        reasoningTokens = FlexibleDecode.int(container, .reasoningTokens) ?? 0
        totalTokens = FlexibleDecode.int(container, .totalTokens) ?? 0
        modelCalls = FlexibleDecode.int(container, .modelCalls) ?? 0
        turns = FlexibleDecode.int(container, .turns) ?? 0
        cacheHitPercent = FlexibleDecode.int(container, .cacheHitPercent) ?? 0
        avgPerTurn = (try? container.decodeIfPresent(Double.self, forKey: .avgPerTurn)) ?? 0
        buckets = (try? container.decodeIfPresent([UsageBucket].self, forKey: .buckets)) ?? []
    }
}

// MARK: - Knowledge bases

struct KnowledgeBase: Decodable, Equatable, Hashable, Identifiable, Sendable {
    var knowledgeBaseId: String
    var name: String
    var description: String?
    var shared: Bool
    var ownerUserId: String?
    var ownerUsername: String?
    var docCount: Int?
    var defaultOpen: Bool

    var id: String { knowledgeBaseId }

    private enum CodingKeys: String, CodingKey {
        case id, name, description, shared
        case knowledgeBaseId = "knowledge_base_id"
        case ownerUserId = "owner_user_id"
        case ownerUsername = "owner_username"
        case docCount = "doc_count"
        case defaultOpen = "default_open"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        knowledgeBaseId = FlexibleDecode.string(container, .knowledgeBaseId)
            ?? FlexibleDecode.string(container, .id) ?? ""
        name = FlexibleDecode.string(container, .name) ?? knowledgeBaseId
        description = FlexibleDecode.string(container, .description)
        shared = FlexibleDecode.bool(container, .shared) ?? false
        ownerUserId = FlexibleDecode.string(container, .ownerUserId)
        ownerUsername = FlexibleDecode.string(container, .ownerUsername)
        docCount = FlexibleDecode.int(container, .docCount)
        defaultOpen = FlexibleDecode.bool(container, .defaultOpen) ?? false
    }

    /// Write actions need the module permission plus ownership (or admin);
    /// shared bases are read-only to everyone else.
    func canWrite(user: OctopUser?) -> Bool {
        guard let user else { return false }
        if user.role == "admin" { return true }
        guard user.permissions.contains("knowledge_bases") else { return false }
        guard let ownerUserId, !ownerUserId.isEmpty else { return !shared }
        return ownerUserId == user.id
    }
}

struct KnowledgeDocument: Decodable, Equatable, Hashable, Identifiable, Sendable {
    var documentId: String
    var path: String
    var filename: String
    var isDir: Bool
    var byteSize: Int?
    var status: String?
    var errorMessage: String?
    var chunkCount: Int?

    var id: String {
        documentId.isEmpty ? path : documentId
    }

    var isIndexing: Bool {
        status == "pending" || status == "processing"
    }

    var statusText: String? {
        switch status {
        case "pending": return "排队中"
        case "processing": return "索引中"
        case "ready": return "已就绪"
        case "failed": return "索引失败"
        default: return nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, path, filename, status
        case documentId = "document_id"
        case isDir = "is_dir"
        case byteSize = "byte_size"
        case errorMessage = "error_message"
        case chunkCount = "chunk_count"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        documentId = FlexibleDecode.string(container, .documentId)
            ?? FlexibleDecode.string(container, .id) ?? ""
        path = FlexibleDecode.string(container, .path) ?? ""
        filename = FlexibleDecode.string(container, .filename)
            ?? (path as NSString).lastPathComponent
        isDir = FlexibleDecode.bool(container, .isDir) ?? false
        byteSize = FlexibleDecode.int(container, .byteSize)
        status = FlexibleDecode.string(container, .status)
        errorMessage = FlexibleDecode.string(container, .errorMessage)
        chunkCount = FlexibleDecode.int(container, .chunkCount)
    }
}

struct KnowledgePreview: Decodable, Equatable, Sendable {
    var filename: String
    var text: String

    private enum CodingKeys: String, CodingKey {
        case filename, text
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        filename = FlexibleDecode.string(container, .filename) ?? "文档"
        text = FlexibleDecode.string(container, .text) ?? ""
    }
}

struct KnowledgeCapability: Decodable, Equatable, Sendable {
    var featureEnabled: Bool
    var usable: Bool
    var maxDocumentBytes: Int?

    private enum CodingKeys: String, CodingKey {
        case usable, limits
        case featureEnabled = "feature_enabled"
    }

    private enum LimitKeys: String, CodingKey {
        case maxDocumentBytes = "max_document_bytes"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        featureEnabled = FlexibleDecode.bool(container, .featureEnabled) ?? true
        usable = FlexibleDecode.bool(container, .usable) ?? featureEnabled
        if let limits = try? container.nestedContainer(keyedBy: LimitKeys.self, forKey: .limits) {
            maxDocumentBytes = FlexibleDecode.int(limits, .maxDocumentBytes)
        } else {
            maxDocumentBytes = nil
        }
    }
}

// MARK: - Cron

struct CronJob: Decodable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String?
    var trigger: String
    var prompt: String
    var enabled: Bool
    var taskType: String?
    var lastRunAt: Date?
    var lastStatus: String?
    var lastError: String?

    var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            return name
        }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "定时任务" : String(trimmed.prefix(40))
    }

    /// Human wording for the trigger; the server sends no next-run time.
    var triggerText: String {
        if trigger.hasPrefix("cron:") {
            return "Cron " + String(trigger.dropFirst(5))
        }
        if trigger.hasPrefix("interval:"),
           let seconds = Int(trigger.dropFirst(9)) {
            if seconds % 3600 == 0 { return "每 \(seconds / 3600) 小时" }
            if seconds % 60 == 0 { return "每 \(seconds / 60) 分钟" }
            return "每 \(seconds) 秒"
        }
        if trigger.hasPrefix("date:") {
            return "一次性 " + String(trigger.dropFirst(5))
        }
        return trigger
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, trigger, prompt, enabled
        case taskType = "task_type"
        case lastRunAt = "last_run_at"
        case lastStatus = "last_status"
        case lastError = "last_error"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = FlexibleDecode.string(container, .id) ?? ""
        name = FlexibleDecode.string(container, .name)
        trigger = FlexibleDecode.string(container, .trigger) ?? ""
        prompt = FlexibleDecode.string(container, .prompt) ?? ""
        enabled = FlexibleDecode.bool(container, .enabled) ?? false
        taskType = FlexibleDecode.string(container, .taskType)
        lastRunAt = FlexibleDecode.date(container, .lastRunAt)
        lastStatus = FlexibleDecode.string(container, .lastStatus)
        lastError = FlexibleDecode.string(container, .lastError)
    }
}

// MARK: - Voice

struct ActiveVoice: Decodable, Equatable, Sendable {
    var stt: String
    var tts: String
    var sttRealtime: Bool

    private enum CodingKeys: String, CodingKey {
        case stt, tts
        case sttRealtime = "stt_realtime"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        stt = FlexibleDecode.string(container, .stt) ?? "browser"
        tts = FlexibleDecode.string(container, .tts) ?? "browser"
        sttRealtime = FlexibleDecode.bool(container, .sttRealtime) ?? false
    }
}

struct VoiceProvider: Decodable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var kind: String
    var capability: String
    var enabled: Bool
    var note: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, capability, enabled, note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = FlexibleDecode.string(container, .id) ?? ""
        name = FlexibleDecode.string(container, .name) ?? id
        kind = FlexibleDecode.string(container, .kind) ?? ""
        capability = FlexibleDecode.string(container, .capability) ?? ""
        enabled = FlexibleDecode.bool(container, .enabled) ?? false
        note = FlexibleDecode.string(container, .note)
    }

    func supports(_ wanted: String) -> Bool {
        capability == wanted || capability == "both"
    }
}

// MARK: - Agent status / tool settings

struct AgentStatus: Decodable, Equatable, Sendable {
    var state: String
    var lastError: String?
    var channelNames: [String]
    var cronJobCount: Int

    private enum CodingKeys: String, CodingKey {
        case state, channels
        case lastError = "last_error"
        case cronJobs = "cron_jobs"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = FlexibleDecode.string(container, .state) ?? "unknown"
        lastError = FlexibleDecode.string(container, .lastError)
        let channels = (try? container.decodeIfPresent([JSONValue].self, forKey: .channels)) ?? []
        channelNames = channels.map { channel in
            if let object = channel.objectValue {
                return object["name"]?.stringValue
                    ?? object["kind"]?.stringValue
                    ?? object["id"]?.stringValue ?? "渠道"
            }
            return channel.stringValue ?? "渠道"
        }
        let jobs = (try? container.decodeIfPresent([JSONValue].self, forKey: .cronJobs)) ?? []
        cronJobCount = jobs.count
    }

    var stateText: String {
        switch state {
        case "running": return "运行中"
        case "stopped", "stop": return "已停止"
        case "starting": return "启动中"
        case "error", "failed": return "异常"
        default: return state
        }
    }
}

struct ToolToggle: Equatable, Identifiable, Sendable {
    var name: String
    var enabled: Bool
    var id: String { name }
}

/// `GET/PUT /api/agents/{id}/tool-settings` — the contract only says
/// "tool toggles", so decoding accepts the shapes servers use in the
/// wild (`{tools:[{name,enabled}]}`, `{name: bool}`, `{settings:{…}}`)
/// and PUT writes back in the same shape it read.
struct ToolSettings: Equatable, Sendable {
    var toggles: [ToolToggle]
    private var shape: Shape

    private enum Shape: Equatable, Sendable {
        case toolsArray
        case flatMap
        case settingsMap
        case unknown
    }

    init(toggles: [ToolToggle]) {
        self.toggles = toggles
        shape = .flatMap
    }

    private init(toggles: [ToolToggle], shape: Shape) {
        self.toggles = toggles
        self.shape = shape
    }

    static func decode(from data: Data) -> ToolSettings {
        guard let raw = try? JSONDecoder().decode(JSONValue.self, from: data),
              let object = raw.objectValue else {
            return ToolSettings(toggles: [], shape: .unknown)
        }
        if let tools = object["tools"]?.arrayValue {
            let toggles = tools.compactMap { item -> ToolToggle? in
                guard let fields = item.objectValue,
                      let name = fields["name"]?.stringValue
                        ?? fields["tool"]?.stringValue
                        ?? fields["id"]?.stringValue else {
                    return nil
                }
                var enabled = true
                if case .bool(let value)? = fields["enabled"] {
                    enabled = value
                }
                return ToolToggle(name: name, enabled: enabled)
            }
            return ToolSettings(toggles: toggles, shape: .toolsArray)
        }
        if let settings = object["settings"]?.objectValue {
            return ToolSettings(toggles: toggles(from: settings), shape: .settingsMap)
        }
        return ToolSettings(toggles: toggles(from: object), shape: .flatMap)
    }

    private static func toggles(from map: [String: JSONValue]) -> [ToolToggle] {
        map.keys.sorted().compactMap { name in
            guard case .bool(let enabled)? = map[name] else { return nil }
            return ToolToggle(name: name, enabled: enabled)
        }
    }

    /// Body for PUT, in the shape the GET used.
    func encodedBody() -> Data? {
        let value: JSONValue
        switch shape {
        case .toolsArray:
            value = .object([
                "tools": .array(toggles.map {
                    .object(["name": .string($0.name), "enabled": .bool($0.enabled)])
                }),
            ])
        case .settingsMap:
            value = .object([
                "settings": .object(Dictionary(
                    uniqueKeysWithValues: toggles.map { ($0.name, JSONValue.bool($0.enabled)) }
                )),
            ])
        case .flatMap, .unknown:
            value = .object(Dictionary(
                uniqueKeysWithValues: toggles.map { ($0.name, JSONValue.bool($0.enabled)) }
            ))
        }
        return try? JSONEncoder().encode(value)
    }
}
