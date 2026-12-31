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
                            size: 44,
                            cornerRadius: Theme.radiusM
                        )
                        VStack(alignment: .leading, spacing: Theme.spacingXS) {
                            Text(session.user?.displayTitle ?? "未登录")
                                .font(.headline)
                                .foregroundStyle(Theme.textPrimary)
                            if let user = session.user {
                                Text(user.username + (user.role.map { " · \($0)" } ?? ""))
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                    .padding(.vertical, Theme.spacingXS)
                }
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
                        HStack(spacing: Theme.spacingM) {
                            SettingsIconTile(systemImage: "network")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("服务器通道")
                                    .foregroundStyle(Theme.textPrimary)
                                ChannelSummaryLine(
                                    monitor: session.channelMonitor,
                                    kind: session.currentChannel,
                                    address: session.baseURL?.absoluteString ?? "—")
                            }
                        }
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
            .listSectionSpacing(.compact)
            .errorAlert($cacheError)
            .task {
                cacheSizeText = await cacheSizeLabel()
            }
            .onReceive(session.capabilities.objectWillChange) { _ in
                capabilityTick += 1
            }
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
            HStack(spacing: Theme.spacingM) {
                SettingsIconTile(systemImage: systemImage)
                Text(title)
                    .foregroundStyle(Theme.textPrimary)
            }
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
            HStack(spacing: Theme.spacingM) {
                SettingsIconTile(
                    systemImage: systemImage,
                    isMuted: state == .unsupported)
                VStack(alignment: .leading, spacing: 2) {
                    Text(capability.title)
                        .foregroundStyle(
                            state == .unsupported
                                ? Theme.textSecondary : Theme.textPrimary)
                    if state == .unsupported {
                        Text("当前服务端不支持，请升级服务端")
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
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
                HStack(spacing: Theme.spacingM) {
                    SettingsIconTile(
                        systemImage: "apps.iphone",
                        isMuted: state != .supported)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("连接应用")
                            .foregroundStyle(
                                state.isGreyed
                                    ? Theme.textSecondary
                                    : Theme.textPrimary)
                        if state != .supported {
                            Text(state == .probing
                                 ? "正在检测服务端支持情况…"
                                 : "尚未证实服务端支持，点按探测")
                                .font(.caption)
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    Spacer()
                    if state == .probing {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(minHeight: Theme.minTouchTarget)
                .opacity(state.isGreyed ? 0.75 : 1.0)
            }
        }
    }

    private func copyServerAddress() {
        guard let urlString = session.baseURL?.absoluteString else { return }
        UIPasteboard.general.string = urlString
        Haptics.success()
    }

    private func cacheSizeLabel() async -> String {
        guard let bytes = await session.cache?.totalBytes() else { return "暂不可用" }
        return ByteSizeText.string(bytes) ?? "0 B"
    }

    private func clearCache() async {
        guard let cache = session.cache else { return }
        let cleared = await cache.removeAll()
        guard session.cache === cache else { return }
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
            .font(.caption)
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
