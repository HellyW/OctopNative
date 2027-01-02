import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Chat page for one expert — the official Octop model: the user talks
/// directly to this expert in its own threads. No dispatching, no
/// routing, no classifier; this client only improves interaction.
/// Push hides the tab bar (WeChat style). The top is a Claude-style
/// identity header (animated avatar + status capsule, glass call /
/// more buttons) over a transparent navigation bar with no title;
/// the system back button stays, so the edge-swipe pop gesture is
/// untouched (a custom back button or `navigationBarBackButtonHidden`
/// would disable it in SwiftUI).
struct ChatView: View {
    var agent: AgentSummary
    @State private var thread: ThreadSummary

    init(agent: AgentSummary, initialThread: ThreadSummary) {
        self.agent = agent
        _thread = State(initialValue: initialThread)
    }

    var body: some View {
        ChatContentView(agent: agent, thread: thread) { selected in
            thread = selected
        }
        .id(thread.threadId)
        .toolbar(.hidden, for: .tabBar)
    }
}

private struct ChatContentView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: ChatViewModel
    @StateObject private var dictation = SpeechDictation()
    @StateObject private var ttsPlayer = TTSPlayer()
    @State private var draft = ""
    @State private var draftBase = ""
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showingPhotoPicker = false
    @State private var showingFileImporter = false
    @State private var showingOptions = false
    @State private var showingCall = false
    @State private var showingDetail = false
    /// Thread drawer (left swipe pulls it in from the right).
    @State private var isDrawerOpen = false
    @State private var drawerThreads: [ThreadSummary] = []
    @State private var isDrawerLoading = false
    @State private var isCreatingThread = false
    /// Smart scroll: follow new content only near the bottom.
    @State private var isNearBottom = true
    @State private var hasNewBelow = false
    @State private var firstMessageId: String?
    @State private var lastMessageId: String?
    @State private var scrollProxy: ScrollViewProxy?
    /// Two-stage pull-to-refresh at the bottom of the list.
    @State private var pullPhase: PullRefreshPhase = .idle
    @State private var pullProgress: CGFloat = 0
    /// Brief notice after a cancelled pull ("已取消").
    @State private var pullNotice: String?
    /// Global frames of pending-attachment chips, for the remove
    /// shatter burst.
    @State private var pendingFrames: [String: CGRect] = [:]
    /// One shared simultaneous drag analysis: left swipe opens the
    /// drawer, right swipe goes back, pull-down dismisses the
    /// keyboard, pull-up at the bottom arms the two-stage refresh.
    @State private var dragBegan = false
    @State private var dragStart = CGPoint.zero
    /// The content-owned drag territory the drag STARTED inside,
    /// snapshotted at drag start: regions shift and even vanish
    /// mid-drag (swipe-deleting a queued row removes its region), so
    /// the end checks read this instead of the live list.
    @State private var dragStartOwner: HorizontalDragRegion?
    /// Global frames of content that owns horizontal drags — Markdown
    /// tables / code blocks (both directions) and queued bubbles
    /// (leftward only). A swipe starting inside one belongs to that
    /// content, never to the page gestures.
    @State private var horizontalDragRegions: [HorizontalDragRegion] = []
    @FocusState private var composerFocused: Bool
    @AppStorage(ChatAvatarSize.storageKey)
    private var chatAvatarSize: String = ChatAvatarSize.medium.rawValue

    @State private var agent: AgentSummary
    var thread: ThreadSummary
    var onSelectThread: (ThreadSummary) -> Void

    init(
        agent: AgentSummary,
        thread: ThreadSummary,
        onSelectThread: @escaping (ThreadSummary) -> Void
    ) {
        _viewModel = StateObject(wrappedValue: ChatViewModel(agent: agent, thread: thread))
        _agent = State(initialValue: agent)
        self.thread = thread
        self.onSelectThread = onSelectThread
    }

    private var draftKey: String {
        DraftStore.key(agentId: agent.agentId, threadId: thread.threadId)
    }

    var body: some View {
        VStack(spacing: 0) {
            customHeader
            messageList
                // Overlay, never in flow: inserting/removing the
                // banner must not resize the list or move the
                // header/composer (layout oscillation).
                .overlay(alignment: .top) {
                    if viewModel.connectionState == .reconnecting
                        || viewModel.connectionState == .failed {
                        connectionBanner
                            .padding(.horizontal, Theme.spacingL)
                            .padding(.vertical, Theme.spacingXS)
                    }
                }
            if let hitl = viewModel.pendingHitl {
                HitlCardView(
                    request: hitl,
                    isAnswering: viewModel.isAnsweringHitl
                ) { decisions in
                    Task { await viewModel.answerHitl(decisions: decisions) }
                }
                .padding(.horizontal, Theme.spacingL)
                .padding(.bottom, Theme.spacingS)
                .transition(
                    .move(edge: .bottom).combined(with: .opacity)
                )
            }
            if viewModel.cancelUnconfirmed {
                cancelUnconfirmedBanner
                    .padding(.horizontal, Theme.spacingL)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if viewModel.forceUnlocked {
                forceUnlockedBanner
                    .padding(.horizontal, Theme.spacingL)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if viewModel.isStalled && viewModel.isBusy {
                stalledBanner
                    .padding(.horizontal, Theme.spacingL)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !viewModel.pendingAttachments.isEmpty {
                pendingAttachmentStrip
                    .transition(
                        .move(edge: .bottom).combined(with: .opacity)
                    )
            }
            composer
        }
        // Fixed container insets, owned by the page: the system
        // container safe area (hidden nav/tab bars on iOS 26/27)
        // must not move the whole page. Top 54 clears the status
        // bar / Dynamic Island, bottom 26 clears the home
        // indicator (composer adds its own 8). The keyboard safe
        // area is a separate region and still lifts the composer.
        .padding(.top, 54)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // No root-level .animation(value:) here: animating the
        // whole VStack animates header/composer layout whenever a
        // banner/card inserts, which reads as vertical shaking.
        .background(Theme.bg)
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        // Thread drawer rides above everything, pulled in by a left
        // swipe on the list; hit testing stays off while closed so
        // chat interaction is untouched.
        .overlay(alignment: .trailing) {
            ThreadDrawer(
                agent: agent,
                currentThreadId: thread.threadId,
                isPresented: isDrawerOpen,
                threads: drawerThreads,
                isLoading: isDrawerLoading,
                isCreating: isCreatingThread,
                onSelect: { selectThread($0) },
                onCreate: { createNewChat() },
                onClose: { closeDrawer() }
            )
            .allowsHitTesting(isDrawerOpen)
        }
        .task(id: isDrawerOpen) {
            guard isDrawerOpen else { return }
            await loadDrawerThreads()
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            viewModel.attach(session: session)
            draft = UserDefaults.standard.string(forKey: draftKey) ?? ""
            await viewModel.start()
        }
        .onChange(of: session.channelEpoch) { _, _ in
            viewModel.handleChannelSwitch(session: session)
        }
        .onDisappear {
            dictation.stop()
            ttsPlayer.stop()
            viewModel.stop()
        }
        .onChange(of: draft) { _, newValue in
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: draftKey)
            } else {
                UserDefaults.standard.set(newValue, forKey: draftKey)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                viewModel.resync()
            }
        }
        .onChange(of: dictation.transcript) { _, transcript in
            guard dictation.isRecording || !transcript.isEmpty else { return }
            draft = DictationLogic.joinDraft(base: draftBase, spoken: transcript)
        }
        .errorAlert($viewModel.errorMessage)
        .onChange(of: dictation.errorMessage) { _, message in
            if let message {
                viewModel.errorMessage = message
                dictation.errorMessage = nil
            }
        }
        .onChange(of: ttsPlayer.errorMessage) { _, message in
            if let message {
                viewModel.errorMessage = message
                ttsPlayer.errorMessage = nil
            }
        }
        .photosPicker(
            isPresented: $showingPhotoPicker,
            selection: $photoItems,
            maxSelectionCount: 9,
            matching: .images
        )
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await addPhotos(items) }
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                for url in urls {
                    addFile(url)
                }
            }
        }
        .sheet(isPresented: $showingOptions) {
            ChatOptionsView(viewModel: viewModel)
        }
        .sheet(isPresented: $showingDetail) {
            NavigationStack {
                AgentDetailView(
                    agent: agent,
                    onUpdate: { updated in
                        // The sheet's edits must reach the chat header,
                        // so the agent value is replaced in place.
                        agent = updated
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("关闭") { showingDetail = false }
                    }
                }
            }
            .environmentObject(session)
        }
        .fullScreenCover(isPresented: $showingCall) {
            if let api = session.api {
                VoiceCallView(
                    agent: agent,
                    thread: thread,
                    api: api,
                    recent: viewModel.messages
                        .filter { !$0.text.isEmpty }
                        .map {
                            CallLine(isUser: $0.isUser, text: $0.text)
                        },
                    threadBusy: { [weak viewModel] in
                        guard let viewModel else { return false }
                        return viewModel.isBusy
                            || viewModel.pendingHitl != nil
                    }
                )
            }
        }
    }

    /// Muse-style custom header, replacing the system navigation bar:
    /// split floating glass pieces instead of one full-width bar — a
    /// back disc on the left, call and detail discs on the right, the
    /// avatar in its own glass ring, and the status line as a glass
    /// capsule under it. The identity itself is the menu entry —
    /// history, expert detail and model/mode stay reachable without a
    /// fourth button on the bar.
    private var headerAvatarEdge: CGFloat {
        (ChatAvatarSize(rawValue: chatAvatarSize) ?? .medium).edge
    }

    private var customHeader: some View {
        ZStack {
            // Centre identity: avatar on top, status line under it;
            // tapping it opens the secondary actions menu.
            Menu {
                Button {
                    Haptics.selection()
                    openDrawer()
                } label: {
                    Label("历史对话", systemImage: "clock.arrow.circlepath")
                }
                Button {
                    Haptics.selection()
                    showingDetail = true
                } label: {
                    Label("专家详情", systemImage: "person.crop.circle")
                }
                Button {
                    Haptics.selection()
                    showingOptions = true
                } label: {
                    Label("模型与模式", systemImage: "slider.horizontal.3")
                }
                Menu {
                    ForEach(ChatAvatarSize.allCases) { size in
                        Button {
                            Haptics.selection()
                            chatAvatarSize = size.rawValue
                        } label: {
                            if size.rawValue == chatAvatarSize {
                                Label(size.label, systemImage: "checkmark")
                            } else {
                                Text(size.label)
                            }
                        }
                    }
                } label: {
                    Label("头像大小", systemImage: "person.crop.circle")
                }
            } label: {
                VStack(spacing: 2) {
                    AgentAvatarView(
                        agent: agent,
                        size: headerAvatarEdge,
                        mood: viewModel.avatarMood
                    )
                    .frame(
                        width: headerAvatarEdge,
                        height: headerAvatarEdge)
                    .padding(2)
                    .frame(
                        width: headerAvatarEdge + 4,
                        height: headerAvatarEdge + 4)
                    .glassChrome(
                        floating: true, in: Circle()
                    )
                    ChatStatusLine(
                        mood: viewModel.avatarMood,
                        name: agent.name,
                        statusText: viewModel.statusText
                    )
                    .padding(.horizontal, Theme.spacingM)
                    .frame(height: 24)
                    .glassChrome(in: Capsule())
                }
                .frame(maxWidth: Theme.headerIdentityMaxWidth)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(agent.name)，\(viewModel.statusText)。更多操作")

            HStack(alignment: .bottom) {
                // Left glass disc — back.
                Button {
                    Haptics.selection()
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(Typography.symbol(Typography.body))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(
                            width: Theme.minTouchTarget,
                            height: Theme.minTouchTarget
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("返回")
                .glassChrome(
                    floating: true, in: Circle()
                )

                Spacer()

                // Right glass discs — call + detail.
                HStack(spacing: Theme.spacingS) {
                    Button {
                        Haptics.selection()
                        dictation.stop()
                        ttsPlayer.stop()
                        showingCall = true
                    } label: {
                        Image(systemName: "phone")
                            .font(Typography.symbol(Typography.body))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(
                                width: Theme.minTouchTarget,
                                height: Theme.minTouchTarget
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("语音通话")
                    .glassChrome(
                        floating: true, in: Circle()
                    )

                    Button {
                        Haptics.selection()
                        showingDetail = true
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(Typography.symbol(Typography.body))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(
                                width: Theme.minTouchTarget,
                                height: Theme.minTouchTarget
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("专家详情")
                    .glassChrome(
                        floating: true, in: Circle()
                    )
                }
            }
        }
        .padding(.horizontal, Theme.spacingS)
        .padding(.top, Theme.spacingS)
        .padding(.bottom, Theme.spacingXS)
        // Fixed height for the chosen avatar size: top 8 +
        // avatar ring (edge + 4) + spacing 2 + status capsule
        // 24 + bottom 4. Mood/text changes can never resize
        // or move the header; only the user's size choice does.
        .frame(height: headerAvatarEdge + 42)
    }

    private func addPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                continue
            }
            let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
            viewModel.addAttachment(
                data: data,
                filename: "photo-" + UUID().uuidString.prefix(8)
                    + (isPNG ? ".png" : ".jpg"),
                mediaType: isPNG ? "image/png" : "image/jpeg"
            )
        }
    }

    private func addFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        // Size gate before reading: an oversized file never lands in
        // memory at all.
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if let message = ChatViewModel.uploadRejectionMessage(
            dataBytes: fileSize, maxUploadBytes: viewModel.maxUploadBytes
        ) {
            viewModel.errorMessage = message
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            viewModel.errorMessage = "无法读取所选文件。"
            return
        }
        let type = UTType(filenameExtension: url.pathExtension)
        viewModel.addAttachment(
            data: data,
            filename: url.lastPathComponent,
            mediaType: type?.preferredMIMEType ?? "application/octet-stream"
        )
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.spacingM) {
                    if viewModel.hasMoreHistory {
                        Button {
                            Task { await viewModel.loadEarlier() }
                        } label: {
                            if viewModel.isLoadingHistory {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text("查看更早的消息")
                                    .font(Typography.caption)
                            }
                        }
                        .frame(
                            maxWidth: .infinity,
                            minHeight: Theme.minTouchTarget
                        )
                        .contentShape(Rectangle())
                    }
                    if viewModel.messages.isEmpty && viewModel.isLoadingHistory {
                        LoadingStateView(text: "正在加载对话…")
                            .padding(.top, Theme.spacingXXXL)
                    } else if viewModel.messages.isEmpty {
                        EmptyStateView(
                            title: "开始对话",
                            systemImage: "bubble.left.and.bubble.right",
                            message: agent.welcomeMessage
                                ?? agent.description
                                ?? "给 \(agent.name) 发第一条消息。"
                        )
                        .padding(.top, Theme.spacingXXXL)
                    }
                    let snapshot = viewModel.messages
                    ForEach(
                        Array(snapshot.enumerated()),
                        id: \.element.id
                    ) { index, message in
                        // Read the neighbour from the same snapshot:
                        // indexing the live array would mix rows from
                        // different generations mid-mutation.
                        let previous = index > 0 ? snapshot[index - 1] : nil
                        VStack(spacing: Theme.spacingS) {
                            if MessageTimeSeparator.shouldShow(
                                previous: previous?.date,
                                current: message.date
                            ) {
                                MessageTimeSeparator(date: message.date)
                                    .transition(.opacity)
                            }
                            MessageRow(
                                message: message,
                                agentId: agent.agentId,
                                agentName: agent.name,
                                showAgentName: previous == nil
                                    || (previous?.isUser ?? false),
                                isSpeaking: ttsPlayer.isSpeaking
                                    && ttsPlayer.speakingMessageId == message.id,
                                onResend: { viewModel.resend(messageId: message.id) },
                                onCancelQueued: { viewModel.cancelQueued(messageId: message.id) },
                                onSpeak: {
                                    if let api = session.api {
                                        ttsPlayer.toggle(
                                            api: api, text: message.text,
                                            messageId: message.id
                                        )
                                    }
                                }
                            )
                        }
                        // Muse-style rhythm: one gap inside a run,
                        // double the air where the speaker changes —
                        // the turn boundary reads before the text.
                        .padding(
                            .top,
                            previous.map { $0.isUser != message.isUser }
                                == true ? Theme.spacingM : 0
                        )
                        .id(message.id)
                        .transition(messageInTransition)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom-anchor")
                        .onAppear {
                            isNearBottom = true
                            hasNewBelow = false
                        }
                        .onDisappear {
                            isNearBottom = false
                        }
                }
                .padding(.horizontal, Theme.spacingL)
                .padding(.top, Theme.spacingM)
                // Extra bottom room so the last message can scroll
                // clear of the floating quick-action chips, which
                // overlay the composer instead of taking flow space.
                .padding(.bottom, Theme.spacingM + 44)
            }
            .scrollDismissesKeyboard(.immediately)
            .simultaneousGesture(pageDrag)
            .onPreferenceChange(HorizontalDragRegionsKey.self) { regions in
                horizontalDragRegions = regions
            }
            .overlay(alignment: .bottom) {
                if pullPhase != .idle || pullNotice != nil {
                    PullIndicator(
                        isBusy: pullPhase == .refreshing,
                        title: pullNotice
                            ?? (pullPhase == .refreshing
                                ? "正在同步历史…"
                                : pullPhase == .armed
                                    ? "松开立即刷新"
                                    : "继续上拉确认刷新，松开取消"),
                        progress: pullProgress
                    )
                    .padding(.bottom, Theme.spacingS)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                    .animation(
                        Theme.quick(reduceMotion: reduceMotion),
                        value: pullPhase
                    )
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !isNearBottom {
                    Button {
                        Haptics.light()
                        hasNewBelow = false
                        isNearBottom = true
                        scrollToBottom(proxy, animated: true)
                    } label: {
                        Label(
                            hasNewBelow ? "有新消息" : "回到底部",
                            systemImage: "arrow.down"
                        )
                        .font(Typography.caption.bold())
                        .padding(.horizontal, Theme.spacingM)
                        .frame(minHeight: Theme.minTouchTarget)
                        // Floats over the scrolling list — the one
                        // place real glass blur shows content moving
                        // behind it.
                        .glassChrome(floating: true, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.pressable)
                    .padding(Theme.spacingM)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                    .animation(
                        Theme.standard(reduceMotion: reduceMotion),
                        value: isNearBottom
                    )
                }
            }
            .onChange(of: viewModel.messages.count) { oldCount, newCount in
                // Prepending older history grows the count, changes
                // the first message and keeps the last one: never
                // yank to bottom or flag new messages for that.
                let grew = newCount > oldCount
                let prepended = grew
                    && viewModel.messages.first?.id != firstMessageId
                    && viewModel.messages.last?.id == lastMessageId
                    && lastMessageId != nil
                let lastIsOwn = viewModel.messages.last?.isUser == true
                if ChatScrollPolicy.shouldFollow(
                    isNearBottom: isNearBottom,
                    lastMessageIsOwn: lastIsOwn && grew,
                    prependedHistory: prepended
                ) {
                    scrollToBottom(proxy)
                } else if grew && !prepended && !isNearBottom {
                    hasNewBelow = true
                }
                firstMessageId = viewModel.messages.first?.id
                lastMessageId = viewModel.messages.last?.id
            }
            .onChange(of: viewModel.messages.last?.id) { _, _ in
                if isNearBottom {
                    scrollToBottom(proxy)
                }
            }
            .onChange(of: viewModel.messages.last?.text) { _, _ in
                if isNearBottom {
                    scrollToBottom(proxy)
                } else if viewModel.isBusy {
                    hasNewBelow = true
                }
            }
            .onChange(of: viewModel.pendingHitl) { _, _ in
                if isNearBottom {
                    scrollToBottom(proxy)
                }
            }
            .onAppear {
                scrollProxy = proxy
                scrollToBottom(proxy)
            }
        }
    }

    /// Shown while the socket is down: the turn keeps running
    /// server-side, reconnect + turn_status + history merge restore
    /// the exact state. Nothing is resent automatically. A quiet
    /// top strip under the header — pure status, no actions needed.
    private var connectionBanner: some View {
        InfoBanner(
            icon: "arrow.triangle.2.circlepath",
            text: "连接已断开，正在重连…正在执行的任务不会取消",
            tone: .info
        ) {}
    }

    /// Stop pressed, server never confirmed (15 s ladder done):
    /// retry stop, or force-unlock locally with the queue held.
    private var cancelUnconfirmedBanner: some View {
        InfoBanner(
            icon: "exclamationmark.triangle.fill",
            text: "服务端未确认停止，任务可能仍在执行。可重试停止，或强制解锁（排队消息不会自动发送）。",
            tone: .warning,
            actionLayout: .stacked
        ) {
            Button("重试停止") { viewModel.stopTurn() }
                .font(Typography.caption.weight(.semibold))
            Button("强制解锁") { viewModel.forceUnlock() }
                .font(Typography.caption.weight(.semibold))
                .foregroundStyle(Theme.destructive)
        }
    }

    private var forceUnlockedBanner: some View {
        InfoBanner(
            icon: "lock.open",
            text: viewModel.queuedCount > 0
                ? "已本地解锁，服务端可能仍在执行。\(viewModel.queuedCount) 条排队消息已暂停，确认后再发送。"
                : "已本地解锁，服务端可能仍在执行；新消息会先排队，确认后再发送。",
            tone: .warning,
            actionLayout: .stacked
        ) {
            if viewModel.queuedCount > 0 {
                Button("确认发送排队") {
                    viewModel.confirmSendQueuedAfterForceUnlock()
                }
                .font(Typography.caption.weight(.semibold))
            }
            Button("刷新状态") { viewModel.refreshTurnStatus() }
                .font(Typography.caption.weight(.semibold))
        }
    }

    /// Watchdog: busy but silent for TurnWatchdog.threshold.
    /// Offer stop / refresh; never auto-end or auto-resend.
    private var stalledBanner: some View {
        InfoBanner(
            icon: "hourglass",
            text: "长时间无响应，可能已卡住。",
            tone: .warning,
            actionLayout: .stacked
        ) {
            Button("刷新状态") { viewModel.refreshTurnStatus() }
                .font(Typography.caption.weight(.semibold))
            Button("停止") { viewModel.stopTurn() }
                .font(Typography.caption.weight(.semibold))
                .foregroundStyle(Theme.destructive)
            Button("强制解锁") { viewModel.forceUnlock() }
                .font(Typography.caption.weight(.semibold))
        }
    }

    /// New messages fade in with a slight rise; Reduce Motion keeps
    /// only the short fade `Theme.messageIn` collapses to.
    private var messageInTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .opacity.combined(with: .offset(y: Theme.spacingS))
    }

    /// Following streamed content scrolls WITHOUT animation:
    /// re-animating on every token batch while the content grows
    /// makes the bottom anchor bounce in/out of view and the
    /// whole page shake. Only explicit user taps animate.
    private func scrollToBottom(
        _ proxy: ScrollViewProxy, animated: Bool = false
    ) {
        if animated {
            withAnimation(Theme.quick(reduceMotion: reduceMotion)) {
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("bottom-anchor", anchor: .bottom)
        }
    }

    // MARK: - Gestures (drawer / back / pull refresh)

    /// One simultaneous drag gesture shared by four behaviours:
    /// left swipe opens the thread drawer, right swipe goes back,
    /// pull-down dismisses the keyboard, and a two-stage pull-up at
    /// the bottom syncs history.
    private var pageDrag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if !dragBegan {
                    dragBegan = true
                    dragStart = value.startLocation
                    dragStartOwner = horizontalDragRegions.first(
                        where: { $0.frame.contains(value.startLocation) })
                }
                guard !isDrawerOpen else { return }
                // Two-stage pull refresh: vertical pull up near the
                // bottom; horizontal drags never arm it. The progress
                // ring completes exactly at the arm threshold.
                guard value.translation.height < 0,
                      abs(value.translation.width) < 20,
                      isNearBottom else { return }
                pullProgress = min(
                    1, -value.translation.height / ChatGestures.pullArm)
                pullPhase = -value.translation.height
                    >= ChatGestures.pullArm ? .armed : .hinting
            }
            .onEnded { value in
                defer { resetDrag() }
                guard !isDrawerOpen else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                // Right swipe anywhere goes back to the conversation
                // list — the hidden system bar took its edge pop with
                // it, so the page provides the gesture itself. Content
                // that scrolls horizontally keeps its drag; queued
                // bubbles claim only leftward, so swiping them right
                // still navigates.
                if dx > ChatGestures.backOpenX,
                   abs(dx) > abs(dy) * ChatGestures.drawerDominance,
                   dragStartOwner?.claimsRightward != true {
                    Haptics.selection()
                    dismiss()
                    return
                }
                // Left swipe opens the drawer; keep clear of the
                // system edge-pop zone on the leading edge.
                // Direction lock + region yield: a horizontal drag
                // that began inside content that owns horizontal
                // drags (table / code block scrolling, a queued
                // bubble's own swipe) belongs to that content — even
                // at its end it never opens the drawer (predictable
                // over clever); the drawer opens from anywhere else,
                // or via the header menu.
                if dx < -ChatGestures.drawerOpenX,
                   abs(dx) > abs(dy) * ChatGestures.drawerDominance,
                   dragStart.x > ChatGestures.edgeGuardX,
                   dragStartOwner == nil {
                    Haptics.selection()
                    openDrawer()
                    return
                }
                // Pull-down with the keyboard up: dismiss and follow
                // the conversation to the bottom.
                if dy > ChatGestures.keyboardDismissY, composerFocused {
                    composerFocused = false
                    if let scrollProxy { scrollToBottom(scrollProxy) }
                    return
                }
                // Armed promised "松开立即刷新": any release in the
                // armed state commits. Dragging back below the arm
                // threshold returns to hinting, which cancels.
                if pullPhase == .armed {
                    refreshHistory()
                    return
                }
                if pullPhase == .hinting {
                    showPullNotice("已取消刷新")
                }
            }
    }

    private func resetDrag() {
        dragBegan = false
        dragStartOwner = nil
        pullProgress = 0
        if pullPhase != .refreshing { pullPhase = .idle }
    }

    private func showPullNotice(_ text: String) {
        pullNotice = text
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if pullNotice == text { pullNotice = nil }
        }
    }

    private func refreshHistory() {
        guard pullPhase != .refreshing else { return }
        pullPhase = .refreshing
        pullProgress = 1
        Task {
            await viewModel.syncHistory()
            pullPhase = .idle
            pullProgress = 0
            if isNearBottom, let scrollProxy { scrollToBottom(scrollProxy) }
        }
    }

    // MARK: - Thread drawer & new chat

    private func openDrawer() {
        isDrawerOpen = true
    }

    private func closeDrawer() {
        isDrawerOpen = false
    }

    private func selectThread(_ selected: ThreadSummary) {
        isDrawerOpen = false
        onSelectThread(selected)
    }

    private func loadDrawerThreads() async {
        // Instant stale data from the cache, then the network
        // refresh replaces it. On refresh failure the cached rows
        // stay (fetchThreads already reported the error).
        if drawerThreads.isEmpty,
           let cached = await viewModel.cachedThreads() {
            drawerThreads = cached
        }
        isDrawerLoading = true
        defer { isDrawerLoading = false }
        if let fresh = await viewModel.fetchThreads() {
            drawerThreads = fresh
        }
    }

    /// One fresh empty thread, then switch. Failure surfaces through
    /// the view model's error alert.
    private func createNewChat() {
        guard !isCreatingThread else { return }
        isCreatingThread = true
        Task {
            defer { isCreatingThread = false }
            if let created = await viewModel.createThread() {
                selectThread(created)
            }
        }
    }

    // MARK: - Composer quick actions

    /// Shown only on an empty draft: one tap fires a slash command
    /// straight into the conversation. "新对话" creates a fresh thread.
    private var quickActionsBar: some View {
        Group {
            if draft.isEmpty && viewModel.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.spacingS) {
                        Button {
                            createNewChat()
                        } label: {
                            quickChip(
                                "新对话",
                                systemImage: "plus.circle.fill",
                                primary: true
                            )
                        }
                        .buttonStyle(.pressable)
                        .disabled(isCreatingThread)
                        ForEach(ComposerQuickAction.allCases, id: \.self) { action in
                            Button {
                                Haptics.selection()
                                applyQuickAction(action)
                            } label: {
                                quickChip(
                                    action.title,
                                    systemImage: action.systemImage,
                                    primary: false
                                )
                            }
                            .buttonStyle(.pressable)
                        }
                    }
                    // The composer VStack already pads to the screen
                    // margin — an extra inset here would double-indent
                    // the chips against the field.
                    .padding(.top, Theme.spacingS)
                    .padding(.bottom, Theme.spacingXS)
                }
                .frame(height: 44)
            }
        }
        .frame(height: 44)
    }

    private func quickChip(
        _ title: String,
        systemImage: String,
        primary: Bool
    ) -> some View {
        Label(title, systemImage: systemImage)
            .font(Typography.caption.weight(.medium))
            .foregroundStyle(primary ? Theme.textInverse : Theme.textSecondary)
            .padding(.horizontal, Theme.spacingM)
            .padding(.vertical, Theme.spacingS)
            .frame(minHeight: 32)
            // Primary chip keeps its accent fill (colour = action);
            // the rest read as small glass capsules over the page.
            .glassChrome(enabled: !primary, in: Capsule())
            .background {
                if primary {
                    Capsule().fill(Theme.accent)
                }
            }
            .contentShape(Capsule())
    }

    private func applyQuickAction(_ action: ComposerQuickAction) {
        // Composer chips are direct commands now: they fire the
        // instruction straight through `user_turn` rather than filling
        // draft text for the user to edit.
        viewModel.send(text: action.command)
    }

    private var pendingAttachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.spacingS) {
                ForEach(viewModel.pendingAttachments) { pending in
                    pendingChip(pending)
                        .transition(
                            .scale(scale: 0.85).combined(with: .opacity)
                        )
                }
            }
            .padding(.horizontal, Theme.spacingL)
            .padding(.vertical, Theme.spacingS)
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: viewModel.pendingAttachments.map(\.id)
            )
        }
        .background(Theme.bg)
    }

    private func pendingChip(_ pending: PendingAttachment) -> some View {
        HStack(spacing: Theme.spacingS) {
            if pending.isImage, let image = UIImage(data: pending.data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 40, height: 40)
                    .clipShape(
                        RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                    )
            } else {
                Image(systemName: "doc")
                    .font(Typography.symbol(Typography.secondary))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                // Filename truncates by design (chip, not body text);
                // the full name is in the remove button's label.
                Text(pending.filename)
                    .font(Typography.caption)
                    .lineLimit(1)
                    .frame(maxWidth: 140, alignment: .leading)
                switch pending.status {
                case .uploading:
                    HStack(spacing: Theme.spacingXS) {
                        ProgressView().controlSize(.mini)
                        Text("上传中").font(Typography.micro).foregroundStyle(Theme.textSecondary)
                    }
                case .ready:
                    Text("已上传").font(Typography.micro).foregroundStyle(Theme.success)
                case .failed(let message):
                    Button("上传失败，点重试") {
                        viewModel.retryAttachment(id: pending.id)
                    }
                    .font(Typography.micro)
                    .padding(.vertical, Theme.spacingXS)
                    .contentShape(Rectangle())
                    .foregroundStyle(Theme.destructive)
                    .accessibilityHint(message)
                }
            }
            Button {
                removePending(pending)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(Typography.symbol(Typography.secondary))
                    .foregroundStyle(Theme.textSecondary)
                    .minTouchTarget()
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("移除附件 \(pending.filename)")
        }
        .padding(.leading, Theme.spacingS)
        .glassChrome(
            in: RoundedRectangle(
                cornerRadius: Theme.radiusField, style: .continuous))
        .background {
            // Global frame for the remove shatter burst.
            GeometryReader { proxy in
                Color.clear.onAppear {
                    pendingFrames[pending.id] = proxy.frame(in: .global)
                }
                .onChange(of: proxy.frame(in: .global)) { _, frame in
                    pendingFrames[pending.id] = frame
                }
            }
        }
        // Swipe up or long-press also removes; the x button above
        // remains the discoverable, VoiceOver-friendly path. The drag
        // is vertical-only and needs real travel, so horizontal strip
        // scrolling is unaffected.
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.height < -36
                        && abs(value.translation.width) < 60 {
                        removePending(pending)
                    }
                }
        )
        .contextMenu {
            Button(role: .destructive) {
                removePending(pending)
            } label: {
                Label("移除附件", systemImage: "trash")
            }
        }
    }

    private func removePending(_ pending: PendingAttachment) {
        Haptics.light()
        if let frame = pendingFrames[pending.id] {
            ParticleShatter.burst(
                text: pending.filename, frame: frame
            )
        }
        pendingFrames[pending.id] = nil
        withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
            viewModel.removeAttachment(id: pending.id)
        }
    }

    /// WeChat-style composer: one grey capsule field between a plus
    /// button and a mic button, with send (and stop while busy)
    /// outside the capsule. **Long-press the field to talk** — the
    /// press-and-hold gesture WeChat trained everyone on — while a
    /// plain tap still focuses typing. The mic button remains for
    /// discoverability and accessibility.
    private var composer: some View {
        VStack(spacing: Theme.spacingS) {
            HStack(alignment: .bottom, spacing: Theme.spacingS) {
                // Left of the field, WeChat layout: plus for photos
                // and files.
                Menu {
                    Button {
                        showingPhotoPicker = true
                    } label: {
                        Label("照片", systemImage: "photo")
                    }
                    Button {
                        showingFileImporter = true
                    } label: {
                        Label("文件", systemImage: "folder")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(Typography.symbol(Typography.body))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 36, height: Theme.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .disabled(!viewModel.canCompose)
                .accessibilityLabel("添加附件")

                // The capsule field. Long-press starts voice input
                // (WeChat muscle memory); a quick tap opens the
                // keyboard as always.
                fieldCapsule

                // Right of the field: mic — a plain tap toggles
                // dictation, long-press is reserved by the field.
                Button {
                    Haptics.light()
                    if dictation.isRecording {
                        dictation.stop()
                    } else {
                        draftBase = draft
                        dictation.toggle(
                            api: session.api,
                            hotwords: [agent.name, "Octop"])
                    }
                } label: {
                    Image(systemName: dictation.isRecording
                          ? "stop.fill" : "mic")
                        .font(Typography.symbol(Typography.body))
                        .foregroundStyle(
                            dictation.isRecording
                                ? Theme.destructive : Theme.textSecondary)
                        .frame(width: 36, height: Theme.minTouchTarget)
                        .contentShape(Rectangle())
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.pressable)
                .disabled(!viewModel.canCompose || dictation.isTranscribing)
                .accessibilityLabel(
                    dictation.isRecording ? "结束听写" : "语音输入")

                if viewModel.isBusy || viewModel.forceUnlocked {
                    stopButton
                        .transition(
                            .scale(scale: 0.8).combined(with: .opacity))
                }
                sendButton
            }
            // The floating pill: plus, field, mic, stop and send all
            // live inside one WeChat-style capsule — Liquid Glass on
            // iOS 26, material + hairline below it.
            .frame(minHeight: Theme.minTouchTarget)
            .padding(.horizontal, Theme.spacingS)
            .padding(.vertical, Theme.spacingXS)
            .glassChrome(
                floating: true,
                in: RoundedRectangle(
                    cornerRadius: Theme.radiusSheet, style: .continuous)
            )
            composerHint
        }
        .padding(.horizontal, Theme.spacingL)
        .padding(.bottom, Theme.spacingS)
        .background(Theme.bg)
        // Quick chips and the dictation indicator float ABOVE the
        // composer as overlays. In flow, their appear/disappear
        // changed the composer height (draft empty/non-empty,
        // dictation start/stop) and the whole page jumped.
        // No .animation(value: isBusy/isRecording) either: layout
        // must never animate.
        .overlay(alignment: .topLeading) {
            quickActionsBar
                .padding(.horizontal, Theme.spacingL)
                .offset(y: -44)
                // Hidden state reserves no flow space and must not
                // swallow touches meant for the message list.
                .allowsHitTesting(
                    draft.isEmpty
                        && viewModel.pendingAttachments.isEmpty)
        }
        .overlay(alignment: .topTrailing) {
            if dictation.isBusy || dictation.statusText != nil {
                dictationIndicator
                    .padding(.horizontal, Theme.spacingM)
                    .frame(height: 20)
                    .background(Theme.bg, in: Capsule())
                    .padding(.horizontal, Theme.spacingL)
                    .offset(y: -24)
            }
        }
    }

    /// The one-line hint under the composer: micro size, tertiary
    /// colour — present but never competing with the field.
    private var composerHint: some View {
        Text("内容由 AI 生成，请注意甄别")
            .font(Typography.micro)
            .foregroundStyle(Theme.textTertiary)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: 14)
    }

    /// The grey capsule the text sits in (WeChat's single input
    /// pill), plus the hold-to-talk affordance. While dictation is
    /// live the field shows the wave + hint instead of the caret.
    private var fieldCapsule: some View {
        Group {
            if dictation.isRecording {
                // Holding: waveform replaces the caret so the state
                // reads at a glance; releasing ends dictation.
                HStack(spacing: Theme.spacingM) {
                    HStack(alignment: .center, spacing: 2) {
                        ForEach(0..<5, id: \.self) { index in
                            Capsule()
                                .fill(Theme.accent)
                                .frame(
                                    width: Theme.dictationBarWidth,
                                    height: barHeight(index: index))
                        }
                    }
                    .animation(
                        Theme.levelFollow(reduceMotion: reduceMotion),
                        value: dictation.level
                    )
                    Text("松开结束，说话内容将转为文字")
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, Theme.spacingM)
                .frame(height: Theme.composerFieldHeight)
                .contentShape(Capsule())
                .onTapGesture {
                    Haptics.light()
                    dictation.cancel()
                    draft = draftBase
                }
            } else {
                TextField("发消息", text: $draft, axis: .vertical)
                    .focused($composerFocused)
                    // Grows with content up to roughly a third of the
                    // screen (~8 body lines), then scrolls inside the
                    // field — Muse's long-draft behaviour.
                    .lineLimit(1...8)
                    .font(Typography.body)
                    .padding(.horizontal, Theme.spacingM)
                    .padding(.vertical, Theme.composerFieldPaddingV)
                    .frame(minHeight: Theme.composerFieldHeight)
                    .disabled(!viewModel.canCompose)
            }
        }
        // The pill background lives on the composer row now; only
        // the hit area for hold-to-talk is defined here.
        .contentShape(RoundedRectangle(
            cornerRadius: Theme.radiusBubble, style: .continuous))
        // WeChat hold-to-talk: a hold ≥0.3 s starts dictation and
        // **releasing stops it** (the transcribed text lands in the
        // draft). A quick tap never reaches the long-press and still
        // focuses the keyboard; while already recording, a tap on the
        // wave cancels (draft restored above).
        .onLongPressGesture(minimumDuration: 0.3) {
            guard viewModel.canCompose, !dictation.isBusy else {
                return
            }
            Haptics.light()
            draftBase = draft
            dictation.beginHold(
                api: session.api,
                hotwords: [agent.name, "Octop"])
        } onPressingChanged: { pressing in
            // Finger lifted (before or after the hold fired): end the
            // hold session. A no-op when nothing was started.
            guard !pressing else { return }
            dictation.endHold()
        }
    }

    /// Always reachable while a turn runs, draft or not. Raised
    /// white disc with a square glyph, distinct from the send key;
    /// spinner while the cancel ladder is confirming.
    private var stopButton: some View {
        Button {
            Haptics.light()
            viewModel.stopTurn()
        } label: {
            Group {
                if viewModel.isCancelling {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.textPrimary)
                } else {
                    Image(systemName: "stop.fill")
                        .font(Typography.symbol(Typography.caption))
                        .foregroundStyle(Theme.textPrimary)
                }
            }
            .frame(width: 32, height: 32)
            .background(Theme.surfaceRaised, in: Circle())
            .overlay {
                Circle().strokeBorder(Theme.borderSubtle, lineWidth: 1)
            }
            .frame(width: 40, height: Theme.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(viewModel.isCancelling)
        .accessibilityLabel(viewModel.isCancelling ? "正在停止" : "停止回复")
    }

    private var sendButton: some View {
        Button {
            Haptics.light()
            if dictation.isRecording {
                dictation.stop()
            }
            let text = draft
            draft = ""
            draftBase = ""
            viewModel.send(text: text)
        } label: {
            Image(systemName: "arrow.up")
                .font(Typography.symbol(Typography.body))
                .foregroundStyle(
                    canSendDraft ? Theme.textInverse : Theme.textPlaceholder)
                .frame(width: 32, height: 32)
                .background(
                    canSendDraft ? Theme.accent : Theme.surfaceRaised,
                    in: Circle())
                .overlay {
                    if !canSendDraft {
                        Circle().strokeBorder(
                            Theme.borderSubtle, lineWidth: 1)
                    }
                }
                .frame(width: 40, height: Theme.minTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!canSendDraft)
        .accessibilityLabel(viewModel.isBusy ? "排队发送" : "发送")
        .animation(
            Theme.quick(reduceMotion: reduceMotion),
            value: canSendDraft
        )
    }

    /// Listening feedback: level bars + elapsed + status, so a
    /// silent or cloud session never looks like a hang.
    private var dictationIndicator: some View {
        HStack(spacing: Theme.spacingS) {
            if dictation.isRecording {
                HStack(alignment: .center, spacing: 2) {
                    ForEach(0..<5, id: \.self) { index in
                        Capsule()
                            .fill(Theme.destructive)
                            .frame(
                                width: Theme.dictationBarWidth,
                                height: barHeight(index: index))
                    }
                }
                .animation(
                    Theme.levelFollow(reduceMotion: reduceMotion),
                    value: dictation.level
                )
                Text(elapsedText)
                    .font(Typography.caption.monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(dictation.statusText ?? "正在听写")
                .font(Typography.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .frame(height: 20)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(dictation.statusText ?? "正在听写")
    }

    private func barHeight(index: Int) -> CGFloat {
        let thresholds: [Double] = [0.05, 0.2, 0.4, 0.6, 0.8]
        let active = dictation.level > thresholds[index]
        return active ? CGFloat(6 + index * 3) : 4
    }

    private var elapsedText: String {
        let total = Int(dictation.elapsed)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private var canSendDraft: Bool {
        viewModel.canCompose
            && !viewModel.hasUnreadyAttachments
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || viewModel.hasReadyAttachments)
    }
}

/// Model / conversation-mode / reasoning-mode choices for this thread.
/// Choices PATCH the thread (sticky) and ride on every `user_turn`.
private struct ChatOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        NavigationStack {
            List {
                if viewModel.modelPickerUnsupported {
                    Section("模型") {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自动")
                                .foregroundStyle(Theme.textSecondary)
                            Text("当前服务端版本不支持模型选择，请升级服务端后重试")
                                .font(Typography.caption)
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .frame(minHeight: Theme.minTouchTarget)
                        .opacity(0.75)
                    }
                }
                if viewModel.modelPickerAvailable,
                   let catalog = viewModel.modelCatalog {
                    Section("模型") {
                        Button {
                            viewModel.selectModel(ref: nil)
                        } label: {
                            row(title: "自动", subtitle: "由服务器按专家默认路由",
                                selected: viewModel.selectedModelRef == nil)
                        }
                        .buttonStyle(.plain)
                        ForEach(catalog) { model in
                            Button {
                                viewModel.selectModel(ref: model.ref)
                            } label: {
                                row(
                                    title: model.displayName,
                                    subtitle: model.providerName,
                                    selected: viewModel.selectedModelRef == model.ref
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section("对话模式") {
                    ForEach(
                        Array([("ask", "问答", "只回答，不动手"),
                               ("plan", "计划", "先出计划再确认"),
                               ("craft", "执行", "直接动手完成")].enumerated()),
                        id: \.offset
                    ) { _, option in
                        let (value, title, subtitle) = option
                        Button {
                            viewModel.selectConversationMode(value)
                        } label: {
                            row(title: title, subtitle: subtitle,
                                selected: viewModel.conversationMode == value)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section("思考") {
                    ForEach(
                        Array([("auto", "自动"), ("enabled", "开启"),
                               ("disabled", "关闭")].enumerated()),
                        id: \.offset
                    ) { _, option in
                        let (value, title) = option
                        Button {
                            viewModel.selectReasoningMode(value)
                        } label: {
                            row(title: title, subtitle: nil,
                                selected: viewModel.reasoningMode == value)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("模型与模式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(title: String, subtitle: String?, selected: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            if selected {
                Image(systemName: "checkmark")
                    .font(Typography.symbol(Typography.body))
                    .foregroundStyle(Theme.accent)
            }
        }
        .frame(minHeight: Theme.minTouchTarget)
        .contentShape(Rectangle())
    }
}

/// Two-stage bottom pull-refresh states: hinting (pulling, below the
/// arm threshold), armed (past it — release commits), refreshing.
private enum PullRefreshPhase: Equatable {
    case idle
    case hinting
    case armed
    case refreshing
}

/// Gesture thresholds for the chat page (points / seconds). One
/// shared simultaneous drag drives the drawer and the pull refresh,
/// so every threshold lives here.
private enum ChatGestures {
    /// Horizontal travel that opens the thread drawer.
    static let drawerOpenX: CGFloat = 56
    /// Horizontal travel (to the right) that pops back to the list.
    /// Same threshold as the drawer: one muscle memory, mirrored.
    static let backOpenX: CGFloat = 56
    /// The drag must be this much more horizontal than vertical.
    static let drawerDominance: CGFloat = 1.3
    /// Skip drags starting in the system edge-pop zone.
    static let edgeGuardX: CGFloat = 24
    /// Pull-down travel that dismisses the keyboard and follows to
    /// the bottom.
    static let keyboardDismissY: CGFloat = 32
    /// Pull-up travel that arms the refresh — releasing while armed
    /// commits immediately; dragging back below the threshold
    /// cancels.
    static let pullArm: CGFloat = 48
}


/// Centred micro-capsule stamp between message runs: first message,
/// a day change, or a five-minute gap starts a new one — never a
/// repeat inside the same window.
private struct MessageTimeSeparator: View {
    var date: Date?

    static func shouldShow(previous: Date?, current: Date?) -> Bool {
        guard let current else { return false }
        guard let previous else { return true }
        let calendar = Calendar.current
        if !calendar.isDate(previous, inSameDayAs: current) {
            return true
        }
        return current.timeIntervalSince(previous) >= 300
    }

    var body: some View {
        if let date {
            Text(ChatTimeFormatter.separatorString(from: date))
                .font(Typography.micro.monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, Theme.spacingM)
                .padding(.vertical, Theme.spacingXS)
                .background(Theme.fill, in: Capsule())
                .frame(maxWidth: .infinity)
        }
    }
}
