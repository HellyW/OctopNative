import SwiftUI
import UIKit

/// Message-stream presentation: the message bubble row, the tool
/// call card and the bottom pull-refresh capsule. Split out of
/// ChatView so the stream layout can evolve independently of the
/// page scaffolding (header, composer, gestures).

/// One message bubble. User messages align right in accent colour;
/// assistant messages render full-width with folded reasoning/tool cards.
struct MessageRow: View {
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
    /// Left-swipe distance of a queued bubble while the finger drags.
    @State private var queueSwipeOffset: CGFloat = 0

    /// Muse: the user bubble never exceeds ~75% of the screen width;
    /// longer drafts wrap inside.
    private var bubbleMaxWidth: CGFloat? {
        UIScreen.main.bounds.width * 0.75
    }

    /// Swipe-to-cancel threshold for queued bubbles: past this the
    /// release shatters the bubble instead of springing back.
    private static let queueSwipeCancelX: CGFloat = -80

    var body: some View {
        Group {
            if message.isUser {
                userBody
            } else {
                assistantBody
            }
        }
        .background {
            // A queued bubble owns its leftward swipe-to-delete: report
            // the row (at row level, so the swipe offset — a render
            // transform — cannot move the reported resting frame) as
            // left-claim-only drag territory. The page drawer never
            // opens from here; a rightward swipe still pops back.
            if message.isQueued {
                Color.clear.horizontalDragRegion(claimsRightward: false)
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
                    .font(Typography.caption)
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
        // Muse spec: user bubble caps at ~75% of the row width so
        // long drafts wrap instead of spanning the page.
        HStack(alignment: .bottom, spacing: Theme.spacingS) {
            Spacer(minLength: 48)
            if message.sendFailed {
                Button {
                    onResend()
                } label: {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(Typography.symbol(Typography.body))
                        .foregroundStyle(Theme.destructive)
                        .minTouchTarget()
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("发送失败，点按重发")
            }
            VStack(alignment: .trailing, spacing: Theme.spacingS) {
                if !message.text.isEmpty {
                    // User bubble: uniform 20 pt continuous corners on a
                    // neutral light-grey wash — the brand accent is
                    // reserved for the send key, links and status dots
                    // (Muse restraint), so the bubble stays quiet.
                    // No bubble tail — a small corner "pointing" at the
                    // sender is the dated look; modern chat (Kimi /
                    // ChatGPT / WeChat 8.x) rounds every corner.
                    Text(message.text)
                        .font(Typography.body)
                        .lineSpacing(Theme.readingLineSpacing)
                        .textSelection(.enabled)
                        .padding(.horizontal, Theme.bubblePaddingH)
                        .padding(.vertical, Theme.bubblePaddingV)
                        .background(
                            Theme.overlaySubtle,
                            in: RoundedRectangle(
                                cornerRadius: Theme.radiusBubble,
                                style: .continuous
                            )
                        )
                        .foregroundStyle(Theme.textPrimary)
                        .opacity(message.isQueued ? 0.55 : 1.0)
                        .frame(maxWidth: bubbleMaxWidth, alignment: .trailing)
                        .background {
                            // Global frame of the bubble for the
                            // shatter burst on swipe-delete.
                            GeometryReader { proxy in
                                Color.clear.onAppear {
                                    bubbleFrame = proxy.frame(in: .global)
                                }
                                .onChange(
                                    of: proxy.frame(in: .global)
                                ) { _, frame in
                                    bubbleFrame = frame
                                }
                            }
                        }
                }
                ForEach(message.attachments) { attachment in
                    AttachmentView(
                        agentId: agentId, attachment: attachment
                    )
                }
                if message.sendState == .sending {
                    Text("发送中…")
                        .font(Typography.micro)
                        .foregroundStyle(Theme.textSecondary)
                }
                if message.isQueued {
                    Text("排队中，上一条回复完自动发送 · 左滑删除")
                        .font(Typography.micro)
                        .foregroundStyle(Theme.textSecondary)
                }
                if message.sendFailed {
                    Text("发送失败，长按或点红圈重发")
                        .font(Typography.micro)
                        .foregroundStyle(Theme.destructive)
                }
            }
        }
        .offset(x: queueSwipeOffset)
        .gesture(queuedSwipe, including: message.isQueued ? .all : .none)
    }

    // Only queued bubbles carry the swipe gesture (including: .none
    // otherwise) — a plain scroll starting on any other user bubble
    // must stay with the list.

    /// Left-swipe a queued bubble to cancel it: the bubble tracks the
    /// finger, and past the threshold the release shatters it into
    /// particles (ParticleShatter) instead of springing back.
    private var queuedSwipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { value in
                guard message.isQueued,
                      abs(value.translation.width) > abs(value.translation.height)
                else { return }
                queueSwipeOffset = min(0, value.translation.width)
            }
            .onEnded { value in
                let offset = queueSwipeOffset
                withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
                    queueSwipeOffset = 0
                }
                guard message.isQueued, offset < Self.queueSwipeCancelX
                else { return }
                // Capture the bubble frame before the row vanishes,
                // then shatter it as the removal takes effect.
                let frame = bubbleGlobalFrame ?? .zero
                let text = message.text
                onCancelQueued()
                if !text.isEmpty {
                    ParticleShatter.burst(
                        text: text, frame: frame,
                        tint: Theme.textSecondary
                    )
                }
            }
    }

    @State private var bubbleFrame: CGRect = .zero

    private var bubbleGlobalFrame: CGRect? {
        bubbleFrame == .zero ? nil : bubbleFrame
    }

    private var assistantBody: some View {
        VStack(alignment: .leading, spacing: Theme.spacingS) {
            if showAgentName, !agentName.isEmpty {
                // Muse spec: assistant label rides the secondary
                // colour tier, not tertiary.
                Text(agentName)
                    .font(Typography.micro.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
            }
            if !message.reasoning.isEmpty {
                if message.isStreaming {
                    // Muse spec: while the reply streams, reasoning
                    // collapses to one animated small line — the fold
                    // only becomes tappable once the turn completes.
                    HStack(spacing: Theme.spacingS) {
                        TypingDots(tint: Theme.accent)
                        Text(" 思考中…")
                            .font(Typography.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            // Reasoning fold mirrors the tool-card
                            // idiom: one card, plain header row.
                            withAnimation(
                                Theme.standard(reduceMotion: reduceMotion)
                            ) {
                                reasoningExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: Theme.spacingS) {
                                Label("思考过程", systemImage: "brain")
                                    .font(Typography.caption)
                                    .foregroundStyle(Theme.textSecondary)
                                Spacer(minLength: Theme.spacingS)
                                Image(systemName: "chevron.down")
                                    .font(Typography.symbol(Typography.micro))
                                    .foregroundStyle(Theme.textTertiary)
                                    .rotationEffect(
                                        .degrees(reasoningExpanded ? 180 : 0))
                            }
                            // 16 pt on all four sides: header and body
                            // share the horizontal inset, and the header's
                            // 16/16 vertical padding gives the card the same
                            // air above the title as below the body.
                            .padding(.horizontal, Theme.spacingL)
                            .padding(.vertical, Theme.spacingL)
                            .frame(minHeight: Theme.minTouchTarget)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if reasoningExpanded {
                            Text(message.reasoning)
                                .font(Typography.caption)
                                .foregroundStyle(Theme.textSecondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, Theme.spacingL)
                                .padding(.bottom, Theme.spacingL)
                                .transition(
                                    .opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .themeCard(radius: Theme.radiusCard)
                }
            }
            ForEach(message.tools) { tool in
                ToolCallRow(tool: tool)
            }
            if !message.text.isEmpty {
                // Streaming: a blinking caret rides the text's own
                // baseline flow (MarkdownText, not Text) — it appends
                // inline under the last rendered block so the eye
                // tracks where the reply is growing.
                MarkdownText(text: message.text)
                if message.isStreaming {
                    StreamingCaret()
                }
            }
            ForEach(message.attachments) { attachment in
                AttachmentView(agentId: agentId, attachment: attachment)
            }
            if message.isStreaming && message.text.isEmpty && message.tools.isEmpty {
                HStack(spacing: Theme.spacingS) {
                    TypingDots(tint: Theme.accent)
                    Text("正在回复…")
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            if let errorText = message.errorText {
                Label(errorText, systemImage: "exclamationmark.triangle.fill")
                    .font(Typography.caption)
                    .foregroundStyle(Theme.destructive)
            }
            if !message.text.isEmpty && !message.isStreaming {
                Button {
                    onSpeak()
                } label: {
                    Label(isSpeaking ? "停止朗读" : "朗读",
                          systemImage: isSpeaking ? "stop.circle" : "speaker.wave.2")
                        .font(Typography.caption)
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

struct ToolCallRow: View {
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
                            .font(Typography.micro)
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
            // Header row plus, when folded, a one-line result digest so
            // finished calls answer "what came back" without expanding.
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                HStack(spacing: Theme.spacingS) {
                    Image(systemName: Self.icon(for: tool))
                        .font(Typography.symbol(Typography.secondary))
                        .foregroundStyle(
                            tool.isError ? Theme.destructive : Theme.textSecondary
                        )
                    Text(tool.name)
                        .font(Typography.secondary.weight(.medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: Theme.spacingS)
                    Text(tool.isFinished
                         ? (tool.isError ? "失败" : "完成")
                         : "执行中")
                        .font(Typography.micro.weight(.medium))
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
                if !isExpanded, let resultText = tool.resultText,
                   !resultText.isEmpty {
                    Text(resultText.replacingOccurrences(of: "\n", with: " "))
                        .font(Typography.micro)
                        .foregroundStyle(
                            tool.isError ? Theme.destructive : Theme.textTertiary
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .contentShape(Rectangle())
        }
        .padding(.horizontal, Theme.spacingL)
        .themeCard(radius: Theme.radiusCard)
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: isExpanded
        )
    }

    /// Semantic icon per tool family — browses/searches read as a
    /// magnifier, web as a globe, terminal stays a terminal. Falls
    /// back to the generic wrench; finished+failed overrides with
    /// checkmark-circle / the destructive tint from the caller.
    static func icon(for tool: ToolCallDisplay) -> String {
        if tool.isError { return "exclamationmark.triangle" }
        if tool.isFinished { return "checkmark.circle" }
        let name = tool.name.lowercased()
        if name.contains("browser") || name.contains("web")
            || name.contains("browse") {
            return "safari"
        }
        if name.contains("search") || name.contains("find") {
            return "magnifyingglass"
        }
        if name.contains("file") || name.contains("write")
            || name.contains("read") || name.contains("document") {
            return "doc.text"
        }
        if name.contains("code") || name.contains("exec")
            || name.contains("terminal") || name.contains("shell")
            || name.contains("command" ) {
            return "terminal"
        }
        if name.contains("image") || name.contains("photo")
            || name.contains("draw") || name.contains("paint") {
            return "photo"
        }
        if name.contains("knowledge") || name.contains("vector")
            || name.contains("memory") {
            return "books.vertical"
        }
        if name.contains("calendar") || name.contains("cron")
            || name.contains("schedule") {
            return "clock"
        }
        if name.contains("mail") || name.contains("message") {
            return "envelope"
        }
        return "wrench.and.screwdriver"
    }
}
/// Bottom-centred capsule for the pull-refresh flow: progress ring
/// while dragging, spinner while syncing.
struct PullIndicator: View {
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
                .font(Typography.caption.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, Theme.spacingM)
        .padding(.vertical, Theme.spacingS)
        .glassChrome(floating: true, in: Capsule())
    }
}

/// Blinking caret that follows the streamed reply — the "text is
/// still arriving" affordance. Static (half-opacity) under Reduce
/// Motion; hidden from VoiceOver (the streaming state itself is
/// announced by the typing placeholder).
struct StreamingCaret: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // phaseAnimator, not withAnimation(.repeatForever): a
        // repeating state animation can leak into page layout
        // transactions (see ChatStatusLine).
        let caret = Capsule()
            .fill(Theme.textPrimary)
            .frame(width: 2, height: 18)
        Group {
            if reduceMotion {
                caret
            } else {
                caret.phaseAnimator([1.0, 0.0]) { content, phase in
                    content.opacity(phase)
                } animation: { _ in
                    .easeInOut(duration: 0.55)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
