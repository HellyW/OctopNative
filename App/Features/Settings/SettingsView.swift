import SwiftUI
import UIKit

/// 「设置」tab (2027-01 redesign): plain black/white/grey grouped
/// cards — compact profile card with connection status, then
/// account / data / voice / server / about groups. Purple appears
/// only in the tab bar's selected state. Still exactly two tabs;
/// everything beyond the conversation list enters from here.
struct SettingsView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var avatarStore = OctopusAvatarStore.shared
    @State private var showingLogoutConfirm = false
    @State private var isLoggingOut = false
    @State private var showingAccount = false
    @State private var showingChannel = false
    @State private var showingAvatarPicker = false
    @State private var capabilityTick = 0
    @State private var cacheSizeText = "—"
    @State private var knowledgeCountText = "—"
    @State private var usageValueText = "—"
    @State private var cronCountText = "—"
    @State private var cacheError: String?
    @State private var toast: ToastMessage?
    @AppStorage(ConversationAvatarSize.storageKey)
    private var conversationAvatarSize: String = ConversationAvatarSize.medium.rawValue

    var body: some View {
        NavigationStack {
            List {
                headerSection
                profileSection
                accountSection
                dataSection
                voiceSection
                appearanceSection
                serverSection
                aboutSection
                logoutSection
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(Theme.spacingM)
            .scrollContentBackground(.hidden)
            .background(Theme.settingsBg)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showingAccount) {
                AccountSettingsView()
            }
            .navigationDestination(isPresented: $showingChannel) {
                ChannelSettingsView()
            }
            .sheet(isPresented: $showingAvatarPicker) {
                NavigationStack {
                    AvatarPickerView()
                }
            }
            .errorAlert($cacheError)
            .toast($toast)
            .task {
                avatarStore.configure(scope: OctopusAvatarCatalog.scope(
                    profileID: session.profile?.id.uuidString,
                    username: session.user?.username))
                cacheSizeText = await cacheSizeLabel()
                await loadCounts()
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

    // MARK: - Header + profile card

    private var headerSection: some View {
        Section {
            Text("设置")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(
            top: Theme.spacingS,
            leading: Theme.screenMargin,
            bottom: 0,
            trailing: Theme.screenMargin))
    }

    private var profileSection: some View {
        Section {
            VStack(spacing: 0) {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: Theme.spacingM) {
                            profileTopContent
                        }
                    } else {
                        HStack(spacing: Theme.spacingM) {
                            profileTopContent
                        }
                    }
                }
                .padding(Theme.spacingL)

                Rectangle()
                    .fill(Theme.borderSubtle)
                    .frame(height: 1)
                    .padding(.horizontal, Theme.spacingL)

                Button {
                    showingChannel = true
                } label: {
                    ConnectionStatusLine(
                        monitor: session.channelMonitor,
                        kind: session.currentChannel,
                        isConnected: session.api != nil,
                        modeLabel: session.profile?.mode.label ?? "自动选路")
                        .padding(.horizontal, Theme.spacingL)
                        .frame(minHeight: Theme.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(Theme.borderSubtle)
                    .frame(height: 1)
                    .padding(.horizontal, Theme.spacingL)

                NavigationLink {
                    ConnectionHealthView()
                } label: {
                    HStack(spacing: Theme.spacingS) {
                        Image(systemName: "heart.text.square")
                            .foregroundStyle(Theme.accent)
                        Text("连接健康中心")
                            .font(Typography.body)
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(Typography.symbol(Typography.caption).weight(.semibold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, Theme.spacingL)
                    .frame(minHeight: Theme.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(
                Theme.settingsCard,
                in: RoundedRectangle(
                    cornerRadius: Theme.radiusBubble, style: .continuous))
            .contextMenu {
                if let user = session.user {
                    Button {
                        UIPasteboard.general.string = user.username
                        Haptics.light()
                        toast = .success("用户名已复制")
                    } label: {
                        Label("复制用户名", systemImage: "doc.on.doc")
                    }
                }
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        // Zero horizontal insets: the row frame is already inset by
        // the list's grouped margins, same as the cards painted by
        // listRowBackground below — this keeps the profile card the
        // exact same width as them.
        .listRowInsets(EdgeInsets(
            top: 0,
            leading: 0,
            bottom: 0,
            trailing: 0))
    }

    @ViewBuilder
    private var profileTopContent: some View {
        Button {
            showingAvatarPicker = true
        } label: {
            AvatarView(
                name: session.user?.displayTitle ?? "?",
                id: session.user?.id,
                imageURL: avatarSource == .server
                    ? session.user?.avatarURL.flatMap {
                        session.api?.absoluteURL(serverRelativePath: $0)
                    } : nil,
                octopusID: avatarStore.selectedID,
                localImage: avatarSource == .localCustom
                    ? avatarStore.localCustomImage : nil,
                size: Theme.settingsAvatar,
                cornerRadius: Theme.radiusCard
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更换头像")

        Button {
            showingAccount = true
        } label: {
            HStack(spacing: Theme.spacingS) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.user?.displayTitle ?? "未登录")
                        .font(Typography.title.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text(profileSubtitle)
                        .font(Typography.secondary)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(Typography.symbol(Typography.caption)
                        .weight(.semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .frame(minHeight: Theme.settingsAvatar)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var avatarSource: AvatarSync.Source {
        avatarStore.displaySource(
            serverAvatarURL: session.user?.avatarURL)
    }

    /// 「管理员 · @username」from real account data; no role on
    /// record → just the handle, never an invented title.
    private var profileSubtitle: String {
        guard let user = session.user else { return "点击登录" }
        let handle = "@" + user.username
        guard let role = user.role, !role.isEmpty else { return handle }
        let roleText = role == "admin" ? "管理员" : role
        return roleText + " · " + handle
    }

    // MARK: - Groups

    private var accountSection: some View {
        Section {
            settingsLink("账号与偏好", systemImage: "person.crop.circle") {
                AccountSettingsView()
            }
        }
        .listRowBackground(Theme.settingsCard)
        .listRowSeparatorTint(Theme.borderSubtle)
    }

    private var dataSection: some View {
        Section {
            capabilityLink(
                .knowledge, systemImage: "books.vertical",
                value: knowledgeCountText
            ) {
                KnowledgeListView()
            }
            // Cron is per-expert on the server, so the total sums each
            // expert's status count. Failures keep "—" (never 0).
            capabilityLink(.cron, systemImage: "clock.badge", value: cronCountText) {
                CronListView(initialAgentId: nil)
            }
            capabilityLink(
                .usage, systemImage: "chart.bar", value: usageValueText
            ) {
                UsageView()
            }
        }
        .listRowBackground(Theme.settingsCard)
        .listRowSeparatorTint(Theme.borderSubtle)
    }

    private var voiceSection: some View {
        Section {
            capabilityLink(.voice, systemImage: "waveform", value: nil) {
                VoiceSettingsView()
            }
            settingsLink("语音通话", systemImage: "phone") {
                VoiceCallSettingsView()
            }
            connectAppsLink
        }
        .listRowBackground(Theme.settingsCard)
        .listRowSeparatorTint(Theme.borderSubtle)
    }

    private var appearanceSection: some View {
        Section {
            Picker("会话头像大小", selection: $conversationAvatarSize) {
                ForEach(ConversationAvatarSize.allCases) { size in
                    Text(size.label).tag(size.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .frame(minHeight: Theme.settingsRowHeight)
        } header: {
            Text("外观")
        } footer: {
            Text("仅改变会话列表头像的尺寸，不影响头像内容：专家配置了自定义头像时显示该头像，否则显示默认章鱼动画头像。")
        }
        .listRowBackground(Theme.settingsCard)
    }

    private var serverSection: some View {
        Section {
            NavigationLink {
                ChannelSettingsView()
            } label: {
                SettingsRow(icon: "network", title: "服务器通道")
                    .frame(minHeight: Theme.settingsRowHeight)
            }
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                Button {
                    copyServerAddress()
                } label: {
                    Label("复制地址", systemImage: "doc.on.doc")
                }
                .tint(Theme.textSecondary)
            }
            .contextMenu {
                Button {
                    copyServerAddress()
                } label: {
                    Label("复制地址", systemImage: "doc.on.doc")
                }
            }
            valueRow(
                icon: "checkmark.circle", title: "状态",
                value: session.api == nil ? "未连接" : "已登录")
            valueRow(
                icon: "internaldrive", title: "本地缓存",
                value: cacheSizeText)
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
        .listRowBackground(Theme.settingsCard)
        .listRowSeparatorTint(Theme.borderSubtle)
    }

    private var aboutSection: some View {
        Section {
            valueRow(icon: "info.circle", title: "应用", value: "Octop")
            valueRow(
                icon: "number", title: "版本", value: Self.versionText)
            valueRow(
                icon: "iphone", title: "客户端",
                value: "iOS 原生（SwiftUI）")
            settingsLink("崩溃日志", systemImage: "ladybug") {
                CrashLogView()
            }
        }
        .listRowBackground(Theme.settingsCard)
        .listRowSeparatorTint(Theme.borderSubtle)
    }

    private var logoutSection: some View {
        Section {
            Button(role: .destructive) {
                showingLogoutConfirm = true
            } label: {
                HStack {
                    Spacer()
                    ZStack {
                        if isLoggingOut {
                            ProgressView()
                                .tint(Theme.textInverse)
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
            .buttonStyle(.destructiveAction)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(
                top: 0,
                leading: Theme.screenMargin,
                bottom: 0,
                trailing: Theme.screenMargin))
            .disabled(isLoggingOut)
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    showingLogoutConfirm = true
                } label: {
                    Label(
                        "退出登录",
                        systemImage: "rectangle.portrait.and.arrow.right")
                }
            }
            .animation(
                Theme.quick(reduceMotion: reduceMotion),
                value: isLoggingOut
            )
        }
        .listRowSeparator(.hidden)
    }

    // MARK: - Row builders

    private func settingsLink<Destination: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            SettingsRow(icon: systemImage, title: title)
                .frame(minHeight: Theme.settingsRowHeight)
        }
    }

    private func valueRow(icon: String, title: String, value: String)
        -> some View
    {
        SettingsRow(icon: icon, title: title) {
            Text(value)
                .font(Typography.secondary)
                .foregroundStyle(Theme.textSecondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .frame(minHeight: Theme.settingsRowHeight)
    }

    /// Capability row: proven-unsupported servers get the greyed
    /// treatment + upgrade caption, but the row stays tappable —
    /// the feature is discoverable, the limit is the server's.
    private func capabilityLink<Destination: View>(
        _ capability: Capability,
        systemImage: String,
        value: String?,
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
                isMuted: state == .unsupported
            ) {
                if let value {
                    Text(value)
                        .font(Typography.secondary)
                        .foregroundStyle(Theme.textSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .frame(minHeight: Theme.settingsRowHeight)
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
                    .frame(minHeight: Theme.settingsRowHeight)
                    .opacity(state.isGreyed ? 0.75 : 1.0)
            }
        }
    }

    // MARK: - Data

    /// Real trailing values for the data group. Failures (including
    /// unsupported servers) leave "—"; nothing is estimated.
    private func loadCounts() async {
        guard let api = session.api else { return }
        if let bases: [KnowledgeBase] = try? await api.send(
            method: "GET", path: "/api/knowledge-bases"
        ) {
            knowledgeCountText = "\(bases.count)"
        }
        if let summary: UsageSummary = try? await api.send(
            method: "GET", path: "/api/usage/summary",
            query: [
                URLQueryItem(name: "window", value: "last_30d"),
                URLQueryItem(name: "granularity", value: "by_day"),
            ]
        ) {
            usageValueText = Self.groupedNumber(summary.totalTokens)
        }
        await loadCronCount(api: api)
    }

    /// Sum of each expert's cron-job count from `/status`. Any
    /// failure keeps "—" — a partial sum would read as a real total.
    private func loadCronCount(api: APIClient) async {
        guard let agents: [AgentSummary] = try? await api.send(
            method: "GET", path: "/api/agents",
            query: [URLQueryItem(name: "scope", value: "mine")]
        ) else { return }
        var total = 0
        var complete = true
        await withTaskGroup(of: Int?.self) { group in
            for agent in agents {
                group.addTask {
                    let status: AgentStatus? = try? await api.send(
                        method: "GET",
                        path: APIClient.agentPath(agent.agentId) + "/status"
                    )
                    return status?.cronJobCount
                }
            }
            for await count in group {
                if let count {
                    total += count
                } else {
                    complete = false
                }
            }
        }
        if complete {
            cronCountText = "\(total)"
        }
    }

    private static func groupedNumber(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value))
            ?? "\(value)"
    }

    private func copyServerAddress() {
        guard let urlString = session.baseURL?.absoluteString else { return }
        UIPasteboard.general.string = urlString
        Haptics.success()
        toast = .success("服务器地址已复制")
    }

    private func cacheSizeLabel() async -> String {
        guard let bytes = await session.cache?.totalBytes() else {
            return "暂不可用"
        }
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
        let version = Bundle.main.infoDictionary?[
            "CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?[
            "CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

/// Profile-card connection line: status dot + channel + real probe
/// latency (omitted when no probe result exists) on the left,
/// routing mode on the right. Observes the monitor directly —
/// AppSession's @Published does not include monitor internals, so
/// latency must refresh from here after a probe lands. The raw
/// server URL is deliberately not shown on the card.
private struct ConnectionStatusLine: View {
    @ObservedObject var monitor: ChannelMonitor
    let kind: ChannelKind?
    let isConnected: Bool
    let modeLabel: String

    var body: some View {
        HStack(spacing: Theme.spacingS) {
            Circle()
                .fill(isConnected ? Theme.success : Theme.textTertiary)
                .frame(width: 8, height: 8)
            Text(statusText)
                .font(Typography.secondary)
                .foregroundStyle(Theme.textSecondary)
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(modeLabel)
                .font(Typography.secondary)
                .foregroundStyle(Theme.textSecondary)
            Image(systemName: "chevron.right")
                .font(Typography.symbol(Typography.caption)
                    .weight(.semibold))
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private var statusText: String {
        guard isConnected else { return "未连接" }
        guard let kind else { return "已连接" }
        var text = kind.label + "已连接"
        if let result = monitor.lastResults[kind], result.ok,
           let latency = result.latencyMS {
            text += " \(latency) ms"
        }
        return text
    }
}
