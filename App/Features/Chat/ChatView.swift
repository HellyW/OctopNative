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
    @State private var showingThreads = false
    @State private var showingDetail = false
    @State private var dictationPulse = false
    /// Smart scroll: follow new content only near the bottom.
    @State private var isNearBottom = true
    @State private var hasNewBelow = false
    @State private var firstMessageId: String?
    @State private var lastMessageId: String?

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
            messageList
            if let hitl = viewModel.pendingHitl {
                HitlCardView(
                    request: hitl,
                    isAnswering: viewModel.isAnsweringHitl
                ) { decisions in
                    Task { await viewModel.answerHitl(decisions: decisions) }
                }
                .padding(.horizontal, Theme.spacingM)
                .padding(.bottom, Theme.spacingS)
                .transition(
                    .move(edge: .bottom).combined(with: .opacity)
                )
            }
            if viewModel.connectionState == .reconnecting
                || viewModel.connectionState == .failed {
                connectionBanner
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
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            identityHeader
        }
        .task {
            viewModel.attach(session: session)
            draft = UserDefaults.standard.string(forKey: draftKey) ?? ""
            await viewModel.start()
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
            draft = draftBase + transcript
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
        .sheet(isPresented: $showingThreads) {
            ThreadListView(agent: agent, currentThreadId: thread.threadId) { selected in
                onSelectThread(selected)
            }
            .environmentObject(session)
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

    /// Claude-style identity header: animated avatar + status capsule
    /// centred between two equal slots (the left slot is empty — the
    /// system back button sits in the transparent bar above it, which
    /// is what keeps the edge-swipe pop gesture alive; the right slot
    /// holds the glass call / more buttons). Messages scroll under
    /// the material gradient, which extends up behind the bar.
    private var identityHeader: some View {
        // Identity is centred in a ZStack so a long capsule truncates
        // at 240 pt instead of being squeezed between the side slots;
        // the buttons layer sits above it on the right, the left slot
        // stays empty under the system back button.
        ZStack(alignment: .top) {
            VStack(spacing: Theme.spacingXS) {
                AnimatedAvatarView(
                    mood: viewModel.avatarMood,
                    fallbackName: agent.name,
                    fallbackImageURL: agent.iconURL.flatMap {
                        session.api?.absoluteURL(serverRelativePath: $0)
                    },
                    size: 54
                )
                ChatStatusCapsule(
                    mood: viewModel.avatarMood,
                    expertName: agent.name
                )
                .frame(maxWidth: 240)
            }
            .allowsHitTesting(false)
            HStack(spacing: Theme.spacingS) {
                Spacer()
                Button {
                    Haptics.selection()
                    dictation.stop()
                    ttsPlayer.stop()
                    showingCall = true
                } label: {
                    glassIcon("phone.fill")
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("语音通话")
                Menu {
                    Button {
                        Haptics.selection()
                        showingThreads = true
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
                    glassIcon("ellipsis")
                }
                .accessibilityLabel("更多")
            }
            // Centre the 44 pt buttons on the 54 pt avatar.
            .padding(.top, 5)
        }
        .padding(.horizontal, Theme.spacingL)
        .padding(.vertical, Theme.spacingS)
        .background {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask {
                    LinearGradient(
                        colors: [.black, .black.opacity(0.85), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .ignoresSafeArea(.container, edges: .top)
                .allowsHitTesting(false)
        }
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: viewModel.avatarMood
        )
    }

    private func glassIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.body.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(
                width: Theme.minTouchTarget,
                height: Theme.minTouchTarget
            )
            .background(.ultraThinMaterial, in: Circle())
            .overlay {
                Circle().strokeBorder(
                    Color.primary.opacity(0.06), lineWidth: 1
                )
            }
            .contentShape(Circle())
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.spacingL) {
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
                    if viewModel.messages.isEmpty && !viewModel.isLoadingHistory {
                        EmptyStateView(
                            title: "开始对话",
                            systemImage: "bubble.left.and.bubble.right",
                            message: agent.welcomeMessage
                                ?? agent.description
                                ?? "给 \(agent.name) 发第一条消息。"
                        )
                        .padding(.top, 40)
                    }
                    ForEach(viewModel.messages) { message in
                        MessageRow(
                            message: message,
                            agentId: agent.agentId,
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
            .scrollDismissesKeyboard(.interactively)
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
                                Color.primary.opacity(0.08), lineWidth: 1
                            )
                        }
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
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, Theme.spacingM)
        .padding(.vertical, Theme.spacingS)
        .background(Theme.warningBackground)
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
            .padding(.horizontal, Theme.spacingM)
            .padding(.vertical, Theme.spacingS)
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: viewModel.pendingAttachments.map(\.id)
            )
        }
        .background(.bar)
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
                        Text("上传中").font(.caption2).foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
                    .minTouchTarget()
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("移除附件 \(pending.filename)")
        }
        .padding(.leading, Theme.spacingS)
        .background(
            Theme.cardBackground,
            in: RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous)
        )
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

    private var composer: some View {
        VStack(spacing: Theme.spacingS) {
            HStack(spacing: Theme.spacingS) {
                Button {
                    showingOptions = true
                } label: {
                    Label(optionsChipText, systemImage: "slider.horizontal.3")
                        .font(.caption)
                        .lineLimit(1)
                        .padding(.horizontal, Theme.spacingM)
                        .padding(.vertical, Theme.spacingS)
                        .background(
                            Theme.cardBackground,
                            in: Capsule()
                        )
                        // Small chip, full-size touch target.
                        .frame(minHeight: Theme.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("模型与模式")
                Spacer()
                if dictation.isRecording {
                    dictationIndicator
                        .transition(.opacity)
                }
            }
            HStack(alignment: .bottom, spacing: Theme.spacingS) {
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
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                        .minTouchTarget()
                }
                .disabled(!viewModel.canCompose)
                .accessibilityLabel("添加附件")

                TextField("发消息", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .padding(.horizontal, Theme.spacingM)
                    .padding(.vertical, Theme.spacingS)
                    .frame(minHeight: Theme.minTouchTarget)
                    .background(
                        Theme.cardBackground,
                        in: RoundedRectangle(
                            cornerRadius: Theme.radiusBubble, style: .continuous
                        )
                    )
                    .disabled(!viewModel.canCompose)

                Button {
                    Haptics.light()
                    if dictation.isRecording {
                        dictation.stop()
                    } else {
                        draftBase = draft.isEmpty || draft.hasSuffix(" ")
                            ? draft : draft + " "
                        dictation.toggle()
                    }
                } label: {
                    Image(systemName: dictation.isRecording
                          ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(
                            dictation.isRecording ? Theme.destructive : Color.secondary
                        )
                        .minTouchTarget()
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.pressable)
                .disabled(!viewModel.canCompose)
                .accessibilityLabel(dictation.isRecording ? "结束听写" : "语音输入")

                sendButton
            }
        }
        .padding(.horizontal, Theme.spacingM)
        .padding(.vertical, Theme.spacingS)
        .background(.bar)
        .animation(
            Theme.quick(reduceMotion: reduceMotion),
            value: dictation.isRecording
        )
    }

    /// Send slot with three states — disabled (empty draft), ready,
    /// and stop while a turn runs. Icon swaps use symbol replace;
    /// the ready/disabled tint cross-fades. Reduce Motion drops both
    /// to instant changes via `Theme.quick` returning nil.
    private var sendButton: some View {
        Group {
            if viewModel.isBusy && !canSendDraft {
                Button {
                    Haptics.light()
                    viewModel.stopTurn()
                } label: {
                    if viewModel.isCancelling {
                        ProgressView()
                            .controlSize(.regular)
                            .minTouchTarget()
                    } else {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(Theme.destructive)
                            .minTouchTarget()
                    }
                }
                .disabled(viewModel.isCancelling)
                .accessibilityLabel(viewModel.isCancelling ? "正在停止" : "停止回复")
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else {
                Button {
                    Haptics.light()
                    let text = draft
                    draft = ""
                    draftBase = ""
                    viewModel.send(text: text)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(canSendDraft ? Theme.accent : Color.secondary)
                        .minTouchTarget()
                }
                .disabled(!canSendDraft)
                .accessibilityLabel(viewModel.isBusy ? "排队发送" : "发送")
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .buttonStyle(.pressable)
        .animation(
            Theme.quick(reduceMotion: reduceMotion),
            value: viewModel.isBusy
        )
        .animation(
            Theme.quick(reduceMotion: reduceMotion),
            value: canSendDraft
        )
    }

    /// Pulsing "listening" indicator. The pulse is a repeating
    /// opacity/scale on the dot only; under Reduce Motion it renders
    /// as a static dot + label.
    private var dictationIndicator: some View {
        HStack(spacing: Theme.spacingS) {
            Circle()
                .fill(Theme.destructive)
                .frame(width: 8, height: 8)
                .opacity(dictationPulse ? 0.35 : 1)
                .scaleEffect(dictationPulse && !reduceMotion ? 1.35 : 1)
                .animation(
                    reduceMotion
                        ? nil
                        : .easeInOut(duration: 0.7).repeatForever(autoreverses: true),
                    value: dictationPulse
                )
            Text("正在听写，点麦克风结束")
                .font(.caption)
                .foregroundStyle(Theme.destructive)
        }
        .onAppear { dictationPulse = true }
        .onDisappear { dictationPulse = false }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在听写，点麦克风结束")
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
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if selected {
                Image(systemName: "checkmark")
                    .foregroundStyle(Theme.accent)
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
                    .foregroundStyle(.secondary)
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
                    Text(message.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, Theme.spacingM)
                        .padding(.vertical, Theme.spacingS)
                        .background(
                            Theme.accent,
                            in: RoundedRectangle(
                                cornerRadius: Theme.radiusBubble, style: .continuous
                            )
                        )
                        .foregroundStyle(.white)
                        .opacity(message.isQueued ? 0.55 : 1.0)
                }
                ForEach(message.attachments) { attachment in
                    AttachmentView(
                        agentId: agentId, attachment: attachment, onDarkBubble: true
                    )
                }
                if message.sendState == .sending {
                    Text("发送中…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if message.isQueued {
                    Text("排队中，上一条回复完自动发送 · 长按取消")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
            if !message.reasoning.isEmpty {
                DisclosureGroup(isExpanded: $reasoningExpanded) {
                    Text(message.reasoning)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Label("思考过程", systemImage: "brain")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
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
                            .foregroundStyle(.secondary)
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
                            tool.isError ? Theme.destructive : Color.secondary
                        )
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, Theme.spacingXS)
        } label: {
            HStack(spacing: Theme.spacingS) {
                Image(systemName: tool.isFinished ? "checkmark.circle" : "wrench.and.screwdriver")
                    .foregroundStyle(
                        tool.isError ? Theme.destructive : Color.secondary
                    )
                Text(tool.name)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(tool.isFinished
                     ? (tool.isError ? "失败" : "完成")
                     : "执行中")
                    .font(.caption2)
                    .foregroundStyle(
                        tool.isError ? Theme.destructive : Color.secondary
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
        .themeCard()
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: isExpanded
        )
    }
}
