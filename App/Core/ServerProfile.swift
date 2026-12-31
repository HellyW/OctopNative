import Foundation

// MARK: - Channel model

/// 服务器入口通道：内网（局域网地址）与外网（DDNS/Tailscale 等）。
enum ChannelKind: String, Codable, CaseIterable {
    case intranet
    case extranet

    var label: String {
        switch self {
        case .intranet: return "内网"
        case .extranet: return "外网"
        }
    }
}

/// 选路模式：auto 由探测决定；intranet/extranet 锁定对应通道。
enum ChannelMode: String, Codable, CaseIterable {
    case auto
    case intranet
    case extranet

    var label: String {
        switch self {
        case .auto: return "自动选路"
        case .intranet: return "仅内网"
        case .extranet: return "仅外网"
        }
    }

    var lockedKind: ChannelKind? {
        switch self {
        case .auto: return nil
        case .intranet: return .intranet
        case .extranet: return .extranet
        }
    }
}

/// 单 Profile（结构预留多配置）。地址一律存 normalize 后的字符串；
/// 持久化到 UserDefaults（非凭据，§6.4）。
struct ServerProfile: Codable, Equatable {
    var id: UUID
    var name: String
    var intranetURL: String?
    var extranetURL: String?
    var mode: ChannelMode = .auto

    /// 统一经 normalizeBaseURL 解析，保证与登录页校验同规则。
    func url(for kind: ChannelKind) -> URL? {
        switch kind {
        case .intranet: return intranetURL.flatMap(APIClient.normalizeBaseURL)
        case .extranet: return extranetURL.flatMap(APIClient.normalizeBaseURL)
        }
    }

    var configuredChannels: [ChannelKind] {
        ChannelKind.allCases.filter { kind in
            switch kind {
            case .intranet: return !(intranetURL?.isEmpty ?? true)
            case .extranet: return !(extranetURL?.isEmpty ?? true)
            }
        }
    }

    static func migrating(legacyBaseURLString: String, id: UUID) -> ServerProfile {
        let base = APIClient.normalizeBaseURL(legacyBaseURLString)
        let host = base?.host ?? ""
        var profile = ServerProfile(id: id, name: host.isEmpty ? "服务器" : host)
        let urlString = base?.absoluteString
        switch ServerProfileLogic.guessChannel(host: host) {
        case .intranet: profile.intranetURL = urlString
        case .extranet: profile.extranetURL = urlString
        }
        return profile
    }

    // MARK: Persistence（UserDefaults "server.profile.v1"）

    private static let storageKey = "server.profile.v1"

    static func load(defaults: UserDefaults = .standard) -> ServerProfile? {
        guard let data = defaults.data(forKey: storageKey) else { return nil }
        return try? JSONDecoder().decode(ServerProfile.self, from: data)
    }

    static func save(_ profile: ServerProfile, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        defaults.set(data, forKey: storageKey)
    }
}

// MARK: - Probe result

/// 一次通道探测的结果。ok = 网络可达（setup_required 也算可达，
/// 只是服务器尚未初始化）；≥400 的业务错误同样证明链路通。
struct ChannelProbeResult: Equatable {
    let kind: ChannelKind
    let ok: Bool
    let setupRequired: Bool
    let latencyMS: Int?
    let errorText: String?

    static func reachable(_ kind: ChannelKind, latencyMS: Int?, setupRequired: Bool = false)
        -> ChannelProbeResult {
        ChannelProbeResult(
            kind: kind, ok: true, setupRequired: setupRequired,
            latencyMS: latencyMS, errorText: nil)
    }

    static func failed(_ kind: ChannelKind, errorText: String) -> ChannelProbeResult {
        ChannelProbeResult(
            kind: kind, ok: false, setupRequired: false,
            latencyMS: nil, errorText: errorText)
    }
}

// MARK: - Pure routing logic（nonisolated，单测覆盖）

enum ServerProfileLogic {
    /// 地址归类（F19，纯字符串判定）：输入 normalize 后的 host。
    /// 私有 IPv4 网段（10/8、172.16/12、192.168/16、100.64/10 CGNAT、
    /// 127/8 回环）、`.local` 后缀、无点裸主机名 → 内网；其余 → 外网。
    static func guessChannel(host raw: String) -> ChannelKind {
        var host = raw.lowercased().trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return .extranet }
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if host.contains(":") {
            // IPv6 字面量：回环与 ULA（fc00::/7）属局域网，其余按公网。
            if host == "::1" || host.hasPrefix("fc") || host.hasPrefix("fd") {
                return .intranet
            }
            return .extranet
        }
        if host == "localhost" || host.hasSuffix(".local") { return .intranet }
        if !host.contains(".") { return .intranet }
        if isPrivateIPv4(host) { return .intranet }
        return .extranet
    }

    private static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets = [Int]()
        for part in parts {
            guard let value = Int(part), value >= 0, value <= 255,
                  part.first?.isNumber == true else { return false }
            octets.append(value)
        }
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (192, 168): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }

    /// 选路决策（F10/F11/F12）。返回非 nil = 需要切换（目标 ≠ current）。
    /// - 锁定模式：返回锁定通道（探测失败也返回，由调用方报不可用，
    ///   见 F11「不偷偷走外网」）；锁定通道未配置地址时退回 auto 逻辑。
    /// - auto：内网通 → 内网；内网不通外网通 → 外网；全不通 → nil
    ///   （保持当前连接、离线渲染）；current 为 nil → nil。
    /// - 目标 == current 一律返回 nil（不重连）。
    static func route(
        mode: ChannelMode,
        configured: [ChannelKind],
        probed: [ChannelKind: ChannelProbeResult],
        current: ChannelKind?
    ) -> ChannelKind? {
        let configuredSet = Set(configured)
        if let locked = mode.lockedKind, configuredSet.contains(locked) {
            return normalized(locked, current: current)
        }
        if configuredSet.contains(.intranet), probed[.intranet]?.ok == true {
            return normalized(.intranet, current: current)
        }
        if configuredSet.contains(.extranet), probed[.extranet]?.ok == true {
            return normalized(.extranet, current: current)
        }
        // 全不通：保持当前连接（可能是保底直连的旧地址），不切换。
        return nil
    }

    /// 同通道不产生切换决策。
    private static func normalized(_ target: ChannelKind, current: ChannelKind?) -> ChannelKind? {
        target == current ? nil : target
    }

    /// 明文风险提示（F6）：仅外网通道且为 http。
    static func needsPlaintextWarning(kind: ChannelKind, urlString: String) -> Bool {
        guard kind == .extranet else { return false }
        guard let components = URLComponents(string: urlString.trimmingCharacters(in: .whitespaces)) else {
            return false
        }
        return components.scheme?.lowercased() == "http"
    }
}
