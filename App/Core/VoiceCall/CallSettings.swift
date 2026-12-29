import Foundation

/// Microphone pickup sensitivity: uplink gate floor + the model's
/// turn-detection threshold move together.
enum CallSensitivity: String, Codable, CaseIterable, Sendable {
    case low
    case medium
    case high

    var label: String {
        switch self {
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }

    /// `smart_turn_v2` threshold; above the server default (0.5) asks
    /// for nearer, clearer speech before a turn starts.
    var vadThreshold: Double {
        switch self {
        case .low: return 0.8
        case .medium: return 0.7
        case .high: return 0.55
        }
    }

    /// Uplink gate opening floor, PCM16 RMS (full scale 1).
    var gateOpenRMS: Float {
        switch self {
        case .low: return 0.045
        case .medium: return 0.03
        case .high: return 0.018
        }
    }
}

/// `quality`: the realtime model speaks (audio output, the expensive
/// part). `saver`: text-only replies read aloud by the system voice.
enum CallCostMode: String, Codable, Sendable {
    case quality
    case saver
}

/// Voice-call preferences kept on this device. The DashScope key is
/// stored separately in the Keychain and never appears here.
struct CallPrefs: Codable, Equatable, Sendable {
    var voice: String = CallVoices.defaultID
    /// The expert speaks first when the call connects.
    var greeting: Bool = true
    /// Calls start on the speaker (else the earpiece).
    var speaker: Bool = true
    /// An expert's own voice, by agent id.
    var agentVoices: [String: String] = [:]
    var captionsExpanded: Bool = false
    var sensitivity: CallSensitivity = .medium
    var costMode: CallCostMode = .quality

    func voice(for agentId: String) -> String {
        CallVoices.knownID(agentVoices[agentId] ?? voice)
    }

    /// Tolerant decode: unknown voices fall back, missing fields keep
    /// defaults, garbage yields defaults.
    static func parse(_ data: Data?) -> CallPrefs {
        guard let data,
              let decoded = try? JSONDecoder().decode(CallPrefs.self, from: data)
        else {
            return CallPrefs()
        }
        var prefs = decoded
        prefs.voice = CallVoices.knownID(prefs.voice)
        prefs.agentVoices = prefs.agentVoices.filter {
            CallVoices.find($0.value) != nil
        }
        return prefs
    }

    // Custom decode so older/partial payloads keep defaults.
    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        voice = try container.decodeIfPresent(String.self, forKey: .voice)
            ?? CallVoices.defaultID
        greeting = try container.decodeIfPresent(Bool.self, forKey: .greeting) ?? true
        speaker = try container.decodeIfPresent(Bool.self, forKey: .speaker) ?? true
        agentVoices = try container.decodeIfPresent(
            [String: String].self, forKey: .agentVoices) ?? [:]
        captionsExpanded = try container.decodeIfPresent(
            Bool.self, forKey: .captionsExpanded) ?? false
        sensitivity = try container.decodeIfPresent(
            CallSensitivity.self, forKey: .sensitivity) ?? .medium
        costMode = try container.decodeIfPresent(
            CallCostMode.self, forKey: .costMode) ?? .quality
    }
}

/// Where calls connect: a realtime WebSocket base URL and a model.
/// The phone talks to DashScope directly with the user's own key;
/// nothing goes through the Octop server.
struct CallEndpoint: Codable, Equatable, Sendable {
    var url: String = CallSettings.defaultURL
    var model: String = CallSettings.defaultModel

    var isDefault: Bool {
        url == CallSettings.defaultURL && model == CallSettings.defaultModel
    }

    /// Full socket URL; the model goes in the query.
    func socketURL() -> URL? {
        var components = URLComponents(string: url)
        components?.queryItems = [URLQueryItem(name: "model", value: model)]
        return components?.url
    }
}

enum CallSettings {
    static let defaultURL = "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"
    static let defaultModel = "qwen-audio-3.1-realtime-flash"
    /// Where a Qwen key is created (Beijing, matching the endpoint).
    static let keyConsoleURL =
        "https://bailian.console.aliyun.com/cn-beijing/model/settings/api-key"
    static let maxKeyLength = 256

    private static let prefsKey = "voiceCall.preferences"

    static func loadPrefs() -> CallPrefs {
        CallPrefs.parse(UserDefaults.standard.data(forKey: prefsKey))
    }

    static func savePrefs(_ prefs: CallPrefs) {
        if let data = try? JSONEncoder().encode(prefs) {
            UserDefaults.standard.set(data, forKey: prefsKey)
        }
    }

    static func loadEndpoint() -> CallEndpoint {
        guard let raw = KeychainStore.load(.callEndpoint),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(CallEndpoint.self, from: data)
        else {
            return CallEndpoint()
        }
        return CallEndpoint(
            url: cleanURL(decoded.url) ?? defaultURL,
            model: cleanModel(decoded.model) ?? defaultModel
        )
    }

    static func saveEndpoint(_ endpoint: CallEndpoint) {
        if let data = try? JSONEncoder().encode(endpoint),
           let raw = String(data: data, encoding: .utf8) {
            KeychainStore.save(raw, for: .callEndpoint)
        }
    }

    // MARK: - DashScope key (Keychain only, never logged/shown whole)

    static var apiKey: String? {
        cleanKey(KeychainStore.load(.dashscopeKey) ?? "")
    }

    static func saveAPIKey(_ raw: String) -> Bool {
        guard let key = cleanKey(raw) else { return false }
        KeychainStore.save(key, for: .dashscopeKey)
        return true
    }

    static func deleteAPIKey() {
        KeychainStore.delete(.dashscopeKey)
    }

    /// The key as pasted, trimmed; nil when it cannot be a key.
    static func cleanKey(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.count <= maxKeyLength,
              key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        else {
            return nil
        }
        return key
    }

    /// "****ab12": enough to tell keys apart, never the key.
    static func keyHint(_ key: String) -> String {
        key.count > 8 ? "****" + String(key.suffix(4)) : "****"
    }

    /// A `wss://` (or `ws://` for a local test) realtime URL; empty
    /// means the default, nil means invalid.
    static func cleanURL(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return defaultURL }
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "wss" || scheme == "ws",
              components.host != nil,
              value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        else {
            return nil
        }
        var cleaned = components
        cleaned.query = nil
        cleaned.fragment = nil
        var result = cleaned.string ?? value
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    static func cleanModel(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return defaultModel }
        let allowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "_.:-"))
        guard value.count <= 80,
              value.unicodeScalars.allSatisfy({ allowed.contains($0) })
        else {
            return nil
        }
        return value
    }
}
