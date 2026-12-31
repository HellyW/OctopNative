import Foundation
import Network
import os

/// 选路引擎：NWPathMonitor + 双通道并行探测 + 防抖/冷却/失败计数。
///
/// 探测结果只存内存不持久化（§6.3）；自动决策带冷却期（F12），
/// 手动探测绕过。路由决策经 `onRouteDecision` 交给 AppSession 执行，
/// 锁定通道不可用经 `onChannelUnavailable` 上报（F11）。
@MainActor
final class ChannelMonitor: ObservableObject {
    enum RouteReason: Equatable {
        case startup
        case pathChange
        case manual
        case transportFailure
        case socketFailure
    }

    @Published private(set) var lastResults: [ChannelKind: ChannelProbeResult] = [:]
    @Published private(set) var isProbing = false

    /// 探测完成后产出非 nil 决策时回调（AppSession 执行切换）。
    var onRouteDecision: ((ChannelKind, RouteReason) -> Void)?
    /// 锁定模式且该通道探测失败时回调（提示 + 设置页「切回自动」）。
    var onChannelUnavailable: ((ChannelMode) -> Void)?

    private var profile: ServerProfile?
    var currentChannel: ChannelKind?

    private let probe: @MainActor (ChannelKind, URL) async -> ChannelProbeResult
    private let debounceSeconds: Double
    private let cooldownSeconds: Double
    private let transportFailureThreshold: Int
    private let socketFailureThreshold: Int

    private static let log = Logger(
        subsystem: "com.hellyw.octopnative", category: "channel")

    private var pathMonitor: NWPathMonitor?
    private var pathDebounceTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var pendingReason: RouteReason?
    private var transportFailures = 0
    private var socketFailures = 0
    private var lastAutoSwitchAt: Date?

    init(
        probe: @escaping @MainActor (ChannelKind, URL) async -> ChannelProbeResult,
        debounceSeconds: Double = 1,
        cooldownSeconds: Double = 10,
        transportFailureThreshold: Int = 2,
        socketFailureThreshold: Int = 3
    ) {
        self.probe = probe
        self.debounceSeconds = debounceSeconds
        self.cooldownSeconds = cooldownSeconds
        self.transportFailureThreshold = transportFailureThreshold
        self.socketFailureThreshold = socketFailureThreshold
    }

    // MARK: - Lifecycle

    func start(profile: ServerProfile, current: ChannelKind?) {
        attach(profile: profile, current: current)
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.schedulePathProbe()
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.hellyw.octopnative.channel-path"))
        pathMonitor = monitor
    }

    /// 只挂 profile 与当前通道，不起 NWPathMonitor（单测注入用）。
    func attach(profile: ServerProfile, current: ChannelKind?) {
        self.profile = profile
        currentChannel = current
    }

    func stop() {
        pathMonitor?.cancel()
        pathMonitor = nil
        pathDebounceTask?.cancel()
        pathDebounceTask = nil
        probeTask?.cancel()
        probeTask = nil
        isProbing = false
        transportFailures = 0
        socketFailures = 0
        pendingReason = nil
    }

    func updateProfile(_ newProfile: ServerProfile) {
        profile = newProfile
        lastResults = [:]
    }

    /// 通道切换完成后由 AppSession 回填，保持决策基准一致。
    func setCurrentChannel(_ kind: ChannelKind) {
        currentChannel = kind
    }

    // MARK: - Probing

    /// 立即探测全部已配置通道并做路由决策。探测进行中到达的新
    /// 请求折叠为一次完成后补探测（保留 manual 语义）。
    func probeNow(reason: RouteReason) {
        guard profile != nil else { return }
        if isProbing {
            pendingReason = reason
            return
        }
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            await self?.runProbe(reason: reason)
        }
    }

    private func schedulePathProbe() {
        pathDebounceTask?.cancel()
        pathDebounceTask = Task { [weak self] in
            let seconds = self?.debounceSeconds ?? 1
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.probeNow(reason: .pathChange)
        }
    }

    private func runProbe(reason: RouteReason) async {
        // 循环而非尾递归：递归时 defer 尚未复位 isProbing，折叠的
        // 补探会在 guard 处被吞掉。循环体退出时 defer 复位，下轮补探。
        var currentReason = reason
        while true {
            guard let profile, !isProbing else { return }
            isProbing = true
            defer { isProbing = false }
            let kinds = profile.configuredChannels
            var results: [ChannelProbeResult] = []
            await withTaskGroup(of: ChannelProbeResult.self) { group in
                for kind in kinds {
                    guard let url = profile.url(for: kind) else { continue }
                    group.addTask { @MainActor in
                        await self.probe(kind, url)
                    }
                }
                for await result in group {
                    results.append(result)
                }
            }
            guard !Task.isCancelled else { return }
            let resultMap = Dictionary(results.map { ($0.kind, $0) },
                                       uniquingKeysWith: { first, _ in first })
            lastResults = resultMap
            transportFailures = 0
            socketFailures = 0

            if let locked = profile.mode.lockedKind, !(resultMap[locked]?.ok ?? false) {
                onChannelUnavailable?(profile.mode)
            }

            if let decision = ServerProfileLogic.route(
                mode: profile.mode,
                configured: kinds,
                probed: resultMap,
                current: currentChannel) {
                if currentReason == .manual || cooldownElapsed(now: Date()) {
                    lastAutoSwitchAt = Date()
                    onRouteDecision?(decision, currentReason)
                }
            }

            guard let next = pendingReason else { return }
            pendingReason = nil
            currentReason = next
        }
    }

    private func cooldownElapsed(now: Date) -> Bool {
        guard let last = lastAutoSwitchAt else { return true }
        return now.timeIntervalSince(last) >= cooldownSeconds
    }

    // MARK: - Failure feed

    /// HTTP 链路判定：连续 2 次网络层失败触发重探测；任何一次拿到
    /// HTTP 响应即清零（≥400 证明可达，不算链路失败，F16）。
    func noteTransportResult(_ ok: Bool) {
        if ok {
            transportFailures = 0
            return
        }
        transportFailures += 1
        if transportFailures >= transportFailureThreshold {
            transportFailures = 0
            probeNow(reason: .transportFailure)
        }
    }

    /// WS 重连失败计数：达到阈值触发重探测并清零（socket 内部计数
    /// 在收到入站帧时自行归零，此处按调用次数累计）。
    func noteSocketReconnectFailure(attempt: Int) {
        socketFailures += 1
        if socketFailures >= socketFailureThreshold {
            socketFailures = 0
            probeNow(reason: .socketFailure)
        }
    }

    // MARK: - Default probe

    /// 匿名探测 `GET /api/health`：3s 超时、不带 token（不触发续期）。
    /// 拿到 HTTP 响应即视为可达（SETUP_REQUIRED 标注「可达但未初始化」；
    /// ≥400 与解析失败同样证明链路通）。失败文案只含错误类别，
    /// 绝不含服务器地址（§6.4）。
    nonisolated static func defaultProbe(kind: ChannelKind, url: URL) async -> ChannelProbeResult {
        let client = APIClient(baseURL: url, token: nil)
        let started = Date()
        func elapsedMS() -> Int? {
            Int(Date().timeIntervalSince(started) * 1000)
        }
        do {
            let health: HealthStatus = try await client.send(
                method: "GET", path: "/api/health", anonymous: true, timeout: 3)
            return .reachable(kind, latencyMS: elapsedMS(), setupRequired: health.setupRequired)
        } catch let error as APIError {
            let latency = elapsedMS()
            if error.code == "SETUP_REQUIRED" {
                return .reachable(kind, latencyMS: latency, setupRequired: true)
            }
            if error.status >= 400 || error.code == "DECODE" {
                return .reachable(kind, latencyMS: latency)
            }
            logProbeFailure(kind: kind, code: error.code)
            return .failed(kind, errorText: "无法连接")
        } catch {
            logProbeFailure(kind: kind, code: "UNKNOWN")
            return .failed(kind, errorText: "无法连接")
        }
    }

    /// OSLog 只记通道与错误码，不记地址（§6.4 日志纪律）。
    private static func logProbeFailure(kind: ChannelKind, code: String) {
        log.error("probe failed kind=\(kind.rawValue, privacy: .public) code=\(code, privacy: .public)")
    }
}
