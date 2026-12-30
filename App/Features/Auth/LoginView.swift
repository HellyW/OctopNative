import SwiftUI

/// Sign-in flow as a three-step guide: server address → credentials →
/// MFA (only when the account has a second factor). One screen asks
/// one thing; validation happens per step and the next step only
/// opens when the previous one passed. All server interaction lives
/// in `AppSession` — this view only moves between steps.
struct LoginView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var serverFieldFocused: Bool
    @FocusState private var usernameFieldFocused: Bool

    @State private var serverText = ""
    @State private var username = ""
    @State private var password = ""
    @State private var captchaToken = ""
    @State private var captcha: CaptchaConfig?
    @State private var serverChecked = false
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var step: LoginStep = .server
    /// Direction of the last step change, so back navigation slides
    /// the other way instead of replaying the forward animation.
    @State private var stepForward = true

    @State private var mfaToken: String?
    @State private var mfaMethods: [String] = []
    @State private var mfaMethod = "totp"
    @State private var mfaCode = ""

    private enum LoginStep: Int {
        case server = 0
        case account = 1
        case mfa = 2
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacingXXL) {
                    brandHeader
                    stepIndicator
                    stepContent
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(Theme.destructive)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, Theme.spacingXL)
                .padding(.top, Theme.spacingXXL)
                .padding(.bottom, Theme.spacingXXXL)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
                .animation(
                    Theme.standard(reduceMotion: reduceMotion),
                    value: errorMessage
                )
                .animation(
                    Theme.standard(reduceMotion: reduceMotion),
                    value: step
                )
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.bg)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if serverText.isEmpty {
                    serverText = session.savedBaseURLString
                }
                if username.isEmpty {
                    username = session.savedUsername
                }
            }
        }
    }

    // MARK: - Brand + step indicator

    private var brandHeader: some View {
        VStack(spacing: Theme.spacingM) {
            Image("LaunchMascot")
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
            Image("LaunchWordmark")
                .resizable()
                .scaledToFit()
                .frame(height: 24)
        }
        .frame(maxWidth: .infinity)
    }

    /// Two visible stages (server, account); MFA continues inside the
    /// account stage when required. The filled segments show where
    /// the user is, not marketing decoration.
    private var stepIndicator: some View {
        VStack(spacing: Theme.spacingS) {
            HStack(spacing: Theme.spacingS) {
                segment(isFilled: true)
                segment(isFilled: step != .server)
            }
            HStack(spacing: Theme.spacingXS) {
                Text("服务器")
                    .foregroundStyle(step == .server ? Theme.textPrimary : Theme.textTertiary)
                Spacer()
                Text("账号")
                    .foregroundStyle(step == .server ? Theme.textTertiary : Theme.textPrimary)
            }
            .font(.caption2.weight(.medium))
        }
        .padding(.bottom, Theme.spacingS)
    }

    private func segment(isFilled: Bool) -> some View {
        Capsule()
            .fill(isFilled ? Theme.accent : Theme.overlayPressed)
            .frame(height: 3)
            .frame(maxWidth: .infinity)
    }

    // MARK: - Steps

    @ViewBuilder
    private var stepContent: some View {
        // Steps slide in reading order: forward from the right, back
        // to the left. One field group per screen.
        ZStack {
            switch step {
            case .server:
                serverStep
                    .transition(stepTransition(forward: stepForward))
            case .account:
                accountStep
                    .transition(stepTransition(forward: stepForward))
            case .mfa:
                mfaStep
                    .transition(stepTransition(forward: stepForward))
            }
        }
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: step
        )
    }

    private func stepTransition(forward: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return forward
            ? .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity))
            : .asymmetric(
                insertion: .move(edge: .leading).combined(with: .opacity),
                removal: .move(edge: .trailing).combined(with: .opacity))
    }

    /// 第一步：服务器地址。校验通过后自动进入第二步；验证码配置
    /// 也在这一步带出。
    private var serverStep: some View {
        VStack(alignment: .leading, spacing: Theme.spacingXXL) {
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                Text("连接服务器")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("填你自托管 Octop 的地址，例如 example.com:8080")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
            VStack(alignment: .leading, spacing: Theme.spacingM) {
                TextField(
                    "服务器地址",
                    text: $serverText
                )
                .focused($serverFieldFocused)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, Theme.spacingM)
                .frame(minHeight: Theme.minTouchTarget)
                .background(
                    Theme.fill,
                    in: RoundedRectangle(
                        cornerRadius: Theme.radiusField,
                        style: .continuous)
                )
                .onChange(of: serverText) { _, _ in
                    serverChecked = false
                    captcha = nil
                    captchaToken = ""
                }
                .onSubmit { Task { await checkServer() } }
                if serverChecked {
                    Label("服务器可达", systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.success)
                        .transition(.opacity)
                }
                if let captcha, captcha.isConfigured {
                    // Notice only — the token field lives on the
                    // account step, next to the credentials it signs.
                    Label("该服务器已启用验证码，下一步需填入 captcha token",
                          systemImage: "shield.lefthalf.filled")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .transition(.opacity)
                }
            }
            Button {
                Haptics.light()
                Task { await checkServer() }
            } label: {
                HStack {
                    Spacer()
                    Group {
                        if isBusy {
                            ProgressView()
                                .tint(Theme.textInverse)
                                .transition(.opacity)
                        } else {
                            Text(serverChecked ? "继续" : "校验服务器")
                                .transition(.opacity)
                        }
                    }
                    Spacer()
                }
                .frame(minHeight: Theme.minTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.primaryAction)
            .disabled(
                isBusy
                    || serverText.trimmingCharacters(in: .whitespaces).isEmpty
            )
            .animation(
                Theme.quick(reduceMotion: reduceMotion),
                value: isBusy
            )
        }
    }

    /// 第二步：账号密码。MFA 需要时由 `login()` 切入第三步。
    private var accountStep: some View {
        VStack(alignment: .leading, spacing: Theme.spacingXXL) {
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                Text("登录账号")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("使用这台服务器上的 Octop 账号")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
            VStack(alignment: .leading, spacing: Theme.spacingM) {
                TextField("用户名", text: $username)
                    .focused($usernameFieldFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    .padding(.horizontal, Theme.spacingM)
                    .frame(minHeight: Theme.minTouchTarget)
                    .background(
                        Theme.fill,
                        in: RoundedRectangle(
                            cornerRadius: Theme.radiusField,
                            style: .continuous)
                    )
                SecureField("密码", text: $password)
                    .textContentType(.password)
                    .padding(.horizontal, Theme.spacingM)
                    .frame(minHeight: Theme.minTouchTarget)
                    .background(
                        Theme.fill,
                        in: RoundedRectangle(
                            cornerRadius: Theme.radiusField,
                            style: .continuous)
                    )
                    .onSubmit {
                        if canLogin, !isBusy {
                            Task { await login() }
                        }
                    }
                if let captcha, captcha.isConfigured {
                    // The token the server asked for — reachable right
                    // where it is used, after the server step passed.
                    VStack(alignment: .leading, spacing: Theme.spacingXS) {
                        TextField("captcha token", text: $captchaToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, Theme.spacingM)
                            .frame(minHeight: Theme.minTouchTarget)
                            .background(
                                Theme.fill,
                                in: RoundedRectangle(
                                    cornerRadius: Theme.radiusField,
                                    style: .continuous)
                            )
                        Text("在网页端完成验证后，把得到的 token 粘贴到这里。")
                            .font(.caption2)
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .transition(.opacity)
                }
            }
            Button {
                Haptics.light()
                Task { await login() }
            } label: {
                HStack {
                    Spacer()
                    Group {
                        if isBusy {
                            ProgressView()
                                .tint(Theme.textInverse)
                                .transition(.opacity)
                        } else {
                            Text("登录")
                                .transition(.opacity)
                        }
                    }
                    Spacer()
                }
                .frame(minHeight: Theme.minTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.primaryAction)
            .disabled(isBusy || !canLogin)
            .animation(
                Theme.quick(reduceMotion: reduceMotion),
                value: isBusy
            )
            Button {
                Haptics.selection()
                goBackToServer()
            } label: {
                Text("更换服务器")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(minHeight: Theme.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .disabled(isBusy)
        }
    }

    /// 第三步（按需）：两步验证。方式选择、验证码或恢复码。
    private var mfaStep: some View {
        VStack(alignment: .leading, spacing: Theme.spacingXXL) {
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                Text("两步验证")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("这个账号开启了二次验证")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
            VStack(alignment: .leading, spacing: Theme.spacingM) {
                if mfaMethods.contains("totp")
                    && mfaMethods.contains("recovery") {
                    Picker("方式", selection: $mfaMethod) {
                        Text("验证器").tag("totp")
                        Text("恢复码").tag("recovery")
                    }
                    .pickerStyle(.segmented)
                }
                TextField(
                    mfaMethod == "totp" ? "6 位验证码" : "恢复码",
                    text: $mfaCode
                )
                .keyboardType(
                    mfaMethod == "totp" ? .numberPad : .default)
                .textContentType(.oneTimeCode)
                .autocorrectionDisabled()
                .padding(.horizontal, Theme.spacingM)
                .frame(minHeight: Theme.minTouchTarget)
                .background(
                    Theme.fill,
                    in: RoundedRectangle(
                        cornerRadius: Theme.radiusField,
                        style: .continuous)
                )
                Button {
                    Haptics.light()
                    Task { await verifyMfa() }
                } label: {
                    Group {
                        if isBusy {
                            ProgressView()
                                .tint(Theme.textInverse)
                                .transition(.opacity)
                        } else {
                            Text("验证并登录")
                                .transition(.opacity)
                        }
                    }
                    .frame(minWidth: 120)
                    .frame(minHeight: Theme.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.primaryAction)
                .disabled(
                    isBusy
                        || mfaCode
                            .trimmingCharacters(in: .whitespaces)
                            .isEmpty
                )
                .animation(
                    Theme.quick(reduceMotion: reduceMotion),
                    value: isBusy
                )
                Button {
                    Haptics.selection()
                    goBackToAccount()
                } label: {
                    Text("返回重新登录")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(minHeight: Theme.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .disabled(isBusy)
            }
        }
    }

    // MARK: - Actions

    private var canLogin: Bool {
        !serverText.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
            && !password.isEmpty
    }

    private func go(_ newStep: LoginStep, forward: Bool) {
        stepForward = forward
        withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
            step = newStep
        }
    }

    private func goBackToServer() {
        // The old server's context must not leak into the next one.
        errorMessage = nil
        serverChecked = false
        captcha = nil
        captchaToken = ""
        password = ""
        clearMfaContext()
        go(.server, forward: false)
    }

    /// Back from MFA to a fresh credential attempt on the same server.
    private func goBackToAccount() {
        errorMessage = nil
        clearMfaContext()
        go(.account, forward: false)
    }

    private func clearMfaContext() {
        mfaToken = nil
        mfaMethods = []
        mfaCode = ""
    }

    private func checkServer() async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        let requested = serverText
        defer { isBusy = false }
        do {
            let config = try await session.checkServer(baseURLString: requested)
            // The address changed while we were checking: this
            // answer belongs to a request the user abandoned.
            guard requested == serverText else { return }
            captcha = config
            serverChecked = true
            Haptics.success()
            // 校验通过即前进：一步只问一件事。
            go(.account, forward: true)
            usernameFieldFocused = true
        } catch let error as APIError {
            guard requested == serverText else { return }
            Haptics.error()
            errorMessage = error.displayMessage
        } catch {
            guard requested == serverText else { return }
            Haptics.error()
            errorMessage = error.localizedDescription
        }
    }

    private func login() async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        let requested = serverText
        defer { isBusy = false }
        do {
            if !serverChecked {
                let config = try await session.checkServer(baseURLString: requested)
                guard requested == serverText else { return }
                captcha = config
                serverChecked = true
            }
            let outcome = try await session.login(
                baseURLString: requested,
                username: username.trimmingCharacters(in: .whitespaces),
                password: password,
                captchaToken: captchaToken.isEmpty ? nil : captchaToken
            )
            guard requested == serverText else { return }
            switch outcome {
            case .signedIn:
                Haptics.success()
            case .mfaRequired(let token, let methods, _):
                Haptics.selection()
                mfaToken = token
                mfaMethods = methods
                mfaMethod = methods.contains("totp") ? "totp" : (methods.first ?? "totp")
                mfaCode = ""
                go(.mfa, forward: true)
            }
        } catch let error as APIError {
            guard requested == serverText else { return }
            Haptics.error()
            errorMessage = error.displayMessage
        } catch {
            guard requested == serverText else { return }
            Haptics.error()
            errorMessage = error.localizedDescription
        }
    }

    private func verifyMfa() async {
        guard let mfaToken, !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await session.verifyMfa(
                mfaToken: mfaToken,
                method: mfaMethod,
                code: mfaCode.trimmingCharacters(in: .whitespaces)
            )
            Haptics.success()
        } catch let error as APIError {
            Haptics.error()
            errorMessage = error.displayMessage
        } catch {
            Haptics.error()
            errorMessage = error.localizedDescription
        }
    }
}
