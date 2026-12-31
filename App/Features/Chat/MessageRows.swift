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
