import SwiftUI

/// 「设置」tab: account, knowledge bases, scheduled tasks, usage,
/// voice, server, sign out, about. Everything beyond the conversation
/// list enters from here — still exactly two tabs.
struct SettingsView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showingLogoutConfirm = false
    @State private var isLoggingOut = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: Theme.spacingM) {
                        AvatarView(
                            name: session.user?.displayTitle ?? "?",
                            imageURL: session.user?.avatarURL.flatMap {
                                session.api?.absoluteURL(
                                    serverRelativePath: $0)
                            },
                            size: 52,
                            cornerRadius: Theme.radiusM
                        )
                        VStack(alignment: .leading, spacing: Theme.spacingXS) {
                            Text(session.user?.displayTitle ?? "未登录")
                                .font(.headline)
                            if let user = session.user {
                                Text(user.username + (user.role.map { " · \($0)" } ?? ""))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, Theme.spacingXS)
                }

                Section {
                    settingsLink("账号与偏好", systemImage: "person.crop.circle") {
                        AccountSettingsView()
                    }
                    settingsLink("知识库", systemImage: "books.vertical") {
                        KnowledgeListView()
                    }
                    settingsLink("定时任务", systemImage: "clock.badge") {
                        CronListView(initialAgentId: nil)
                    }
                    settingsLink("用量统计", systemImage: "chart.bar") {
                        UsageView()
                    }
                    settingsLink("语音", systemImage: "waveform") {
                        VoiceSettingsView()
                    }
                    settingsLink("语音通话", systemImage: "phone.fill") {
                        VoiceCallSettingsView()
                    }
                }

                Section("服务器") {
                    LabeledContent("地址") {
                        Text(session.baseURL?.absoluteString ?? "—")
                            .foregroundStyle(.secondary)
                            .lineLimit(
                                dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .truncationMode(.middle)
                    }
                    LabeledContent("状态", value: session.api == nil ? "未连接" : "已登录")
                }

                Section("关于") {
                    LabeledContent("应用", value: "Octop")
                    LabeledContent("版本", value: Self.versionText)
                    LabeledContent("客户端", value: "iOS 原生（SwiftUI）")
                }

                Section {
                    Button(role: .destructive) {
                        showingLogoutConfirm = true
                    } label: {
                        HStack {
                            Spacer()
                            Group {
                                if isLoggingOut {
                                    ProgressView()
                                        .transition(.opacity)
                                } else {
                                    Text("退出登录")
                                        .transition(.opacity)
                                }
                            }
                            Spacer()
                        }
                        .frame(minHeight: Theme.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .disabled(isLoggingOut)
                    .animation(
                        Theme.quick(reduceMotion: reduceMotion),
                        value: isLoggingOut
                    )
                }
            }
            .navigationTitle("设置")
            .minimalBackButtonTitle()
            .confirmationDialog(
                "退出登录？",
                isPresented: $showingLogoutConfirm,
                titleVisibility: .visible
            ) {
                Button("退出登录", role: .destructive) {
                    Haptics.warning()
                    Task {
                        isLoggingOut = true
                        await session.logout()
                        isLoggingOut = false
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("服务器地址和用户名会保留，方便下次登录。")
            }
        }
    }

    private func settingsLink<Destination: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            Label(title, systemImage: systemImage)
                .frame(minHeight: Theme.minTouchTarget)
        }
    }

    static var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}
