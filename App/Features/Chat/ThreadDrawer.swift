import SwiftUI

/// One row of the thread drawer: title, time, unread, current marker.
/// Same shape as ThreadListView's row so the two surfaces never
/// relearn a layout.
struct ThreadDrawerRow: View {
    var thread: ThreadSummary
    var isCurrent: Bool

    var body: some View {
        HStack(spacing: Theme.spacingM) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Theme.spacingS) {
                    if thread.pinned {
                        Image(systemName: "pin.fill")
                            .font(Typography.symbol(Typography.micro))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    Text(thread.displayTitle)
                        .font(Typography.secondary.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if thread.turnActive {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                if let lastActive = thread.lastActive {
                    Text(ChatTimeFormatter.string(from: lastActive))
                        .font(Typography.micro.monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer(minLength: Theme.spacingS)
            UnreadBadge(count: thread.unreadCount)
            if isCurrent {
                Circle()
                    .fill(Theme.accent)
                    .frame(width: 7, height: 7)
                    .accessibilityLabel("当前对话")
            }
        }
        .padding(.horizontal, Theme.spacingM)
        .padding(.vertical, Theme.spacingS)
        .frame(minHeight: Theme.minTouchTarget)
        .background(
            isCurrent ? Theme.overlaySubtle : Color.clear,
            in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
        )
        .contentShape(Rectangle())
        .animation(.none, value: isCurrent)
    }
}

/// Right-side drawer over the chat page: the current expert's threads
/// for switching, pulled in by a left swipe on the chat page. The
/// drag is interactive — the panel follows the finger, commits past
/// 120 pt (or a fast flick) and springs back below it.
struct ThreadDrawer: View {
    var agent: AgentSummary
    var currentThreadId: String
    var isPresented: Bool
    var threads: [ThreadSummary]
    var isLoading: Bool
    var isCreating: Bool
    var onSelect: (ThreadSummary) -> Void
    var onCreate: () -> Void
    var onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Live drag offset (points the panel has been pushed right).
    @State private var dragOffset: CGFloat = 0

    private var effectiveOffset: CGFloat {
        max(0, dragOffset)
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            backdrop
            panel
        }
        .simultaneousGesture(dismissDrag)
    }

    // MARK: - Layers

    private var backdrop: some View {
        Rectangle()
            .fill(Theme.scrim)
            .ignoresSafeArea()
            .opacity(isPresented ? (1 - Double(effectiveOffset) / 340) : 0)
            .contentShape(Rectangle())
            .onTapGesture(perform: onClose)
            .accessibilityLabel("关闭对话列表")
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.borderSubtle)
            list
        }
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous))
        .floatingShadow()
        .offset(x: isPresented ? effectiveOffset : 340)
        .animation(
            dragOffset == 0
                ? Theme.standard(reduceMotion: reduceMotion).speed(1.15)
                : nil,
            value: isPresented
        )
        .animation(
            Theme.standard(reduceMotion: reduceMotion).speed(1.15),
            value: threads.map(\.id)
        )
    }

    private var header: some View {
        HStack(spacing: Theme.spacingS) {
            VStack(alignment: .leading, spacing: 1) {
                Text("对话列表")
                    .font(Typography.secondary.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(agent.name)
                    .font(Typography.micro)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, Theme.spacingL)
        .padding(.vertical, Theme.spacingM)
    }

    @ViewBuilder
    private var list: some View {
        if isLoading && threads.isEmpty {
            SkeletonListRow(rows: 4, avatarSize: 32)
                .padding(.vertical, Theme.spacingM)
        } else {
            ScrollView {
                LazyVStack(spacing: Theme.spacingXS) {
                    newThreadRow
                    if threads.isEmpty {
                        if !isLoading {
                            Text("暂无历史对话")
                                .font(Typography.caption)
                                .foregroundStyle(Theme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, Theme.spacingXXL)
                        }
                    } else {
                        ForEach(threads) { thread in
                            Button {
                                Haptics.light()
                                onSelect(thread)
                            } label: {
                                ThreadDrawerRow(
                                    thread: thread,
                                    isCurrent: thread.threadId == currentThreadId
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(Theme.spacingM)
            }
        }
    }

    /// The leading 「新建对话」 row — always first, always reachable.
    private var newThreadRow: some View {
        Button {
            Haptics.light()
            onCreate()
        } label: {
            HStack(spacing: Theme.spacingS) {
                Image(systemName: "plus.circle.fill")
                    .font(Typography.symbol(Typography.body))
                    .foregroundStyle(Theme.accent)
                Text("新建对话")
                    .font(Typography.secondary.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if isCreating {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.horizontal, Theme.spacingM)
            .padding(.vertical, Theme.spacingS)
            .frame(minHeight: Theme.minTouchTarget)
            .background(
                Theme.overlaySubtle,
                in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isCreating)
    }

    // MARK: - Dismiss drag

    /// Drag right anywhere over the drawer to push it away; past
    /// 120 pt (or a fast flick) it commits, below it springs back.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                guard value.translation.width > 0,
                      abs(value.translation.height) < 60 else { return }
                dragOffset = value.translation.width
            }
            .onEnded { value in
                let commit = value.translation.width > 120
                    || abs(value.velocity.width) > 900
                if commit {
                    Haptics.success()
                    onClose()
                }
                withAnimation(Theme.standard(reduceMotion: reduceMotion).speed(1.2)) {
                    dragOffset = 0
                }
            }
    }
}

/// Long-press-anywhere affordance: a ring counts down around a
/// 「新会话」 target while the press holds; completing the ring opens a
/// fresh thread. Releasing early cancels silently — nothing fires by
/// accident. Pure presentation; the gesture lives in ChatContentView.
struct NewChatHoldRing: View {
    /// 0…1 progress of the hold.
    var progress: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.overlayPressed, lineWidth: 3)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Theme.accent, lineWidth: 3)
                .rotationEffect(.degrees(-90))
            VStack(spacing: 2) {
                Image(systemName: "plus.message")
                    .font(Typography.symbol(Typography.body))
                    .foregroundStyle(Theme.accent)
                Text("新会话")
                    .font(Typography.micro)
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.top, Theme.spacingXS)
        }
        .frame(width: 68, height: 68)
        .background(.regularMaterial, in: Circle())
        .overlay {
            Circle().strokeBorder(Theme.borderStrong, lineWidth: 1)
        }
        .cardShadow()
        .scaleEffect(0.9 + 0.1 * progress)
        .animation(Theme.strokeFollow(reduceMotion: reduceMotion), value: progress)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("长按创建新会话")
    }
}

/// Composer quick actions: one tap fills the draft with a ready-made
/// instruction. Client-side convenience only — the text travels in
/// the ordinary `user_turn`, no new endpoint, and the user can edit
/// the filled draft before sending.
enum ComposerQuickAction: CaseIterable, Hashable {
    /// Ask the expert to fold the long thread into a brief the next
    /// turn can carry — the closest thing to "compact context" the
    /// official contract offers, with zero server changes.
    case compactContext
    /// Continue the current task.
    case continueTask
    /// Summarize the conversation so far.
    case summarize

    var title: String {
        switch self {
        case .compactContext: return "压缩上下文"
        case .continueTask: return "继续"
        case .summarize: return "总结对话"
        }
    }

    var systemImage: String {
        switch self {
        case .compactContext: return "arrow.down.forward.and.arrow.up.backward"
        case .continueTask: return "arrow.forward.circle"
        case .summarize: return "text.alignleft"
        }
    }

    var draftText: String {
        switch self {
        case .compactContext:
            return "请把本轮对话压缩成一份简明上下文：保留关键结论、未完成事项和我提出的约束，去掉中间过程，控制在 300 字以内，然后我们继续。"
        case .continueTask:
            return "继续。"
        case .summarize:
            return "请用几句话总结我们目前的对话进展和下一步。"
        }
    }
}
