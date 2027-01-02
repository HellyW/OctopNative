import SwiftUI

/// One row of the WeChat-style conversation list: an expert plus the
/// aggregate of its threads (most recent activity, unread total, preview).
struct ConversationSummary: Identifiable, Equatable {
    var agent: AgentSummary
    var latestThread: ThreadSummary?
    var preview: String
    var lastActive: Date?
    var unreadCount: Int
    var pinned: Bool
    /// Threads carrying the pin, so unpinning a conversation clears
    /// every pinned thread, not just the most recent one.
    var pinnedThreadIds: [String]
    var turnActive: Bool
    var threadTitles: [String]

    var id: String { agent.agentId }
}

/// 「会话」tab: conversation list. Tapping a row opens the expert's most
/// recent thread (creating one when none exists); older threads are
/// reachable from inside the chat page.
struct ConversationsView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var summaries: [ConversationSummary] = []
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var openingAgentId: String?
    @State private var route: ChatRoute?
    @State private var detailAgent: AgentSummary?
    @State private var showSearch = false
    @State private var showingPending = false
    @State private var pendingCount = 0

    var body: some View {
        NavigationStack {
            Group {
                if summaries.isEmpty && isLoading {
                    SkeletonListRow(rows: 6)
                        .transition(.opacity)
                } else if summaries.isEmpty {
                    EmptyStateView(
                        title: "暂无会话",
                        systemImage: "bubble.left.and.bubble.right",
                        message: errorMessage ?? "服务器上还没有可用的专家。"
                    )
                    .transition(.opacity)
                } else {
                    VStack(spacing: 0) {
                        if pendingCount > 0 {
                            PendingEntryRow(count: pendingCount) {
                                showingPending = true
                            }
                        }
                        if showSearch {
                            // Glass search field — revealed on pull-down.
                            HStack(spacing: Theme.spacingS) {
                                Image(systemName: "magnifyingglass")
                                    .font(Typography.symbol(Typography.secondary))
                                    .foregroundStyle(Theme.textTertiary)
                                TextField("搜索专家或对话", text: $searchText)
                                    .font(Typography.body)
                                    .foregroundStyle(Theme.textPrimary)
                                    .textInputAutocapitalization(.never)
                                if !searchText.isEmpty {
                                    Button {
                                        searchText = ""
                                        Haptics.selection()
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, Theme.spacingM)
                            .padding(.vertical, Theme.spacingS)
                            .glassChrome(in: Capsule())
                            .padding(.horizontal, Theme.screenMargin)
                            .padding(.top, Theme.spacingS)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        List(filteredSummaries) { summary in
                            conversationRow(summary)
                                .listRowInsets(EdgeInsets(
                                    top: Theme.spacingM,
                                    leading: Theme.screenMargin,
                                    bottom: Theme.spacingM,
                                    trailing: Theme.spacingXXL))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    Button {
                                        Task { await togglePin(summary) }
                                    } label: {
                                        Label(summary.pinned ? "取消置顶" : "置顶",
                                              systemImage: summary.pinned
                                                ? "pin.slash" : "pin")
                                    }
                                    .tint(Theme.warning)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    if summary.unreadCount > 0 {
                                        Button {
                                            Task { await markRead(summary) }
                                        } label: {
                                            Label("标为已读", systemImage: "envelope.open")
                                        }
                                        .tint(Theme.success)
                                    }
                                    Button {
                                        detailAgent = summary.agent
                                    } label: {
                                        Label("详情", systemImage: "person.crop.circle")
                                    }
                                    .tint(Theme.accent)
                                }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .background(Theme.bg)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: ConversationScrollOffsetKey.self,
                                    value: geo.frame(in: .named("convScroll")).minY
                                )
                            }
                        )
                        .coordinateSpace(name: "convScroll")
                        .onPreferenceChange(ConversationScrollOffsetKey.self) { value in
                            let revealed = value > 8
                            if revealed != showSearch {
                                withAnimation(Theme.quick(reduceMotion: reduceMotion)) {
                                    showSearch = revealed
                                }
                            }
                        }
                        .animation(
                            Theme.standard(reduceMotion: reduceMotion),
                            value: summaries.map(\.id)
                        )
                        .transition(.opacity)
                    }
                }
            }
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: listPhase
            )
            .navigationTitle("会话")
            .navigationBarTitleDisplayMode(.inline)
            .minimalBackButtonTitle()
            .refreshable { await load() }
            .navigationDestination(item: $route) { route in
                ChatView(agent: route.agent, initialThread: route.thread)
            }
            .navigationDestination(item: $detailAgent) { agent in
                AgentDetailView(agent: agent)
            }
            .navigationDestination(item: $detailAgent) { agent in
                AgentDetailView(agent: agent)
            }
            .navigationDestination(isPresented: $showingPending) {
                PendingCenterView()
            }
            .onChange(of: session.unreadRefreshToken) { _, _ in
                Task { await load() }
            }
            .onChange(of: session.channelEpoch) { _, _ in
                Task { await load() }
            }
            .task {
                await load()
                // Poll pending center cheaply in background; is gated by
                // whether a recent push already refreshed the list.
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    guard !Task.isCancelled else { return }
                    let count = await storePendingCount(api: session.api)
                    if count != pendingCount { pendingCount = count }
                }
            }
            .errorAlert(errorAlertBinding)
            .task { await load() }
        }
    }

    /// The empty state already shows the error inline, so the alert
    /// only fires once there is a list to keep visible behind it.
    private var errorAlertBinding: Binding<String?> {
        Binding(
            get: { summaries.isEmpty ? nil : errorMessage },
            set: { errorMessage = $0 }
        )
    }

    private var listPhase: Int {
        if summaries.isEmpty { return isLoading ? 0 : 1 }
        return 2
    }

    // MARK: - Row + gestures

    private func conversationRow(_ summary: ConversationSummary) -> some View {
        Button {
            Task { await open(summary) }
        } label: {
            ConversationRow(
                summary: summary,
                isOpening: openingAgentId == summary.id
            )
        }
        .buttonStyle(.plain)
        // Swipe right: pin / unpin the conversation's thread(s).
        // Hidden when there is no thread to pin yet.
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if summary.pinned || summary.latestThread != nil {
                Button {
                    Haptics.selection()
                    Task { await togglePin(summary) }
                } label: {
                    Label(
                        summary.pinned ? "取消置顶" : "置顶",
                        systemImage: summary.pinned ? "pin.slash" : "pin"
                    )
                }
                .tint(Theme.warning)
            }
        }
        // Swipe left: mark read (full swipe) + expert detail.
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if summary.unreadCount > 0 {
                Button {
                    Haptics.light()
                    Task { await markRead(summary) }
                } label: {
                    Label("标为已读", systemImage: "envelope.open")
                }
                .tint(Theme.success)
            }
            Button {
                detailAgent = summary.agent
            } label: {
                Label("详情", systemImage: "person.crop.circle")
            }
            .tint(Theme.accent)
        }
        .contextMenu {
            Button {
                Task { await open(summary) }
            } label: {
                Label("打开对话", systemImage: "bubble.left.and.bubble.right")
            }
            if summary.unreadCount > 0 {
                Button {
                    Haptics.light()
                    Task { await markRead(summary) }
                } label: {
                    Label("标为已读", systemImage: "envelope.open")
                }
            }
            if summary.pinned || summary.latestThread != nil {
                Button {
                    Haptics.selection()
                    Task { await togglePin(summary) }
                } label: {
                    Label(
                        summary.pinned ? "取消置顶" : "置顶",
                        systemImage: summary.pinned ? "pin.slash" : "pin"
                    )
                }
            }
            Button {
                detailAgent = summary.agent
            } label: {
                Label("专家详情", systemImage: "person.crop.circle")
            }
        } preview: {
            ConversationPreviewView(summary: summary)
        }
    }

    private var filteredSummaries: [ConversationSummary] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return summaries }
        return summaries.filter { summary in
            summary.agent.name.lowercased().contains(query)
                || summary.preview.lowercased().contains(query)
                || summary.threadTitles.contains { $0.lowercased().contains(query) }
        }
    }

    private func load() async {
        // Cache-first: the last successful list renders instantly,
        // the network refresh below replaces it. Offline the cached
        // rows keep the home screen informative.
        guard let api = session.api, let cache = session.cache else { return }
        await loadFromCache(cache: cache)
        guard !Task.isCancelled, session.api === api else { return }
        isLoading = summaries.isEmpty
        defer { isLoading = false }
        do {
            let data = try await api.requestData(
                method: "GET", path: "/api/agents",
                query: [URLQueryItem(name: "scope", value: "mine")]
            )
            guard let agents = try? JSONDecoder().decode(
                [AgentSummary].self, from: data)
            else {
                throw APIError(
                    status: 0, code: "DECODE",
                    message: "服务器返回了无法识别的数据")
            }
            guard !Task.isCancelled, session.api === api else { return }
            await cache.save(key: CacheKey.agentsMine, data: data)
            let updated = await Self.summaries(agents: agents, api: api, cache: cache)
            guard !Task.isCancelled, session.api === api else { return }
            summaries = Self.sorted(updated)
            errorMessage = nil
        } catch let error as APIError {
            guard !Task.isCancelled, session.api === api else { return }
            if error.isUnauthorized || error.isUserDisabled {
                await session.handleUnauthorized()
            } else {
                errorMessage = error.displayMessage
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Offline render of the cached agent list — threads and previews
    /// come from their own caches (`api == nil` skips every network
    /// call), so the home screen never sits on a spinner over a
    /// slow network.
    private func loadFromCache(cache: CacheStore) async {
        guard summaries.isEmpty,
              let data = await cache.load(key: CacheKey.agentsMine),
              let agents = try? JSONDecoder().decode([AgentSummary].self, from: data)
        else { return }
        let cached = await Self.summaries(agents: agents, api: nil, cache: cache)
        guard !Task.isCancelled, session.cache === cache, summaries.isEmpty else { return }
        summaries = Self.sorted(cached)
    }

    private static func sorted(
        _ summaries: [ConversationSummary]
    ) -> [ConversationSummary] {
        summaries.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            let left = lhs.lastActive ?? .distantPast
            let right = rhs.lastActive ?? .distantPast
            if left != right { return left > right }
            return lhs.agent.name < rhs.agent.name
        }
    }

    /// Aggregate each expert's threads concurrently; a failing expert
    /// degrades to a bare row instead of failing the list. `api == nil`
    /// renders entirely from caches (offline home screen).
    ///
    /// Burst guard: each agent costs up to two requests (threads +
    /// preview). Self-hosted servers sit behind home bandwidth or
    /// frp tunnels and choke on bursts — with more than a handful of
    /// experts the queued requests used to run into the request
    /// timeout and surface as random "network" failures. Keep a
    /// small window of agents in flight instead.
    @MainActor
    private static func summaries(
        agents: [AgentSummary], api: APIClient?, cache: CacheStore
    ) async -> [ConversationSummary] {
        let window = 3
        var built: [ConversationSummary] = []
        await withTaskGroup(of: ConversationSummary.self) { group in
            var iterator = agents.makeIterator()
            var inFlight = 0
            func enqueueNext() {
                while inFlight < window, let agent = iterator.next() {
                    inFlight += 1
                    group.addTask { @MainActor in
                        await summarize(agent: agent, api: api, cache: cache)
                    }
                }
            }
            enqueueNext()
            for await summary in group {
                built.append(summary)
                inFlight -= 1
                // Teardown (sign-out / view gone): stop feeding the
                // group; its scope exit cancels the children.
                guard !Task.isCancelled else { break }
                enqueueNext()
            }
        }
        return built
    }

    @MainActor
    private static func summarize(
        agent: AgentSummary, api: APIClient?, cache: CacheStore
    ) async -> ConversationSummary {
        let threads = await fetchThreads(
            agent: agent, api: api, cache: cache)
        let latest = threads.max {
            ($0.lastActive ?? .distantPast) < ($1.lastActive ?? .distantPast)
        }
        let unread = threads.reduce(0) { $0 + $1.unreadCount }
        let pinnedThreadIds = threads.filter(\.pinned).map(\.threadId)
        let pinned = !pinnedThreadIds.isEmpty
        let turnActive = threads.contains { $0.turnActive }

        var preview = ""
        if let latest, latest.hasMessages {
            preview = await lastMessagePreview(
                agent: agent, thread: latest, api: api, cache: cache)
        }
        if preview.isEmpty {
            preview = latest?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        if preview.isEmpty {
            preview = agent.welcomeMessage ?? agent.description ?? ""
        }

        return ConversationSummary(
            agent: agent,
            latestThread: latest,
            preview: preview,
            lastActive: latest?.lastActive,
            unreadCount: max(unread, agent.unreadCount),
            pinned: pinned,
            pinnedThreadIds: pinnedThreadIds,
            turnActive: turnActive,
            threadTitles: threads.compactMap { $0.title }
        )
    }

    /// One expert's thread list: network first (raw bytes cached on
    /// success), the cached list when the network is unavailable —
    /// rows keep their previews and unread counts instead of
    /// degrading to bare rows on a slow network.
    @MainActor
    private static func fetchThreads(
        agent: AgentSummary, api: APIClient?, cache: CacheStore
    ) async -> [ThreadSummary] {
        if let api {
            do {
                let data = try await api.requestData(
                    method: "GET",
                    path: APIClient.agentPath(agent.agentId) + "/threads",
                    query: [URLQueryItem(name: "limit", value: "50")]
                )
                if let threads = try? JSONDecoder().decode(
                    [ThreadSummary].self, from: data)
                {
                    // Cancelled group child (sign-out teardown): skip
                    // the write, see ChatViewModel.fetchHistory. The
                    // departing actor rejects the write itself once
                    // invalidated.
                    if !Task.isCancelled {
                        await cache.save(
                            key: CacheKey.threads(agentId: agent.agentId),
                            data: data)
                    }
                    return threads
                }
            } catch {
                // Fall through to the cached list.
            }
        }
        if let data = await cache.load(
            key: CacheKey.threads(agentId: agent.agentId)),
           let cached = try? JSONDecoder().decode(
            [ThreadSummary].self, from: data)
        {
            return cached
        }
        return []
    }

    /// Newest readable line of a thread, for the row preview. History
    /// pages are newest-first by offset, so limit=5 covers tool rows
    /// sitting on top of the last text. Cached bytes serve the
    /// preview when the network is unavailable.
    @MainActor
    private static func lastMessagePreview(
        agent: AgentSummary, thread: ThreadSummary,
        api: APIClient?, cache: CacheStore
    ) async -> String {
        let path = APIClient.threadPath(
            agentId: agent.agentId, threadId: thread.threadId
        ) + "/history"
        let key = CacheKey.preview(
            agentId: agent.agentId, threadId: thread.threadId)
        if let api {
            do {
                let data = try await api.requestData(
                    method: "GET", path: path,
                    query: [
                        URLQueryItem(name: "limit", value: "5"),
                        URLQueryItem(name: "offset", value: "0"),
                    ]
                )
                if let page = try? JSONDecoder().decode(
                    HistoryPage.self, from: data)
                {
                    // history_loading is a projection in progress, not
                    // a preview — never cache its (empty) page.
                    if !Task.isCancelled, !page.historyLoading {
                        await cache.save(key: key, data: data)
                    }
                    return newestText(page)
                }
            } catch {
                // Fall through to the cached preview.
            }
        }
        if let data = await cache.load(key: key),
           let page = try? JSONDecoder().decode(
            HistoryPage.self, from: data)
        {
            return newestText(page)
        }
        return ""
    }

    private static func newestText(_ page: HistoryPage) -> String {
        for message in page.messages.reversed() {
            let text = message.readableText
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                return String(text.prefix(80))
            }
        }
        return ""
    }

    /// Marks every thread of this expert read (`POST /agents/{id}/read`
    /// clears the expert unread; thread rows refresh on reload).
    private func markRead(_ summary: ConversationSummary) async {
        guard let api = session.api else { return }
        do {
            try await api.sendVoid(
                method: "POST",
                path: APIClient.agentPath(summary.agent.agentId) + "/read"
            )
            // Local partial update only: a full reload here would
            // flash the list and lose scroll position for one badge.
            if let index = summaries.firstIndex(where: { $0.id == summary.id }) {
                withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
                    summaries[index].unreadCount = 0
                }
            }
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private struct PinBody: Encodable {
        var pinned: Bool
    }

    /// Pins the most recent thread, or unpins every pinned thread of
    /// this expert (same PATCH the thread list uses). Optimistic so
    /// the row glides to its new slot; a failure resyncs from the
    /// server instead of leaving a phantom pin.
    private func togglePin(_ summary: ConversationSummary) async {
        guard let api = session.api else { return }
        let targetIds = summary.pinned
            ? summary.pinnedThreadIds
            : [summary.latestThread?.threadId].compactMap { $0 }
        guard !targetIds.isEmpty else { return }
        let newPinned = !summary.pinned
        if let index = summaries.firstIndex(where: { $0.id == summary.id }) {
            withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
                summaries[index].pinned = newPinned
                summaries[index].pinnedThreadIds =
                    newPinned ? targetIds : []
                if let latest = summaries[index].latestThread,
                   targetIds.contains(latest.threadId) {
                    summaries[index].latestThread?.pinned = newPinned
                }
                summaries = Self.sorted(summaries)
            }
        }
        do {
            for threadId in targetIds {
                let _: ThreadSummary = try await api.send(
                    method: "PATCH",
                    path: APIClient.threadPath(agentId: summary.agent.agentId, threadId: threadId),
                    body: PinBody(pinned: newPinned)
                )
            }
        } catch let error as APIError {
            errorMessage = error.displayMessage
            await load()
        } catch {
            errorMessage = error.localizedDescription
            await load()
        }
    }

    private func open(_ summary: ConversationSummary) async {
        guard let api = session.api, openingAgentId == nil else { return }
        if let latest = summary.latestThread {
            route = ChatRoute(agent: summary.agent, thread: latest)
            return
        }
        openingAgentId = summary.id
        defer { openingAgentId = nil }
        do {
            let created: CreatedThread = try await api.send(
                method: "POST",
                path: APIClient.agentPath(summary.agent.agentId) + "/threads"
            )
            route = ChatRoute(agent: summary.agent, thread: created.asSummary())
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Scroll offset reported by the conversation list, so the glass search
/// bar can fade out below it.
private struct ConversationScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct ConversationRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(ConversationAvatarSize.storageKey)
    private var avatarSize: String = ConversationAvatarSize.medium.rawValue

    var summary: ConversationSummary
    var isOpening: Bool

    var body: some View {
        HStack(spacing: Theme.spacingM) {
            AgentAvatarView(agent: summary.agent, size: avatarEdge)
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                HStack(spacing: Theme.spacingS) {
                    Text(summary.agent.name)
                        .font(summary.unreadCount > 0
                              ? Typography.heading : Typography.body)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if summary.pinned {
                        Image(systemName: "pin.fill")
                            .font(Typography.symbol(Typography.micro))
                            .foregroundStyle(Theme.textTertiary)
                            .transition(.scale.combined(with: .opacity))
                            .accessibilityLabel("已置顶")
                    }
                    if summary.turnActive {
                        HStack(spacing: Theme.spacingXS) {
                            TypingDots(tint: Theme.accent)
                            Text("正在回复…")
                                .font(Typography.micro)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .transition(.opacity)
                        .accessibilityLabel("正在回复")
                    }
                    Spacer()
                    if let lastActive = summary.lastActive {
                        Text(ChatTimeFormatter.string(from: lastActive))
                            .font(Typography.micro.monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                HStack(spacing: Theme.spacingS) {
                    Text(summary.preview.isEmpty ? "暂无消息" : summary.preview)
                        .font(Typography.secondary)
                        .foregroundStyle(Theme.textSecondary)
                        // Accessibility sizes get a second line instead
                        // of a harder truncation.
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    Spacer()
                    if isOpening {
                        ProgressView()
                            .controlSize(.small)
                            .transition(.opacity)
                    } else if summary.unreadCount > 0 {
                        UnreadBadge(count: summary.unreadCount)
                            .contentTransition(
                                .numericText(
                                    value: Double(summary.unreadCount)))
                            .transition(
                                .scale(scale: 0.6).combined(with: .opacity))
                    }
                }
            }
        }
        .frame(minHeight: Theme.minTouchTarget)
        .contentShape(Rectangle())
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: summary.unreadCount
        )
        .animation(
            Theme.quick(reduceMotion: reduceMotion), value: isOpening)
        .animation(
            Theme.quick(reduceMotion: reduceMotion), value: summary.pinned)
        .animation(
            Theme.quick(reduceMotion: reduceMotion),
            value: summary.turnActive
        )
    }

    private var avatarEdge: CGFloat {
        (ConversationAvatarSize(rawValue: avatarSize) ?? .medium).edge
    }

}

/// Long-press preview: who this is and the latest line in full,
/// without opening the thread.
private struct ConversationPreviewView: View {
    var summary: ConversationSummary

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacingM) {
            HStack(spacing: Theme.spacingM) {
                AgentAvatarView(agent: summary.agent, size: 52)
                VStack(alignment: .leading, spacing: Theme.spacingXS) {
                    Text(summary.agent.name)
                        .font(Typography.heading)
                    if let lastActive = summary.lastActive {
                        Text(ChatTimeFormatter.string(from: lastActive))
                            .font(Typography.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                Spacer()
                UnreadBadge(count: summary.unreadCount)
            }
            Text(summary.preview.isEmpty ? "暂无消息" : summary.preview)
                .font(Typography.secondary)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            if summary.pinned {
                Label("已置顶", systemImage: "pin.fill")
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(Theme.spacingL)
        .frame(width: 300)
    }
}

/// Top entry row shown only when pending items exist.
private struct PendingEntryRow: View {
    let count: Int
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.spacingM) {
                Image(systemName: "exclamationmark.bubble.fill")
                    .font(Typography.symbol(.body))
                    .foregroundStyle(Theme.warning)
                Text("待处理")
                    .font(Typography.body.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("\(count)")
                    .font(Typography.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.destructive, in: Capsule())
                Spacer()
                Image(systemName: "chevron.right")
                    .font(Typography.symbol(Typography.caption))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, Theme.screenMargin)
            .padding(.vertical, Theme.spacingS)
            .background(Theme.settingsCard, in: RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
            .padding(.horizontal, Theme.screenMargin)
            .padding(.top, Theme.spacingS)
        }
        .buttonStyle(.plain)
    }
}

@MainActor
private func storePendingCount(api: APIClient?) async -> Int {
    guard let api else { return 0 }
    do {
        let data = try await api.requestData(method: "GET", path: "/api/agents", query: [URLQueryItem(name: "scope", value: "mine")])
        guard let agents = try? JSONDecoder().decode([AgentSummary].self, from: data) else { return 0 }
        var total = 0
        for agent in agents {
            if let td = try? await api.requestData(method: "GET", path: APIClient.agentPath(agent.agentId) + "/threads", query: [URLQueryItem(name: "limit", value: "20")]),
               let threads = try? JSONDecoder().decode([ThreadSummary].self, from: td) {
                for t in threads where t.unreadCount > 0 || t.hitlPending != nil {
                    total += 1
                }
            }
        }
        return total
    } catch {
        return 0
    }
}
