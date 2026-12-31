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
    /// One shared simultaneous drag analysis: left swipe opens the
    /// drawer, long hold (≈1.3 s, <10 pt travel) starts the new-chat
    /// ring, pull-down dismisses the keyboard, pull-up at the bottom
    /// arms the two-stage refresh.
    @State private var dragBegan = false
    @State private var dragStart = CGPoint.zero
    @State private var dragMaxTravel: CGFloat = 0
    @State private var dragStartDate = Date.distantPast
    @State private var holdActive = false
    @State private var holdStartDate = Date.distantPast
    @State private var holdTriggered = false
    @FocusState private var composerFocused: Bool

    init(
        agent: AgentSummary,
        thread: ThreadSummary,
        onSelectThread: @escaping (ThreadSummary) -> Void
    ) {
        _viewModel = StateObject(wrappedValue: ChatViewModel(agent: agent, thread: thread))
        self.agent = agent
        self.thread = thread
        self.onSelectThread = onSelectThread
    }

    var agent: AgentSummary
    var thread: ThreadSummary
    var onSelectThread: (ThreadSummary) -> Void

    private var draftKey: String {
        DraftStore.key(agentId: agent.agentId, threadId: thread.threadId)
    }

    var body: some View {
        VStack(spacing: 0) {
            customHeader
            messageList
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
            if viewModel.connectionState == .reconnecting
                || viewModel.connectionState == .failed {
                connectionBanner
                    .padding(.horizontal, Theme.spacingL)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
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
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: viewModel.pendingHitl
        )
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: viewModel.pendingAttachments.isEmpty
        )
        .background(Theme.bg)
        // New-chat hold ring: centred while the finger stays put,
        // completes at `ChatGestures.holdDuration`, cancels on release.
        .overlay {
            if holdActive {
                TimelineView(.animation(minimumInterval: 0.05)) { context in
                    NewChatHoldRing(
                        progress: min(
                            1,
                            max(
                                0,
                                context.date.timeIntervalSince(holdStartDate)
                                    / ChatGestures.holdDuration
                            )
                        )
                    )
                }
            }
        }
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
                AgentDetailView(agent: agent)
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
    /// back chevron on the left, the live identity centred above the
    /// status capsule, phone on the right. The identity itself is the
    /// menu entry — history, expert detail and model/mode stay
    /// reachable without a fourth button on the bar.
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
            } label: {
                VStack(spacing: 2) {
                    AnimatedAvatarView(
                        mood: viewModel.avatarMood,
                        fallbackName: agent.name,
                        fallbackImageURL: agent.iconURL.flatMap {
                            session.api?.absoluteURL(serverRelativePath: $0)
                        },
                        size: Theme.headerAvatar
                    )
                    ChatStatusLine(
                        mood: viewModel.avatarMood,
                        statusText: viewModel.statusText
                    )
                }
                .frame(maxWidth: Theme.headerIdentityMaxWidth)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(agent.name)，\(viewModel.statusText)。更多操作")

            HStack(alignment: .bottom) {
                Button {
                    Haptics.selection()
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(
                            width: Theme.minTouchTarget,
                            height: Theme.minTouchTarget
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("返回")

                Spacer()

                Button {
                    Haptics.selection()
                    dictation.stop()
                    ttsPlayer.stop()
                    showingCall = true
                } label: {
                    Image(systemName: "phone.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(
                            width: Theme.minTouchTarget,
                            height: Theme.minTouchTarget
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("语音通话")
            }
        }
        .padding(.horizontal, Theme.spacingS)
        .padding(.top, Theme.spacingXS)
        .padding(.bottom, Theme.spacingXS)
        .background(Theme.bg)
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: viewModel.avatarMood
        )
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
                                    .font(.footnote)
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
                            .padding(.top, 40)
                    } else if viewModel.messages.isEmpty {
                        EmptyStateView(
                            title: "开始对话",
                            systemImage: "bubble.left.and.bubble.right",
                            message: agent.welcomeMessage
                                ?? agent.description
                                ?? "给 \(agent.name) 发第一条消息。"
                        )
                        .padding(.top, 40)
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
                        MessageRow(
                            message: message,
                            agentId: agent.agentId,
                            agentName: agent.name,
                            showAgentName: previous == nil
                                || !(previous?.isUser ?? true),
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
                .padding(.vertical, Theme.spacingM)
                .animation(
                    Theme.messageIn(reduceMotion: reduceMotion),
                    value: viewModel.messages.count
                )
            }
            .scrollDismissesKeyboard(.immediately)
            .simultaneousGesture(pageDrag)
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
                }
            }
            .animation(
                Theme.quick(reduceMotion: reduceMotion),
                value: pullPhase
            )
            .overlay(alignment: .bottomTrailing) {
                if !isNearBottom {
                    Button {
                        Haptics.light()
                        hasNewBelow = false
                        isNearBottom = true
                        scrollToBottom(proxy)
                    } label: {
                        Label(
                            hasNewBelow ? "有新消息" : "回到底部",
                            systemImage: "arrow.down"
                        )
                        .font(.caption.bold())
                        .padding(.horizontal, Theme.spacingM)
                        .frame(minHeight: Theme.minTouchTarget)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(
                                Theme.borderStrong, lineWidth: 1)
                        }
                        .shadow(color: Theme.shadowSoft, radius: 16, x: 0, y: 4)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.pressable)
                    .padding(Theme.spacingM)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: isNearBottom
            )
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
    /// the exact state. Nothing is resent automatically.
    private var connectionBanner: some View {
        HStack(spacing: Theme.spacingS) {
            ProgressView()
                .controlSize(.small)
            Text("连接已断开，正在重连…正在执行的任务不会取消")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Theme.spacingM)
        .padding(.vertical, Theme.spacingS)
        .background(
            Theme.warningBackground,
            in: RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
    }

    /// Stop pressed, server never confirmed (15 s ladder done):
    /// retry stop, or force-unlock locally with the queue held.
    private var cancelUnconfirmedBanner: some View {
        bannerShell(
            icon: "exclamationmark.triangle.fill",
            text: "服务端未确认停止，任务可能仍在执行。可重试停止，或强制解锁（排队消息不会自动发送）。"
        ) {
            Button("重试停止") { viewModel.stopTurn() }
                .font(.footnote.weight(.semibold))
            Button("强制解锁") { viewModel.forceUnlock() }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.destructive)
        }
    }

    private var forceUnlockedBanner: some View {
        bannerShell(
            icon: "lock.open",
            text: viewModel.queuedCount > 0
                ? "已本地解锁，服务端可能仍在执行。\(viewModel.queuedCount) 条排队消息已暂停，确认后再发送。"
                : "已本地解锁，服务端可能仍在执行；新消息会先排队，确认后再发送。"
        ) {
            if viewModel.queuedCount > 0 {
                Button("确认发送排队") {
                    viewModel.confirmSendQueuedAfterForceUnlock()
                }
                .font(.footnote.weight(.semibold))
            }
            Button("刷新状态") { viewModel.refreshTurnStatus() }
                .font(.footnote.weight(.semibold))
        }
    }

    /// Watchdog: busy but silent for TurnWatchdog.threshold.
    /// Offer stop / refresh; never auto-end or auto-resend.
    private var stalledBanner: some View {
        bannerShell(
            icon: "hourglass",
            text: "长时间无响应，可能已卡住。"
        ) {
            Button("刷新状态") { viewModel.refreshTurnStatus() }
                .font(.footnote.weight(.semibold))
            Button("停止") { viewModel.stopTurn() }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.destructive)
            Button("强制解锁") { viewModel.forceUnlock() }
                .font(.footnote.weight(.semibold))
        }
    }

    /// Floating rounded card: icon + message on top, actions in a
    /// row below — long Chinese guidance wraps instead of squeezing
    /// buttons into the trailing edge.
    private func bannerShell<Actions: View>(
        icon: String,
        text: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.spacingS) {
            HStack(alignment: .top, spacing: Theme.spacingS) {
                Image(systemName: icon)
                    .foregroundStyle(Theme.warning)
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(Theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Buttons in a row at regular sizes, a column when
            // accessibility text sizes would overflow the width.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.spacingL) {
                    actions()
                }
                VStack(alignment: .leading, spacing: Theme.spacingXS) {
                    actions()
                }
            }
        }
        .padding(.horizontal, Theme.spacingM)
        .padding(.vertical, Theme.spacingS)
        .background(
            Theme.warningBackground,
            in: RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
    }

    /// New messages fade in with a slight rise; Reduce Motion keeps
    /// only the short fade `Theme.messageIn` collapses to.
    private var messageInTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .opacity.combined(with: .offset(y: Theme.spacingS))
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(Theme.quick(reduceMotion: reduceMotion)) {
            proxy.scrollTo("bottom-anchor", anchor: .bottom)
        }
    }

    // MARK: - Gestures (drawer / hold-to-create / pull refresh)

    /// One simultaneous drag gesture shared by four behaviours:
    /// left swipe opens the thread drawer, a still long hold runs
    /// the new-chat ring, pull-down dismisses the keyboard, and a
    /// two-stage pull-up at the bottom syncs history.
    private var pageDrag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !dragBegan {
                    dragBegan = true
                    dragStart = value.startLocation
                    dragStartDate = Date()
                    dragMaxTravel = 0
                    holdTriggered = false
                }
                let travel = abs(value.translation.width)
                    + abs(value.translation.height)
                dragMaxTravel = max(dragMaxTravel, travel)
                guard !isDrawerOpen else { return }
                let held = Date().timeIntervalSince(dragStartDate)
                // New-chat hold: arms after `ringDelay` (kept past the
                // context menu's own trigger time, so a message press
                // opens its menu and cancels this drag before any ring
                // appears); any real travel cancels.
                if dragMaxTravel < ChatGestures.holdMaxTravel,
                   held >= ChatGestures.ringDelay {
                    if !holdActive, !holdTriggered {
                        holdActive = true
                        holdStartDate = dragStartDate
                            .addingTimeInterval(ChatGestures.ringDelay)
                        Haptics.light()
                    }
                    // Fire at completion, not at release: a still
                    // finger may produce no further change events.
                    if holdActive, !holdTriggered,
                       held >= ChatGestures.ringDelay + ChatGestures.holdDuration {
                        holdTriggered = true
                        holdActive = false
                        Haptics.success()
                        createNewChat()
                        return
                    }
                } else if holdActive {
                    holdActive = false
                }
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
                // Fallback for a perfectly still finger that produced
                // no more change events after the ring completed.
                let held = Date().timeIntervalSince(dragStartDate)
                if holdActive, !holdTriggered,
                   held >= ChatGestures.ringDelay + ChatGestures.holdDuration {
                    holdTriggered = true
                    holdActive = false
                    Haptics.success()
                    createNewChat()
                    return
                }
                let dx = value.translation.width
                let dy = value.translation.height
                // Left swipe opens the drawer; keep clear of the
                // system edge-pop zone on the leading edge.
                if dx < -ChatGestures.drawerOpenX,
                   abs(dx) > abs(dy) * ChatGestures.drawerDominance,
                   dragStart.x > ChatGestures.edgeGuardX {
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
        holdActive = false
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

    /// Shown only on an empty draft: one tap fills the draft and
    /// focuses the field. "新对话" creates a fresh thread directly.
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
                    .padding(.vertical, Theme.spacingXS)
                }
                .transition(.opacity)
            }
        }
    }

    private func quickChip(
        _ title: String,
        systemImage: String,
        primary: Bool
    ) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .foregroundStyle(primary ? Theme.textInverse : Theme.textSecondary)
            .padding(.horizontal, Theme.spacingM)
            .padding(.vertical, 6)
            .background(primary ? Theme.accent : Theme.overlaySubtle, in: Capsule())
            .overlay {
                if !primary {
                    Capsule().strokeBorder(Theme.borderSubtle, lineWidth: 1)
                }
            }
            .frame(minHeight: 32)
            .contentShape(Capsule())
    }

    private func applyQuickAction(_ action: ComposerQuickAction) {
        // The filled text is just a draft — the user edits and sends
        // it through the ordinary `user_turn`; no server contract
        // changes.
        draft = action.draftText
        composerFocused = true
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
                        RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                    )
            } else {
                Image(systemName: "doc")
                    .frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                // Filename truncates by design (chip, not body text);
                // the full name is in the remove button's label.
                Text(pending.filename)
                    .font(.caption)
                    .lineLimit(1)
                    .frame(maxWidth: 140, alignment: .leading)
                switch pending.status {
                case .uploading:
                    HStack(spacing: Theme.spacingXS) {
                        ProgressView().controlSize(.mini)
                        Text("上传中").font(.caption2).foregroundStyle(Theme.textSecondary)
                    }
                case .ready:
                    Text("已上传").font(.caption2).foregroundStyle(Theme.success)
                case .failed(let message):
                    Button("上传失败，点重试") {
                        viewModel.retryAttachment(id: pending.id)
                    }
                    .font(.caption2)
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
                    .foregroundStyle(Theme.textSecondary)
                    .minTouchTarget()
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("移除附件 \(pending.filename)")
        }
        .padding(.leading, Theme.spacingS)
        .themeCard(radius: Theme.radiusInput)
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
            quickActionsBar
            HStack(spacing: Theme.spacingS) {
                Button {
                    showingOptions = true
                } label: {
                    Label(optionsChipText, systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, Theme.spacingM)
                        .padding(.vertical, 6)
                        .background(Theme.overlaySubtle, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(
                                Theme.borderSubtle, lineWidth: 1)
                        }
                        .frame(minHeight: Theme.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("模型与模式")
                Spacer()
                if dictation.isBusy || dictation.statusText != nil {
                    dictationIndicator
                        .transition(.opacity)
                }
            }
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
                        .font(.body.weight(.medium))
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
                        .font(.body.weight(.medium))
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
        }
        .padding(.horizontal, Theme.spacingL)
        .padding(.top, Theme.spacingXS)
        .padding(.bottom, Theme.spacingS)
        .background(Theme.bg)
        .animation(
            Theme.quick(reduceMotion: reduceMotion),
            value: dictation.isRecording
        )
        .animation(
            Theme.quick(reduceMotion: reduceMotion),
            value: viewModel.isBusy
        )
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
                        reduceMotion ? nil : .easeOut(duration: 0.12),
                        value: dictation.level
                    )
                    Text("松开结束，说话内容将转为文字")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, Theme.spacingM)
                .frame(minHeight: Theme.composerFieldHeight)
                .contentShape(Capsule())
                .onTapGesture {
                    Haptics.light()
                    dictation.cancel()
                    draft = draftBase
                }
            } else {
                TextField("发消息", text: $draft, axis: .vertical)
                    .focused($composerFocused)
                    .lineLimit(1...5)
                    .font(.body)
                    .padding(.horizontal, Theme.spacingM)
                    .padding(.vertical, Theme.composerFieldPaddingV)
                    .frame(minHeight: Theme.composerFieldHeight)
                    .disabled(!viewModel.canCompose)
            }
        }
        .background(Theme.fill, in: Capsule())
        .overlay {
            Capsule().strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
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

    /// Always reachable while a turn runs, draft or not. Ink disc
    /// with a square glyph (Claude convention); spinner while the
    /// cancel ladder is confirming.
    private var stopButton: some View {
        Button {
            Haptics.light()
            viewModel.stopTurn()
        } label: {
            Group {
                if viewModel.isCancelling {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.textInverse)
                } else {
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.textInverse)
                }
            }
            .frame(width: 32, height: 32)
            .background(Theme.accent, in: Circle())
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
                .font(.body.weight(.bold))
                .foregroundStyle(
                    canSendDraft ? Theme.textInverse : Theme.textTertiary)
                .frame(width: 32, height: 32)
                .background(
                    canSendDraft ? Theme.accent : Theme.overlayPressed,
                    in: Circle())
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
                    reduceMotion ? nil : .easeOut(duration: 0.12),
                    value: dictation.level
                )
                Text(elapsedText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(dictation.statusText ?? "正在听写")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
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

    private var optionsChipText: String {
        let modeText: String
        switch viewModel.conversationMode {
        case "ask": modeText = "问答"
        case "plan": modeText = "计划"
        default: modeText = "执行"
        }
        if viewModel.modelPickerAvailable {
            return viewModel.selectedModelName + " · " + modeText
        }
        return modeText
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
                                .font(.caption)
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
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            if selected {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.controlTint)
            }
        }
        .frame(minHeight: Theme.minTouchTarget)
        .contentShape(Rectangle())
    }
}

/// One message bubble. User messages align right in accent colour;
/// assistant messages render full-width with folded reasoning/tool cards.
private struct MessageRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var message: DisplayMessage
    var agentId: String
    var agentName: String = ""
    /// Group header rule: the expert's name shows above its first
    /// reply of a run (or when the previous row was the user's), not
    /// above every message — a full transcript with a name caption on
    /// each bubble reads as clutter, not context.
    var showAgentName: Bool = true
    var isSpeaking: Bool
    var onResend: () -> Void
    var onCancelQueued: () -> Void
    var onSpeak: () -> Void

    @State private var reasoningExpanded = false

    var body: some View {
        Group {
            if message.isUser {
                userBody
            } else {
                assistantBody
            }
        }
        .contextMenu {
            if !message.text.isEmpty {
                Button {
                    Haptics.selection()
                    UIPasteboard.general.string = message.text
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }
            }
            if message.sendFailed {
                Button {
                    onResend()
                } label: {
                    Label("重新发送", systemImage: "arrow.clockwise")
                }
            }
            if !message.text.isEmpty {
                ShareLink(item: message.text) {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
            }
            if message.isQueued {
                Button(role: .destructive) {
                    onCancelQueued()
                } label: {
                    Label("取消排队", systemImage: "xmark.circle")
                }
            }
            if !message.isUser && !message.text.isEmpty {
                Button {
                    onSpeak()
                } label: {
                    Label(isSpeaking ? "停止朗读" : "朗读",
                          systemImage: isSpeaking ? "stop.circle" : "speaker.wave.2")
                }
            }
        } preview: {
            // Text-only preview: re-rendering attachments/tool cards
            // here would duplicate their downloads and gestures.
            if message.text.isEmpty {
                Text(message.isUser ? "附件消息" : "工具调用")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(Theme.spacingL)
            } else {
                ScrollView {
                    Text(message.text)
                        .textSelection(.disabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.spacingL)
                }
                .frame(maxWidth: 320, maxHeight: 360)
            }
        }
    }

    private var userBody: some View {
        HStack(alignment: .bottom, spacing: Theme.spacingS) {
            Spacer(minLength: 48)
            if message.sendFailed {
                Button {
                    onResend()
                } label: {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(Theme.destructive)
                        .minTouchTarget()
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("发送失败，点按重发")
            }
            VStack(alignment: .trailing, spacing: Theme.spacingS) {
                if !message.text.isEmpty {
                    // User bubble: uniform 20 pt continuous corners, soft
                    // accent wash, ink text, 14×10 insets, reading leading.
                    // No bubble tail — a small corner "pointing" at the
                    // sender is the dated look; modern chat (Kimi /
                    // ChatGPT / WeChat 8.x) rounds every corner.
                    Text(message.text)
                        .font(.body)
                        .lineSpacing(Theme.readingLineSpacing)
                        .textSelection(.enabled)
                        .padding(.horizontal, Theme.bubblePaddingH)
                        .padding(.vertical, Theme.bubblePaddingV)
                        .background(
                            Theme.accentSoft,
                            in: RoundedRectangle(
                                cornerRadius: Theme.radiusBubble,
                                style: .continuous
                            )
                        )
                        .foregroundStyle(Theme.textPrimary)
                        .opacity(message.isQueued ? 0.55 : 1.0)
                }
                ForEach(message.attachments) { attachment in
                    AttachmentView(
                        agentId: agentId, attachment: attachment
                    )
                }
                if message.sendState == .sending {
                    Text("发送中…")
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                }
                if message.isQueued {
                    Text("排队中，上一条回复完自动发送 · 长按取消")
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                }
                if message.sendFailed {
                    Text("发送失败，长按或点红圈重发")
                        .font(.caption2)
                        .foregroundStyle(Theme.destructive)
                }
            }
        }
    }

    private var assistantBody: some View {
        VStack(alignment: .leading, spacing: Theme.spacingS) {
            if showAgentName, !agentName.isEmpty {
                Text(agentName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Theme.textTertiary)
            }
            if !message.reasoning.isEmpty {
                DisclosureGroup(isExpanded: $reasoningExpanded) {
                    Text(message.reasoning)
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Label("思考过程", systemImage: "brain")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(minHeight: Theme.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .animation(
                    Theme.standard(reduceMotion: reduceMotion),
                    value: reasoningExpanded
                )
            }
            ForEach(message.tools) { tool in
                ToolCallRow(tool: tool)
            }
            if !message.text.isEmpty {
                MarkdownText(text: message.text)
            }
            ForEach(message.attachments) { attachment in
                AttachmentView(agentId: agentId, attachment: attachment)
            }
            if message.isStreaming && message.text.isEmpty && message.tools.isEmpty {
                HStack(spacing: Theme.spacingS) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在回复…")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            if let errorText = message.errorText {
                Label(errorText, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.destructive)
            }
            if !message.text.isEmpty && !message.isStreaming {
                Button {
                    onSpeak()
                } label: {
                    Label(isSpeaking ? "停止朗读" : "朗读",
                          systemImage: isSpeaking ? "stop.circle" : "speaker.wave.2")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(minHeight: Theme.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ToolCallRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var tool: ToolCallDisplay

    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: Theme.spacingS) {
                if !tool.argsText.isEmpty {
                    if !tool.isFinished
                        && !ToolArgsFormatter.isCompleteJSON(tool.argsText) {
                        Text("参数生成中…")
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Text(ToolArgsFormatter.displayText(tool.argsText))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let resultText = tool.resultText, !resultText.isEmpty {
                    Divider()
                    Text(String(resultText.prefix(4000)))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(
                            tool.isError ? Theme.destructive : Theme.textSecondary
                        )
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, Theme.spacingXS)
        } label: {
            HStack(spacing: Theme.spacingS) {
                Image(systemName: tool.isFinished ? "checkmark.circle" : "wrench.and.screwdriver")
                    .font(.subheadline)
                    .foregroundStyle(
                        tool.isError ? Theme.destructive : Theme.textSecondary
                    )
                Text(tool.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: Theme.spacingS)
                Text(tool.isFinished
                     ? (tool.isError ? "失败" : "完成")
                     : "执行中")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(
                        tool.isError
                            ? Theme.destructive : Theme.textSecondary
                    )
                    .padding(.horizontal, Theme.spacingS)
                    .padding(.vertical, Theme.spacingXS)
                    .background(
                        tool.isError
                            ? Theme.destructiveSoft
                            : Theme.overlaySubtle,
                        in: Capsule()
                    )
                if !tool.isFinished {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            .frame(minHeight: Theme.minTouchTarget)
            .contentShape(Rectangle())
        }
        .padding(.horizontal, Theme.spacingM)
        .themeCard(radius: Theme.radiusCard)
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: isExpanded
        )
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
/// shared simultaneous drag drives the drawer, the hold ring and the
/// pull refresh, so every threshold lives here.
private enum ChatGestures {
    /// Delay before the new-chat ring appears. Kept past the context
    /// menu's own trigger time: opening a message menu cancels this
    /// drag first, so a message long-press never flashes the ring.
    static let ringDelay: TimeInterval = 0.6
    /// Ring duration once visible; release earlier cancels.
    static let holdDuration: TimeInterval = 1.3
    /// Total travel the finger may drift before the hold cancels.
    static let holdMaxTravel: CGFloat = 10
    /// Horizontal travel that opens the thread drawer.
    static let drawerOpenX: CGFloat = 56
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

/// Bottom-centred capsule for the pull-refresh flow: progress ring
/// while dragging, spinner while syncing.
private struct PullIndicator: View {
    var isBusy: Bool
    var title: String
    var progress: CGFloat

    var body: some View {
        HStack(spacing: Theme.spacingS) {
            if isBusy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Circle()
                    .trim(from: 0, to: max(0.08, progress))
                    .stroke(Theme.accent, lineWidth: 2)
                    .rotationEffect(.degrees(-90))
                    .frame(width: 14, height: 14)
            }
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, Theme.spacingM)
        .padding(.vertical, Theme.spacingS)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
        .shadow(color: Theme.shadowSoft, radius: 12, x: 0, y: 3)
    }
}
