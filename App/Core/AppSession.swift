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

    private func makeCache() -> CacheStore? {
        guard let baseURL, let user, !user.id.isEmpty || !user.username.isEmpty else { return nil }
        return CacheStore(scope: CacheKey.scope(
            server: baseURL.absoluteString, userID: user.id, username: user.username))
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
    }

    init() {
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

    func login(
        baseURLString: String,
        username: String,
        password: String,
        captchaToken: String?
    ) async throws -> LoginOutcome {
        guard let base = APIClient.normalizeBaseURL(baseURLString) else {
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
            return .mfaRequired(token: mfaToken, methods: response.methods, userHint: response.userHint)
        }
        guard let token = response.accessToken, let loggedInUser = response.user else {
            throw APIError(status: 0, code: "DECODE", message: "登录响应不完整")
        }
        completeLogin(base: base, token: token, user: loggedInUser, username: username)
        return .signedIn
    }

    private var pendingBaseURL: URL?
    private var pendingUsername: String?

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
        guard let base = pendingBaseURL else {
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
            username: pendingUsername ?? loggedInUser.username
        )
        pendingBaseURL = nil
        pendingUsername = nil
    }

    private func completeLogin(base: URL, token: String, user: OctopUser, username: String) {
        KeychainStore.save(base.absoluteString, for: .baseURL)
        KeychainStore.save(token, for: .accessToken)
        KeychainStore.save(username, for: .username)
        cacheUser(user)
        api = makeClient(base: base, token: token)
        baseURL = base
        self.user = user
        enterSignedInState()
    }

    // MARK: - Notifications session socket

    private func startNotifications() {
        guard let api else { return }
        capabilities.configure(
            server: api.baseURL.absoluteString,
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
