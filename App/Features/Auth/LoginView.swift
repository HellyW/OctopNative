import SwiftUI

/// Sign-in flow: server address → health check → credentials → MFA if
/// the account has a second factor enrolled.
struct LoginView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var serverText = ""
    @State private var username = ""
    @State private var password = ""
    @State private var captchaToken = ""
    @State private var captcha: CaptchaConfig?
    @State private var serverChecked = false
    @State private var isBusy = false
    @State private var errorMessage: String?

    @State private var mfaToken: String?
    @State private var mfaMethods: [String] = []
    @State private var mfaMethod = "totp"
    @State private var mfaCode = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: Theme.spacingM) {
                        Image("LaunchMascot")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 88, height: 88)
                        Image("LaunchWordmark")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 28)
                        Text("连接你的 Octop 服务器")
                            .font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Theme.spacingL)
                    .listRowBackground(Color.clear)
                }
                Section("服务器") {
                    TextField("服务器地址，如 example.com:8080", text: $serverText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: Theme.minTouchTarget)
                        .onChange(of: serverText) { _, _ in
                            serverChecked = false
                            captcha = nil
                        }
                    Button {
                        Haptics.light()
                        Task { await checkServer() }
                    } label: {
                        HStack(spacing: Theme.spacingS) {
                            Text(serverChecked ? "服务器可达" : "校验服务器")
                                .id(serverChecked)
                                .transition(.opacity)
                            if serverChecked {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Theme.success)
                                    .transition(
                                        .scale.combined(with: .opacity))
                            } else if isBusy {
                                ProgressView()
                                    .controlSize(.small)
                                    .transition(.opacity)
                            }
                        }
                        .frame(minHeight: Theme.minTouchTarget)
                        .contentShape(Rectangle())
                        .animation(
                            Theme.quick(reduceMotion: reduceMotion),
                            value: serverChecked
                        )
                        .animation(
                            Theme.quick(reduceMotion: reduceMotion),
                            value: isBusy
                        )
                    }
                    .buttonStyle(.pressable)
                    .disabled(isBusy || serverText.trimmingCharacters(in: .whitespaces).isEmpty)
                    if let captcha, captcha.isConfigured {
                        Text("该服务器启用了验证码（\(captcha.provider)）。若登录被要求验证码，请在网页端完成验证后将 captcha token 填到下方。")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                        TextField("captcha token（可选）", text: $captchaToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .frame(minHeight: Theme.minTouchTarget)
                    }
                }

                Section("账号") {
                    TextField("用户名", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                        .frame(minHeight: Theme.minTouchTarget)
                    SecureField("密码", text: $password)
                        .textContentType(.password)
                        .frame(minHeight: Theme.minTouchTarget)
                }

                if mfaToken != nil {
                    Section("两步验证") {
                        if mfaMethods.contains("totp") && mfaMethods.contains("recovery") {
                            Picker("方式", selection: $mfaMethod) {
                                Text("验证器").tag("totp")
                                Text("恢复码").tag("recovery")
                            }
                            .pickerStyle(.segmented)
                        }
                        TextField(mfaMethod == "totp" ? "6 位验证码" : "恢复码", text: $mfaCode)
                            .keyboardType(mfaMethod == "totp" ? .numberPad : .default)
                            .textContentType(.oneTimeCode)
                            .autocorrectionDisabled()
                            .frame(minHeight: Theme.minTouchTarget)
                        Button {
                            Haptics.light()
                            Task { await verifyMfa() }
                        } label: {
                            Group {
                                if isBusy {
                                    ProgressView()
                                        .transition(.opacity)
                                } else {
                                    Text("验证并登录")
                                        .transition(.opacity)
                                }
                            }
                            .frame(minHeight: Theme.minTouchTarget)
                            .contentShape(Rectangle())
                            .animation(
                                Theme.quick(reduceMotion: reduceMotion),
                                value: isBusy
                            )
                        }
                        .buttonStyle(.pressable)
                        .disabled(isBusy || mfaCode.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(Theme.destructive)
                            .font(.footnote)
                            .transition(.opacity)
                    }
                }

                Section {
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
                        .animation(
                            Theme.quick(reduceMotion: reduceMotion),
                            value: isBusy
                        )
                    }
                    .buttonStyle(.primaryAction)
                    .disabled(isBusy || !canLogin)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: errorMessage
            )
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: mfaToken != nil
            )
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: captcha?.isConfigured
            )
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

    private var canLogin: Bool {
        !serverText.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
            && !password.isEmpty
    }

    private func checkServer() async {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            captcha = try await session.checkServer(baseURLString: serverText)
            serverChecked = true
            Haptics.success()
        } catch let error as APIError {
            Haptics.error()
            errorMessage = error.displayMessage
        } catch {
            Haptics.error()
            errorMessage = error.localizedDescription
        }
    }

    private func login() async {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            if !serverChecked {
                captcha = try await session.checkServer(baseURLString: serverText)
                serverChecked = true
            }
            let outcome = try await session.login(
                baseURLString: serverText,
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
        guard let mfaToken else { return }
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
