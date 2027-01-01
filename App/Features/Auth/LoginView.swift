import SwiftUI

/// Sign-in flow as a three-step guide: server address → credentials →
/// MFA (only when the account has a second factor). One screen asks
/// one thing; validation happens per step and the next step only
/// opens when the previous one passed. All server interaction lives
/// in `AppSession` — this view only moves between steps.
struct LoginView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var usernameFieldFocused: Bool

    @State private var intranetText = ""
    @State private var extranetText = ""
    @State private var intranetProbe: ChannelProbeResult?
    @State private var extranetProbe: ChannelProbeResult?
    @State private var testingChannels: Set<ChannelKind> = []
    @State private var selectedChannel: ChannelKind?
    @State private var pendingDraft: ServerProfile?
    @State private var plaintextAcknowledged = false
    @State private var showPlaintextWarning = false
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
    /// Bumped on every inline error; drives the form card shake.
    @State private var shakeTrigger: CGFloat = 0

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
                        .padding(Theme.spacingXL)
                        .clipShape(RoundedRectangle(
                            cornerRadius: Theme.radiusCard,
                            style: .continuous))
                        .themeRaisedCard(radius: Theme.radiusCard)
                        .modifier(ErrorShakeEffect(animatableData: shakeTrigger))
                    if let errorMessage {
                        Text(errorMessage)
                            .font(Typography.caption)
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
                .onChange(of: errorMessage) { _, newValue in
                    // One sideways shake draws the eye to the inline
                    // error; Reduce Motion keeps the quiet red text.
                    guard newValue != nil, !reduceMotion else { return }
                    withAnimation(Theme.press(reduceMotion: false)) {
                        shakeTrigger += 1
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.bg)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if intranetText.isEmpty {
                    intranetText = session.profile?.intranetURL ?? ""
                }
                if extranetText.isEmpty {
                    extranetText = session.profile?.extranetURL ?? ""
                }
                // 无 profile 的老配置（理论少见）：按归类填进对应字段。
                if intranetText.isEmpty, extranetText.isEmpty,
                   !session.savedBaseURLString.isEmpty,
                   let base = APIClient.normalizeBaseURL(session.savedBaseURLString) {
                    switch ServerProfileLogic.guessChannel(host: base.host ?? "") {
                    case .intranet: intranetText = base.absoluteString
                    case .extranet: extranetText = base.absoluteString
                    }
                }
                if username.isEmpty {
                    username = session.savedUsername
                }
            }
        }
    }

    // MARK: - Brand + step indicator

    /// The hero block sits upper-centre and breathes down when the
    /// keyboard takes the screen (the username field's focus is the
    /// observable proxy for that).
    private var brandHeader: some View {
        VStack(spacing: Theme.spacingM) {
            Image("LaunchMascot")
                .resizable()
                .scaledToFit()
                .frame(width: headerCompact ? 56 : 88, height: headerCompact ? 56 : 88)
            Image("LaunchWordmark")
                .resizable()
                .scaledToFit()
                .frame(height: headerCompact ? 20 : 24)
            if !headerCompact {
                Text("连接你的专属 AI 专家")
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(Theme.enter(reduceMotion: reduceMotion), value: headerCompact)
    }

    private var headerCompact: Bool {
        usernameFieldFocused || step != .server
    }

    /// Two visible stages (server, account); MFA continues inside the
    /// account stage when required. A hairline track with dots shows
    /// where the user is, not marketing decoration.
    private var stepIndicator: some View {
        VStack(spacing: Theme.spacingS) {
            HStack(spacing: 0) {
                stepDot(isFilled: true)
                Rectangle()
                    .fill(step != .server ? Theme.accent : Theme.overlayPressed)
                    .frame(height: 1.5)
                    .frame(maxWidth: .infinity)
                stepDot(isFilled: step != .server)
            }
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: step
            )
            HStack(spacing: Theme.spacingXS) {
                Text("服务器")
                    .foregroundStyle(step == .server ? Theme.textPrimary : Theme.textTertiary)
                Spacer()
                Text("账号")
                    .foregroundStyle(step == .server ? Theme.textTertiary : Theme.textPrimary)
            }
            .font(Typography.micro.weight(.medium))
        }
        .padding(.bottom, Theme.spacingS)
    }

    private func stepDot(isFilled: Bool) -> some View {
        Circle()
            .fill(isFilled ? Theme.accent : Theme.overlayPressed)
            .frame(width: 8, height: 8)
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

    /// 第一步：服务器通道地址。内网/外网至少填一个，每条可独立
    /// 「测试」；「继续」并行探测并选路，通过后带 draft 进第二步。
    private var serverStep: some View {
        VStack(alignment: .leading, spacing: Theme.spacingXXL) {
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                Text("连接服务器")
                    .font(Typography.title)
                    .foregroundStyle(Theme.textPrimary)
                Text("填你自托管 Octop 的内网或外网地址，至少填一个")
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            VStack(alignment: .leading, spacing: Theme.spacingM) {
                channelField(
                    title: "内网地址",
                    placeholder: "例如 192.168.5.15:18088",
                    text: $intranetText,
                    probe: intranetProbe,
                    kind: .intranet)
                channelField(
                    title: "外网地址",
                    placeholder: "例如 octop.example.com",
                    text: $extranetText,
                    probe: extranetProbe,
                    kind: .extranet)
                if let captcha, captcha.isConfigured {
                    // Notice only — the token field lives on the
                    // account step, next to the credentials it signs.
                    Label("该服务器已启用验证码，下一步需填入 captcha token",
                          systemImage: "shield.lefthalf.filled")
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .transition(.opacity)
                }
            }
            Button {
                Haptics.light()
                Task { await verifyServerStep() }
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
                    || (intranetText.trimmingCharacters(in: .whitespaces).isEmpty
                        && extranetText.trimmingCharacters(in: .whitespaces).isEmpty)
            )
            .animation(
                Theme.quick(reduceMotion: reduceMotion),
                value: isBusy
            )
        }
        .confirmationDialog(
            "外网通道使用明文 http，地址与数据可能被中途截获。仍要继续吗？",
            isPresented: $showPlaintextWarning,
            titleVisibility: .visible
        ) {
            Button("仍要使用") {
                plaintextAcknowledged = true
                Task { await verifyServerStep() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    /// 单条通道输入行：复用 ChannelProbeField（与设置页同组件）。
    private func channelField(
        title: String,
        placeholder: String,
        text: Binding<String>,
        probe: ChannelProbeResult?,
        kind: ChannelKind
    ) -> some View {
        ChannelProbeField(
            title: title,
            placeholder: placeholder,
            text: text,
            probe: probe,
            isTesting: testingChannels.contains(kind),
            onTest: { Task { await testChannel(kind, text: text.wrappedValue) } })
        // 编辑即清该字段的探测结果，避免旧结果误导。
        .onChange(of: text.wrappedValue) { _, _ in
            clearProbe(kind)
        }
    }

    /// 第二步：账号密码。MFA 需要时由 `login()` 切入第三步。
    private var accountStep: some View {
        VStack(alignment: .leading, spacing: Theme.spacingXXL) {
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                Text("登录账号")
                    .font(Typography.title)
                    .foregroundStyle(Theme.textPrimary)
                Text("使用这台服务器上的 Octop 账号")
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            VStack(alignment: .leading, spacing: Theme.spacingM) {
                FormTextField(
                    placeholder: "用户名",
                    text: $username,
                    contentType: .username,
                    autocapitalization: .never,
                    submitLabel: .next,
                    isFocused: $usernameFieldFocused
                )
                FormTextField(
                    placeholder: "密码",
                    text: $password,
                    isSecure: true,
                    contentType: .password,
                    submitLabel: .go,
                    onSubmit: {
                        if canLogin, !isBusy {
                            Task { await login() }
                        }
                    }
                )
                if let captcha, captcha.isConfigured {
                    // The token the server asked for — reachable right
                    // where it is used, after the server step passed.
                    VStack(alignment: .leading, spacing: Theme.spacingXS) {
                        FormTextField(
                            placeholder: "captcha token",
                            text: $captchaToken,
                            autocapitalization: .never
                        )
                        Text("在网页端完成验证后，把得到的 token 粘贴到这里。")
                            .font(Typography.micro)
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
                    .font(Typography.caption)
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
                    .font(Typography.title)
                    .foregroundStyle(Theme.textPrimary)
                Text("这个账号开启了二次验证")
                    .font(Typography.caption)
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
                FormTextField(
                    placeholder: mfaMethod == "totp" ? "6 位验证码" : "恢复码",
                    text: $mfaCode,
                    keyboard: mfaMethod == "totp" ? .numberPad : .default,
                    contentType: .oneTimeCode,
                    submitLabel: .go,
                    onSubmit: {
                        let code = mfaCode.trimmingCharacters(in: .whitespaces)
                        if !code.isEmpty, !isBusy {
                            Task { await verifyMfa() }
                        }
                    }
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
                        .font(Typography.caption)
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
        serverChecked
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
        // Channel addresses stay so re-entry is prefilled.
        errorMessage = nil
        serverChecked = false
        selectedChannel = nil
        pendingDraft = nil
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

    /// 编辑即清该字段的探测结果，避免旧结果误导（沿用 onChange 清态范式）。
    private func clearProbe(_ kind: ChannelKind) {
        switch kind {
        case .intranet: intranetProbe = nil
        case .extranet: extranetProbe = nil
        }
    }

    private func storeProbe(_ result: ChannelProbeResult) {
        switch result.kind {
        case .intranet: intranetProbe = result
        case .extranet: extranetProbe = result
        }
    }

    /// 单字段「测试」：独立探测，结果行内展示，不影响步骤状态。
    private func testChannel(_ kind: ChannelKind, text: String) async {
        guard !testingChannels.contains(kind) else { return }
        testingChannels.insert(kind)
        defer { testingChannels.remove(kind) }
        let result = await session.probeChannel(text, kind: kind)
        storeProbe(result)
    }

    /// 「继续」：normalize 校验 → 明文提示（F6）→ 并行探测 → 选路
    /// → 登录准入（SETUP_REQUIRED 拒绝）→ 带 draft 进账号步（F3）。
    private func verifyServerStep() async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        let trimmedIntranet = intranetText.trimmingCharacters(in: .whitespaces)
        let trimmedExtranet = extranetText.trimmingCharacters(in: .whitespaces)
        guard !trimmedIntranet.isEmpty || !trimmedExtranet.isEmpty else {
            errorMessage = "内网、外网地址至少填一个"
            return
        }
        let intranetURL: URL? = trimmedIntranet.isEmpty
            ? nil : APIClient.normalizeBaseURL(trimmedIntranet)
        guard trimmedIntranet.isEmpty || intranetURL != nil else {
            errorMessage = "内网地址无效"
            return
        }
        let extranetURL: URL? = trimmedExtranet.isEmpty
            ? nil : APIClient.normalizeBaseURL(trimmedExtranet)
        guard trimmedExtranet.isEmpty || extranetURL != nil else {
            errorMessage = "外网地址无效"
            return
        }
        if !plaintextAcknowledged,
           let extranetURL,
           ServerProfileLogic.needsPlaintextWarning(
               kind: .extranet, urlString: extranetURL.absoluteString) {
            showPlaintextWarning = true
            return
        }
        var configured: [ChannelKind] = []
        var probed: [ChannelKind: ChannelProbeResult] = [:]
        if let intranetURL {
            configured.append(.intranet)
            async let intranetResult = session.probeChannel(
                intranetURL.absoluteString, kind: .intranet)
            if let extranetURL {
                configured.append(.extranet)
                let extranetResult = await session.probeChannel(
                    extranetURL.absoluteString, kind: .extranet)
                storeProbe(intranetResult)
                storeProbe(extranetResult)
                probed[.intranet] = intranetResult
                probed[.extranet] = extranetResult
            } else {
                let result = await intranetResult
                storeProbe(result)
                probed[.intranet] = result
            }
        } else if let extranetURL {
            configured.append(.extranet)
            let result = await session.probeChannel(
                extranetURL.absoluteString, kind: .extranet)
            storeProbe(result)
            probed[.extranet] = result
        }
        // 全不通：停留本步，行内结果已分别展示（F3）。
        guard let decision = ServerProfileLogic.route(
            mode: .auto,
            configured: configured,
            probed: probed,
            current: nil) else {
            Haptics.error()
            errorMessage = "两个通道都无法连接，请检查地址或网络"
            return
        }
        guard let selectedURL = decision == .intranet ? intranetURL : extranetURL else {
            Haptics.error()
            errorMessage = "选中的通道缺少地址"
            return
        }
        do {
            // 登录准入沿用 checkServer：SETUP_REQUIRED 照旧拒绝；顺带
            // 取验证码配置。探测按钮的「可达但未初始化」是另一个语义。
            let config = try await session.checkServer(
                baseURLString: selectedURL.absoluteString)
            captcha = config
        } catch let error as APIError {
            Haptics.error()
            errorMessage = error.displayMessage
            return
        } catch {
            Haptics.error()
            errorMessage = error.localizedDescription
            return
        }
        let draft = ServerProfile(
            id: UUID(),
            name: selectedURL.host ?? "服务器",
            intranetURL: intranetURL?.absoluteString,
            extranetURL: extranetURL?.absoluteString)
        pendingDraft = draft
        selectedChannel = decision
        serverChecked = true
        Haptics.success()
        go(.account, forward: true)
        usernameFieldFocused = true
    }

    private func login() async {
        guard !isBusy else { return }
        guard let draft = pendingDraft, let channel = selectedChannel else {
            go(.server, forward: false)
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let outcome = try await session.login(
                profile: draft,
                channel: channel,
                username: username.trimmingCharacters(in: .whitespaces),
                password: password,
                captchaToken: captchaToken.isEmpty ? nil : captchaToken
            )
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
            Haptics.error()
            errorMessage = error.displayMessage
        } catch {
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

/// One sideways jolt for the sign-in form when a step fails. The
/// animatable value counts errors; each increment sweeps the sine
/// once, so the card snaps back to rest wherever it started.
private struct ErrorShakeEffect: GeometryEffect {
    var travel: CGFloat = 7
    var shakesPerSweep: CGFloat = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard animatableData > 0 else { return ProjectionTransform(.identity) }
        let translation = travel
            * sin(animatableData * .pi * shakesPerSweep * 2)
        return ProjectionTransform(
            CGAffineTransform(translationX: translation, y: 0))
    }
}
