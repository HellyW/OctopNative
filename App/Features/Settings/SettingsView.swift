import SwiftUI
import UIKit

/// 「设置」tab: account, knowledge bases, scheduled tasks, usage,
/// voice, server, sign out, about. Everything beyond the conversation
/// list enters from here — still exactly two tabs.
struct SettingsView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showingLogoutConfirm = false
    @State private var isLoggingOut = false
    @State private var capabilityTick = 0
    @State private var cacheSizeText = "—"
    @State private var cacheError: String?
    @State private var toast: ToastMessage?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: Theme.spacingL) {
                        // Header: large centered avatar + name + id
                        VStack(spacing: Theme.spacingS) {
                            AvatarView(
                                name: session.user?.displayTitle ?? "?",
                                id: session.user?.id,
                                imageURL: session.user?.avatarURL.flatMap {
                                    session.api?.absoluteURL(
                                        serverRelativePath: $0)
                                },
                                size: 88
                            )
                            Text(session.user?.displayTitle ?? "未登录")
                                .font(Typography.title)
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            if let user = session.user {
                                HStack(spacing: Theme.spacingXS) {
                                    Text("ID: \(user.username)")
                                        .font(Typography.caption)
                                        .foregroundStyle(Theme.textTertiary)
                                    Button {
                                        UIPasteboard.general.string = user.username
                                        Haptics.light()
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(Typography.symbol(Typography.micro))
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            } else {
                                Text("点击登录")
                                    .font(Typography.caption)
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }
                        .frame(maxWidth: .infinity)

                        // Quick entries: 3 columns
                        HStack(spacing: 0) {
                            NavigationLink {
                                KnowledgeListView()
                            } label: {
                                quickEntry(icon: "books.vertical", title: "知识库")
                            }
                            .buttonStyle(.plain)
                            NavigationLink {
                                CronListView(initialAgentId: nil)
                            } label: {
                                quickEntry(icon: "clock.badge", title: "定时任务")
                            }
                            .buttonStyle(.plain)
                            NavigationLink {
                                UsageView()
                            } label: {
                                quickEntry(icon: "chart.bar", title: "用量")
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)

                        // Channel status line
                        ChannelSummaryLine(
                            monitor: session.channelMonitor,
                            kind: session.currentChannel,
                            address: session.baseURL?.absoluteString ?? "—")
                            .lineLimit(2)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(Theme.spacingL)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .themeRaisedCard()
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(
                    top: Theme.spacingS,
                    leading: Theme.screenMargin,
                    bottom: Theme.spacingS,
                    trailing: Theme.screenMargin))

                Section {
                    settingsLink("账号与偏好", systemImage: "person.crop.circle") {
                        AccountSettingsView()
                    }
                    capabilityLink(
                        .knowledge, systemImage: "books.vertical"
                    ) {
                        KnowledgeListView()
                    }
                    capabilityLink(.cron, systemImage: "clock.badge") {
                        CronListView(initialAgentId: nil)
                    }
                    capabilityLink(.usage, systemImage: "chart.bar") {
                        UsageView()
                    }
                    capabilityLink(.voice, systemImage: "waveform") {
                        VoiceSettingsView()
                    }
                    settingsLink("语音通话", systemImage: "phone.fill") {
                        VoiceCallSettingsView()
                    }
                    connectAppsLink
                    settingsLink("崩溃日志", systemImage: "ladybug") {
                        CrashLogView()
                    }
                }

                Section("服务器") {
                    NavigationLink {
                        ChannelSettingsView()
                    } label: {
                        SettingsRow(icon: "network", title: "服务器通道")
                            .frame(minHeight: Theme.minTouchTarget)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button {
                            copyServerAddress()
                        } label: {
                            Label("复制地址", systemImage: "doc.on.doc")
                        }
                        .tint(Theme.accent)
                    }
                    .contextMenu {
                        Button {
                            copyServerAddress()
                        } label: {
                            Label("复制地址", systemImage: "doc.on.doc")
                        }
                    }
                    LabeledContent("状态", value: session.api == nil ? "未连接" : "已登录")
                    LabeledContent("本地缓存", value: cacheSizeText)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                Task { await clearCache() }
                            } label: {
                                Label("清除缓存", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                Task { await clearCache() }
                            } label: {
                                Label("清除缓存", systemImage: "trash")
                            }
                        }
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
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            showingLogoutConfirm = true
                        } label: {
                            Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                    .animation(
                        Theme.quick(reduceMotion: reduceMotion),
                        value: isLoggingOut
                    )
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .listSectionSpacing(.compact)
            .errorAlert($cacheError)
            .toast($toast)
            .task {
                cacheSizeText = await cacheSizeLabel()
            }
            .onReceive(session.capabilities.objectWillChange) { _ in
                capabilityTick += 1
            }
            .minimalBackButtonTitle()
        }
        // Attached to the NavigationStack, not the List: a dialog
        // anchored deep in list content renders mis-positioned.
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

    private func settingsLink<Destination: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            SettingsRow(icon: systemImage, title: title)
                .frame(minHeight: Theme.minTouchTarget)
        }
    }

    /// Capability row: proven-unsupported servers get the greyed
    /// treatment + upgrade caption, but the row stays tappable —
    /// the feature is discoverable, the limit is the server's.
    private func capabilityLink<Destination: View>(
        _ capability: Capability,
        systemImage: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        let state = session.capabilities.state(of: capability)
        return NavigationLink {
            destination()
        } label: {
            SettingsRow(
                icon: systemImage,
                title: capability.title,
                subtitle: state == .unsupported
                    ? "当前服务端不支持，请升级服务端" : nil,
                isMuted: state == .unsupported)
                .frame(minHeight: Theme.minTouchTarget)
                .opacity(state == .unsupported ? 0.75 : 1.0)
        }
    }

    /// Connect-apps entry: normal when presence is proven, greyed
    /// with re-probe guidance while unproven/unsupported.
    @ViewBuilder
    private var connectAppsLink: some View {
        let state = session.capabilities.state(of: .connectApps)
        if let socket = session.probeSocket {
            NavigationLink {
                ConnectAppsProbeView(
                    capabilities: session.capabilities, socket: socket)
            } label: {
                SettingsRow(
                    icon: "apps.iphone",
                    title: "连接应用",
                    subtitle: state != .supported
                        ? (state == .probing
                           ? "正在检测服务端支持情况…"
                           : "尚未证实服务端支持，点按探测")
                        : nil,
                    isMuted: state != .supported,
                    trailing: {
                        if state == .probing {
                            ProgressView().controlSize(.small)
                        }
                    })
                    .frame(minHeight: Theme.minTouchTarget)
                    .opacity(state.isGreyed ? 0.75 : 1.0)
            }
        }
    }

    /// Small icon + title tile for the profile quick entries (XHS style:
    /// symbol on top, text below, all secondary tone).
    private func quickEntry(icon: String, title: String) -> some View {
        VStack(spacing: Theme.spacingXS) {
            Image(systemName: icon)
                .font(Typography.symbol(Typography.secondary))
                .foregroundStyle(Theme.accent)
                .frame(width: Theme.settingsIcon, height: Theme.settingsIcon)
            Text(title)
                .font(Typography.secondary)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: Theme.minTouchTarget)
        .contentShape(Rectangle())
    }

    private func copyServerAddress() {
        guard let urlString = session.baseURL?.absoluteString else { return }
        UIPasteboard.general.string = urlString
        Haptics.success()
        toast = .success("服务器地址已复制")
    }

    private func cacheSizeLabel() async -> String {
        guard let bytes = await session.cache?.totalBytes() else { return "暂不可用" }
        return ByteSizeText.string(bytes) ?? "0 B"
    }

    private func clearCache() async {
        guard let cache = session.cache else { return }
        let cleared = await cache.removeAll()
        guard session.cache === cache else { return }
        if cleared {
            ParticleShatter.burst(
                text: cacheSizeText,
                frame: CGRect(
                    x: UIScreen.main.bounds.midX,
                    y: UIScreen.main.bounds.midY,
                    width: 1, height: 1
                ),
                tint: Theme.textSecondary
            )
        }
        cacheSizeText = await cacheSizeLabel()
        if cleared {
            Haptics.success()
        } else {
            cacheError = "未能清除本地缓存，请稍后重试。"
            Haptics.error()
        }
    }

    static var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

/// 服务器通道入口行的摘要文字：当前通道 + 延迟 + 当前生效地址。
/// 直接观察 monitor.lastResults——AppSession 的 @Published 不含
/// monitor 内部状态，探测完成后延迟须由本视图自行刷新。
private struct ChannelSummaryLine: View {
    @ObservedObject var monitor: ChannelMonitor
    let kind: ChannelKind?
    let address: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(summary)
            .font(Typography.caption)
            .foregroundStyle(Theme.textTertiary)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            .truncationMode(.middle)
    }

    private var summary: String {
        guard let kind else { return address }
        let latency = monitor.lastResults[kind]?.latencyMS
        let suffix = latency.map { " · \($0)ms" } ?? ""
        return "\(kind.label)\(suffix) · \(address)"
    }
}
