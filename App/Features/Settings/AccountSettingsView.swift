import SwiftUI
import UIKit

/// Account profile (display name), password change, and preferences
/// (locale). All through the official auth/preferences endpoints.
/// Avatar choices (custom photo or octopus) sync to the server;
/// see AvatarSync for the rule and old-server degradation.
struct AccountSettingsView: View {
    @EnvironmentObject private var session: AppSession
    @ObservedObject private var avatarStore = OctopusAvatarStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var displayName = ""
    @State private var locale = "zh"
    @State private var localeLoaded = false
    @State private var isSavingProfile = false
    @State private var noticeMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section("资料") {
                NavigationLink {
                    AvatarPickerView()
                } label: {
                    HStack(spacing: Theme.spacingM) {
                        AvatarView(
                            name: session.user?.displayTitle ?? "?",
                            id: session.user?.id,
                            imageURL: avatarSource == .server
                                ? session.user?.avatarURL.flatMap {
                                    session.api?.absoluteURL(
                                        serverRelativePath: $0)
                                } : nil,
                            octopusID: avatarStore.selectedID,
                            localImage: avatarSource == .localCustom
                                ? avatarStore.localCustomImage : nil,
                            size: Theme.minTouchTarget,
                            cornerRadius: Theme.radiusField
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("头像")
                                .font(Typography.body)
                                .foregroundStyle(Theme.textPrimary)
                            Text(avatarStore.choiceIsCustom
                                ? "自定义照片"
                                : OctopusAvatarCatalog.displayName(
                                    for: avatarStore.selectedID))
                                .font(Typography.caption)
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    .frame(minHeight: Theme.settingsRowHeight)
                }
                HStack {
                    Text("用户名")
                    Spacer()
                    Text(session.user?.username ?? "—")
                        .foregroundStyle(Theme.textSecondary)
                    if let username = session.user?.username {
                        Button {
                            UIPasteboard.general.string = username
                            Haptics.light()
                            noticeMessage = "用户名已复制。"
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(Typography.symbol(Typography.caption))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("复制用户名")
                    }
                }
                .frame(minHeight: Theme.minTouchTarget)
                if let role = session.user?.role {
                    LabeledContent("角色", value: role)
                }
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: Theme.spacingXS) {
                        Text("显示名")
                        TextField("显示名", text: $displayName)
                            .frame(minHeight: Theme.minTouchTarget)
                    }
                } else {
                    HStack {
                        Text("显示名")
                        Spacer()
                        TextField("显示名", text: $displayName)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 220, minHeight: Theme.minTouchTarget)
                    }
                }
                Button {
                    Haptics.light()
                    Task { await saveDisplayName() }
                } label: {
                    Group {
                        if isSavingProfile {
                            ProgressView().controlSize(.small)
                                .transition(.opacity)
                        } else {
                            Text("保存显示名")
                                .transition(.opacity)
                        }
                    }
                    .frame(minHeight: Theme.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .disabled(isSavingProfile)
                .animation(
                    Theme.quick(reduceMotion: reduceMotion),
                    value: isSavingProfile
                )
            }

            Section("偏好") {
                Picker("语言", selection: $locale) {
                    Text("中文").tag("zh")
                    Text("English").tag("en")
                }
                .onChange(of: locale) { _, newValue in
                    guard localeLoaded else { return }
                    Task { await saveLocale(newValue) }
                }
            }

            Section {
                NavigationLink {
                    ChangePasswordView()
                } label: {
                    Label("修改密码", systemImage: "key")
                        .frame(minHeight: Theme.minTouchTarget)
                }
            }

            if let noticeMessage {
                Section {
                    Text(noticeMessage)
                        .font(Typography.caption)
                        .foregroundStyle(Theme.success)
                        .transition(.opacity)
                }
            }
        }
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: noticeMessage
        )
        .navigationTitle("账号")
        .toolbar(.hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            avatarStore.configure(scope: OctopusAvatarCatalog.scope(
                profileID: session.profile?.id.uuidString,
                username: session.user?.username))
            displayName = session.user?.displayName ?? ""
            await loadPreferences()
        }
        .errorAlert($errorMessage)
    }

    private var avatarSource: AvatarSync.Source {
        avatarStore.displaySource(
            serverAvatarURL: session.user?.avatarURL)
    }

    private struct DisplayNameBody: Encodable {
        var displayName: String
        enum CodingKeys: String, CodingKey {
            case displayName = "display_name"
        }
    }

    private struct LocaleBody: Encodable {
        var locale: String
    }

    private func loadPreferences() async {
        guard let api = session.api else { return }
        if let preferences: Preferences = try? await api.send(
            method: "GET", path: "/api/preferences"
        ), let saved = preferences.locale, !saved.isEmpty {
            locale = saved.hasPrefix("en") ? "en" : "zh"
        } else if let userLocale = session.user?.locale {
            locale = userLocale.hasPrefix("en") ? "en" : "zh"
        }
        localeLoaded = true
    }

    private func saveDisplayName() async {
        guard let api = session.api else { return }
        isSavingProfile = true
        defer { isSavingProfile = false }
        do {
            let updated: OctopUser = try await api.send(
                method: "PATCH", path: "/api/auth/me",
                body: DisplayNameBody(
                    displayName: displayName.trimmingCharacters(in: .whitespaces)
                )
            )
            session.updateUser(updated)
            Haptics.success()
            noticeMessage = "显示名已保存。"
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveLocale(_ newLocale: String) async {
        guard let api = session.api else { return }
        do {
            let _: Preferences = try await api.send(
                method: "PATCH", path: "/api/preferences",
                body: LocaleBody(locale: newLocale)
            )
            Haptics.success()
            noticeMessage = "语言偏好已保存。"
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ChangePasswordView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var oldPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var done = false

    var body: some View {
        Form {
            Section {
                SecureField("当前密码", text: $oldPassword)
                    .textContentType(.password)
                    .frame(minHeight: Theme.minTouchTarget)
                SecureField("新密码（至少 8 位，含字母和数字）", text: $newPassword)
                    .textContentType(.newPassword)
                    .frame(minHeight: Theme.minTouchTarget)
                SecureField("再次输入新密码", text: $confirmPassword)
                    .textContentType(.newPassword)
                    .frame(minHeight: Theme.minTouchTarget)
            } footer: {
                Text("改密后其他设备上的登录会失效，本机自动续期。")
            }
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(Typography.caption)
                        .foregroundStyle(Theme.destructive)
                        .transition(.opacity)
                }
            }
            Section {
                Button {
                    Task { await change() }
                } label: {
                    HStack {
                        Spacer()
                        Group {
                            if isBusy {
                                ProgressView()
                                    .transition(.opacity)
                            } else {
                                Text(done ? "已修改" : "修改密码").bold()
                                    .transition(.opacity)
                            }
                        }
                        Spacer()
                    }
                    .frame(minHeight: Theme.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .disabled(isBusy || !canSubmit)
                .animation(
                    Theme.quick(reduceMotion: reduceMotion), value: isBusy)
            }
        }
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: errorMessage
        )
        .navigationTitle("修改密码")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
    }

    private var canSubmit: Bool {
        !oldPassword.isEmpty && newPassword.count >= 8
            && newPassword == confirmPassword
    }

    private struct ChangePasswordBody: Encodable {
        var oldPassword: String
        var newPassword: String
        enum CodingKeys: String, CodingKey {
            case oldPassword = "old_password"
            case newPassword = "new_password"
        }
    }

    private func change() async {
        guard let api = session.api else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            // 204 + X-Octop-Access-Token: APIClient intercepts the
            // renewed token and AppSession persists it.
            try await api.sendVoid(
                method: "POST", path: "/api/auth/change-password",
                body: ChangePasswordBody(
                    oldPassword: oldPassword, newPassword: newPassword
                )
            )
            Haptics.success()
            done = true
            oldPassword = ""
            newPassword = ""
            confirmPassword = ""
            dismiss()
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
