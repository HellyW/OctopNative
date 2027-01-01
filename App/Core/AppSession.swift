import Foundation
import SwiftUI

/// Owns the signed-in state, the API client, and credential persistence.
///
/// Session restore rule (docs/API.md): only 401 or 403 `USER_DISABLED`
/// ends the session. Network errors / 5xx keep it, using the profile
/// cached from the last successful login or `/api/auth/me`.
@MainActor
final class AppSession: ObservableObject {
    enum State: Equatable {
        case restoring
        case signedOut
        case signedIn
    }

    enum LoginOutcome {
        case signedIn
        case mfaRequired(token: String, methods: [String], userHint: String?)
    }

    @Published private(set) var state: State = .restoring
    @Published private(set) var user: OctopUser?
    @Published private(set) var baseURL: URL?
    /// Bumped on every `dashboard_push`; the conversation list reloads.
    @Published private(set) var unreadRefreshToken = 0

    /// 服务器通道配置（UserDefaults；非凭据）。登出时保留。
    @Published private(set) var profile: ServerProfile?
    /// 当前生效通道。
    @Published private(set) var currentChannel: ChannelKind?
    /// 通道连接纪元：每次（重）建链路 +1，视图据此重建 socket / 重拉
    /// 列表（同通道重连也通知，epoch 单调去重）。
    @Published private(set) var channelEpoch = 0
    /// 顶部轻提示文本（自动切换 / 通道不可用），2s 自动清除。
    @Published private(set) var channelNotice: String?
    /// 自动切换轻提示开关（§10.2 设置项，默认开）。
    @Published var showChannelNotice = true

    /// 选路引擎：探测/防抖/失败计数在此，切换执行在本类。
    let channelMonitor: ChannelMonitor

    /// Set from the scene phase. Foreground pushes only refresh the
    /// list; background pushes also post a local notification.
    var isForeground = true

    private var sessionSocket: SessionSocket?
    /// Per-server capability verdicts (greyed + upgrade guidance).
    let capabilities = CapabilityStore()
    /// Session socket for the connect-apps probe page.
    var probeSocket: SessionSocket? { sessionSocket }

    private(set) var api: APIClient?

    /// Prefill values for the login form (kept across sign-out).
    var savedBaseURLString: String {
        KeychainStore.load(.baseURL) ?? ""
    }

    var savedUsername: String {
        KeychainStore.load(.username) ?? ""
    }

    /// The API client and cache belong to one login, never to the device.
    private(set) var cache: CacheStore?

    /// 隔离键用 profile.id（§6.2）：内网/外网入口共享同一份缓存与
    /// 能力状态；签名不变、语义变化，旧 URL 键数据自然不可见
    /// （沿 cache v1→v2 遗弃先例）。
    private func makeCache() -> CacheStore? {
        guard let profile, let user, !user.id.isEmpty || !user.username.isEmpty else { return nil }
        return CacheStore(scope: CacheKey.scope(
            server: profile.id.uuidString, userID: user.id, username: user.username))
    }

    private func enterSignedInState() {
        guard let cache = makeCache() else {
            api = nil
            state = .signedOut
            return
        }
        self.cache = cache
        state = .signedIn
        startNotifications()
        if let profile {
            channelMonitor.start(profile: profile, current: currentChannel)
            channelMonitor.probeNow(reason: .startup)
        }
    }

    init() {
        channelMonitor = ChannelMonitor(
            probe: { kind, url in
                await ChannelMonitor.defaultProbe(kind: kind, url: url)
            })
        channelMonitor.onRouteDecision = { [weak self] kind, reason in
            self?.switchChannel(to: kind, manual: reason == .manual)
        }
        channelMonitor.onChannelUnavailable = { [weak self] mode in
            self?.showNotice("「\(mode.label)」通道当前不可用，可在设置中切回自动选路")
        }
        Task { await restore() }
    }

    // MARK: - Restore

    func restore() async {
        guard let baseString = KeychainStore.load(.baseURL),
              let base = APIClient.normalizeBaseURL(baseString),
              let token = KeychainStore.load(.accessToken), !token.isEmpty else {
            state = .signedOut
            return
        }
        migrateProfileIfNeeded(legacyBaseURLString: baseString)
        guard let profile else {
            state = .signedOut
            return
        }
        // 保底直连：探测尚未完成前先按上次会话地址建链（两通道全
        // 不通时 route 返回 nil，不能因此卡在 restoring）。
        let guessed = ServerProfileLogic.guessChannel(host: base.host ?? "")
        let initialKind = profile.configuredChannels.contains(guessed)
            ? guessed
            : (profile.configuredChannels.first ?? guessed)
        currentChannel = initialKind
        let client = makeClient(base: base, token: token)
        api = client
        baseURL = base
        user = loadCachedUser()
        do {
            let me: OctopUser = try await client.send(method: "GET", path: "/api/auth/me")
            user = me
            cacheUser(me)
            enterSignedInState()
        } catch let error as APIError where error.isUnauthorized || error.isUserDisabled {
            await clearCredentials()
        } catch {
            // Keep the cached profile on transient network/server errors.
            enterSignedInState()
        }
    }

    /// 老用户无感迁移（F7）：Keychain 有地址而 UserDefaults 无
    /// profile 时归类生成，不重新登录；已有 profile 直接沿用。
    private func migrateProfileIfNeeded(legacyBaseURLString: String) {
        if let existing = ServerProfile.load() {
            profile = existing
            return
        }
        let migrated = ServerProfile.migrating(
            legacyBaseURLString: legacyBaseURLString, id: UUID())
        ServerProfile.save(migrated)
        profile = migrated
    }

    // MARK: - Server check & login

    /// Validates the server address via the public health endpoint and
    /// reports the captcha configuration, if any.
    func checkServer(baseURLString: String) async throws -> CaptchaConfig? {
        guard let base = APIClient.normalizeBaseURL(baseURLString) else {
            throw APIError(status: 0, code: "BAD_URL", message: "服务器地址无效")
        }
        let anonymous = APIClient(baseURL: base, token: nil)
        let health: HealthStatus = try await anonymous.send(
            method: "GET", path: "/api/health", anonymous: true
        )
        if health.setupRequired {
            throw APIError(
                status: 503, code: "SETUP_REQUIRED",
                message: "服务器尚未初始化，请先在网页控制台完成设置。"
            )
        }
        let captcha: CaptchaConfig? = try? await anonymous.send(
            method: "GET", path: "/api/auth/captcha", anonymous: true
        )
        return captcha
    }

    private struct LoginBody: Encodable {
        var username: String
        var password: String
        var captchaToken: String?

        enum CodingKeys: String, CodingKey {
            case username, password
            case captchaToken = "captcha_token"
        }
    }

    /// 登录。`draft` 为登录页构造的通道配置；MFA 分支暂存 draft 与
    /// 选中通道，verifyMfa 后带同一 draft 完成登录。
    func login(
        profile draft: ServerProfile,
        channel: ChannelKind,
        username: String,
        password: String,
        captchaToken: String?
    ) async throws -> LoginOutcome {
        guard let base = draft.url(for: channel) else {
            throw APIError(status: 0, code: "BAD_URL", message: "服务器地址无效")
        }
        let anonymous = APIClient(baseURL: base, token: nil)
        let trimmedCaptcha = captchaToken?.trimmingCharacters(in: .whitespaces)
        let body = LoginBody(
            username: username,
            password: password,
            captchaToken: (trimmedCaptcha?.isEmpty == false) ? trimmedCaptcha : nil
        )
        let response: LoginResponse = try await anonymous.send(
            method: "POST", path: "/api/auth/login", body: body, anonymous: true
        )
        if response.mfaRequired, let mfaToken = response.mfaToken {
            // Remember the server so MFA verify targets the same instance.
            pendingBaseURL = base
            pendingUsername = username
            pendingProfile = draft
            pendingChannel = channel
            return .mfaRequired(token: mfaToken, methods: response.methods, userHint: response.userHint)
        }
        guard let token = response.accessToken, let loggedInUser = response.user else {
            throw APIError(status: 0, code: "DECODE", message: "登录响应不完整")
        }
        completeLogin(
            base: base, token: token, user: loggedInUser, username: username,
            draft: draft, channel: channel)
        return .signedIn
    }

    private var pendingBaseURL: URL?
    private var pendingUsername: String?
    private var pendingProfile: ServerProfile?
    private var pendingChannel: ChannelKind?

    private struct MfaVerifyBody: Encodable {
        var mfaToken: String
        var method: String
        var code: String

        enum CodingKeys: String, CodingKey {
            case method, code
            case mfaToken = "mfa_token"
        }
    }

    func verifyMfa(mfaToken: String, method: String, code: String) async throws {
        guard let base = pendingBaseURL, let draft = pendingProfile,
              let channel = pendingChannel else {
            throw APIError(status: 0, code: "NO_SERVER", message: "请重新登录")
        }
        let anonymous = APIClient(baseURL: base, token: nil)
        let body = MfaVerifyBody(mfaToken: mfaToken, method: method, code: code)
        let response: LoginResponse = try await anonymous.send(
            method: "POST", path: "/api/auth/mfa/verify", body: body, anonymous: true
        )
        guard let token = response.accessToken, let loggedInUser = response.user else {
            throw APIError(status: 0, code: "DECODE", message: "登录响应不完整")
        }
        completeLogin(
            base: base, token: token, user: loggedInUser,
            username: pendingUsername ?? loggedInUser.username,
            draft: draft, channel: channel)
        pendingBaseURL = nil
        pendingUsername = nil
        pendingProfile = nil
        pendingChannel = nil
    }

    private func completeLogin(
        base: URL,
        token: String,
        user: OctopUser,
        username: String,
        draft: ServerProfile,
        channel: ChannelKind
    ) {
        let effective = consolidateProfile(draft)
        ServerProfile.save(effective)
        profile = effective
        KeychainStore.save(base.absoluteString, for: .baseURL)
        KeychainStore.save(token, for: .accessToken)
        KeychainStore.save(username, for: .username)
        cacheUser(user)
        api = makeClient(base: base, token: token)
        baseURL = base
        currentChannel = channel
        self.user = user
        enterSignedInState()
    }

    /// 同实例登录沿用已有 profile（id/mode 不变 → 缓存与能力隔离键
    /// 不劈叉）；任一通道地址命中即视为同一实例，否则按新实例建档。
    private func consolidateProfile(_ draft: ServerProfile) -> ServerProfile {
        guard let existing = ServerProfile.load() else { return draft }
        let draftURLs = [draft.intranetURL, draft.extranetURL].compactMap { $0 }
        let existingURLs = [existing.intranetURL, existing.extranetURL].compactMap { $0 }
        guard !draftURLs.isEmpty,
              !Set(existingURLs).isDisjoint(with: draftURLs) else {
            return draft
        }
        var merged = existing
        if draft.intranetURL != nil { merged.intranetURL = draft.intranetURL }
        if draft.extranetURL != nil { merged.extranetURL = draft.extranetURL }
        return merged
    }

    /// 单通道探测（登录页「测试」按钮 / 设置页状态行共用）。
    /// SETUP_REQUIRED 不抛错：返回 setupRequired=true 的可达结果，
    /// 与登录准入 checkServer 的「未初始化即拒绝」是两个语义（F2）。
    func probeChannel(_ urlString: String, kind: ChannelKind) async -> ChannelProbeResult {
        guard let base = APIClient.normalizeBaseURL(urlString) else {
            return .failed(kind, errorText: "地址无效")
        }
        return await ChannelMonitor.defaultProbe(kind: kind, url: base)
    }

    // MARK: - Notifications session socket

    private func startNotifications() {
        guard let api else { return }
        // 能力键随 profile.id 隔离（§6.2）：换实例才重探，换通道不重置。
        capabilities.configure(
            server: profile?.id.uuidString ?? api.baseURL.absoluteString,
            username: user?.username ?? savedUsername)
        sessionSocket?.disconnect()
        let socket = SessionSocket(baseURL: api.baseURL) { [weak self] in
            self?.api?.token ?? ""
        }
        socket.onDashboardPush = { [weak self] _, _, text, agentName in
            guard let self else { return }
            self.unreadRefreshToken += 1
            if !self.isForeground, !text.isEmpty {
                LocalNotifier.post(title: agentName ?? "Octop", body: text)
            }
        }
        socket.onDevicePresence = { [weak self] in
            self?.capabilities.mark(.connectApps, .supported)
        }
        sessionSocket = socket
        socket.connect()
        LocalNotifier.requestAuthorization()
    }

    private func stopNotifications() {
        sessionSocket?.disconnect()
        sessionSocket = nil
    }

    /// Local unread state changed (mark-read); refresh the list.
    func noteUnreadChanged() {
        unreadRefreshToken += 1
    }

    /// Applies an updated profile (e.g. after PATCH /api/auth/me).
    func updateUser(_ updated: OctopUser) {
        user = updated
        cacheUser(updated)
    }

    /// Applies the `avatar_url` returned by avatar upload/delete
    /// without a full profile refetch. The `?v=` cache-buster in
    /// the URL makes image views reload immediately.
    func applyAvatarURL(_ avatarURL: String?) {
        guard var current = user else { return }
        current.avatarURL = avatarURL
        user = current
        cacheUser(current)
    }

    // MARK: - Channels

    /// 执行通道切换（自动决策或手动）：换 APIClient baseURL → 重建
    /// SessionSocket 与能力配置 → epoch +1 通知视图层重连/重拉。
    /// 自动决策的冷却已在 monitor 决策层保证；manual 直通。
    func switchChannel(to kind: ChannelKind, manual: Bool) {
        guard let profile, profile.url(for: kind) != nil else { return }
        guard let token = api?.token ?? KeychainStore.load(.accessToken), !token.isEmpty else {
            return
        }
        let base = profile.url(for: kind)!
        let client = makeClient(base: base, token: token)
        api = client
        baseURL = base
        currentChannel = kind
        channelMonitor.setCurrentChannel(kind)
        startNotifications()
        channelEpoch += 1
        if !manual {
            showNotice("已切换到\(kind.label)通道")
        }
    }

    /// 设置页保存通道配置：持久化 → 更新监视器 → 立即探测；决策
    /// 与当前通道不同时经 onRouteDecision 执行切换（manual 绕过冷却）。
    func applyProfileEdit(_ edited: ServerProfile) {
        ServerProfile.save(edited)
        profile = edited
        channelMonitor.updateProfile(edited)
        channelMonitor.probeNow(reason: .manual)
    }

    private var noticeClearTask: Task<Void, Never>?

    /// 顶部轻提示：2s 自动清除；§10.2 开关关闭时不展示。
    private func showNotice(_ text: String) {
        guard showChannelNotice else { return }
        channelNotice = text
        noticeClearTask?.cancel()
        noticeClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.channelNotice = nil
        }
    }

    // MARK: - Logout

    func logout() async {
        if let api {
            try? await api.sendVoid(method: "POST", path: "/api/auth/logout")
        }
        await clearCredentials()
    }

    /// Local sign-out after a 401 seen by a feature screen.
    func handleUnauthorized() async {
        await clearCredentials()
    }

    private func clearCredentials() async {
        channelMonitor.stop()
        stopNotifications()
        KeychainStore.delete(.accessToken)
        KeychainStore.delete(.cachedUser)
        api = nil
        // Invalidate the departing login's actor: the atomic clear
        // also flips it closed, so writes captured before the switch
        // (old chat pages, in-flight list loads) can never land in
        // the database afterwards. Other accounts' scopes are
        // untouched — the deletion targets this scope's rows only.
        let departingCache = cache
        cache = nil
        user = nil
        await departingCache?.invalidate()
        state = .signedOut
        // baseURL / username stay in the Keychain to prefill the form.
    }

    // MARK: - Helpers

    private func makeClient(base: URL, token: String) -> APIClient {
        let client = APIClient(baseURL: base, token: token)
        // Only the current login's client may persist a renewed
        // token; a stray request on a replaced client must not
        // overwrite the new account's Keychain entry.
        client.onTokenRenewed = { [weak self, weak client] renewed in
            guard let self, self.api === client else { return }
            KeychainStore.save(renewed, for: .accessToken)
        }
        // Transport verdicts feed the routing engine only from the
        // live client; replaced clients' stray results are dropped.
        client.onTransportResult = { [weak self, weak client] ok in
            guard let self, self.api === client else { return }
            self.channelMonitor.noteTransportResult(ok)
        }
        return client
    }

    private func cacheUser(_ user: OctopUser) {
        if let data = try? JSONEncoder().encode(user),
           let text = String(data: data, encoding: .utf8) {
            KeychainStore.save(text, for: .cachedUser)
        }
    }

    private func loadCachedUser() -> OctopUser? {
        guard let text = KeychainStore.load(.cachedUser),
              let data = text.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(OctopUser.self, from: data)
    }
}
