import SwiftUI
import UIKit

/// Full-screen voice call with the current expert (WeChat-style call
/// page). The realtime model talks; real work goes back to this
/// expert's thread as an ordinary turn.
struct VoiceCallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var engine: VoiceCallEngine
    @State private var showingVoices = false
    @State private var showingKeySetup = false
    @State private var captionsExpanded: Bool

    private let agent: AgentSummary
    private let api: APIClient

    init(
        agent: AgentSummary,
        thread: ThreadSummary,
        api: APIClient,
        recent: [CallLine],
        threadBusy: @escaping () -> Bool
    ) {
        self.agent = agent
        self.api = api
        _engine = StateObject(wrappedValue: VoiceCallEngine(
            agent: agent, thread: thread, api: api,
            recent: recent, threadBusy: threadBusy))
        _captionsExpanded = State(
            initialValue: CallSettings.loadPrefs().captionsExpanded)
        _showingKeySetup = State(initialValue: CallSettings.apiKey == nil)
    }

    var body: some View {
        ZStack {
            // Brand wash from the top — a call screen needs depth,
            // but 35% (the old value) read as a grey band, not depth.
            LinearGradient(
                colors: [
                    Theme.accent.opacity(0.12),
                    Theme.bg,
                ],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: Theme.spacingL) {
                header
                Spacer(minLength: Theme.spacingS)
                captions
                if let task = engine.task {
                    taskCard(task)
                        .transition(
                            .move(edge: .bottom).combined(with: .opacity))
                }
                if engine.timeLimitWarning, engine.phase == .live {
                    Text("通话将在 1 分钟后达到 60 分钟上限")
                        .font(Typography.caption)
                        .foregroundStyle(Theme.warning)
                        .transition(.opacity)
                }
                controls
            }
            .padding(.horizontal, Theme.spacingXL)
            .padding(.vertical, Theme.spacingL)
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: engine.phase
            )
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: engine.task?.id
            )
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: engine.task?.status
            )
            .animation(
                Theme.quick(reduceMotion: reduceMotion),
                value: engine.timeLimitWarning
            )
        }
        .task {
            if !showingKeySetup {
                await engine.start()
            }
        }
        .onDisappear {
            engine.hangup()
        }
        .sheet(isPresented: $showingVoices) {
            voicePicker
        }
        .sheet(isPresented: $showingKeySetup) {
            NavigationStack {
                VoiceCallSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") {
                                Haptics.light()
                                showingKeySetup = false
                                if CallSettings.apiKey != nil,
                                   engine.phase == .connecting {
                                    Task { await engine.start() }
                                } else if CallSettings.apiKey == nil {
                                    // No key, no call: don't sit in
                                    // a fake "dialing" state.
                                    engine.hangup()
                                    dismiss()
                                }
                            }
                        }
                    }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: Theme.spacingM) {
            avatar
            Text(agent.name)
                .font(Typography.title.weight(.bold))
                .multilineTextAlignment(.center)
            HStack(spacing: Theme.spacingS) {
                if engine.phase == .connecting
                    || engine.phase == .reconnecting {
                    ProgressView()
                        .controlSize(.small)
                        .transition(.opacity)
                }
                Text(engine.statusText)
                    .font(Typography.secondary)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .id(engine.statusText)
                    .transition(.opacity)
            }
            .animation(
                Theme.quick(reduceMotion: reduceMotion),
                value: engine.statusText
            )
            if engine.phase == .live || engine.phase == .reconnecting {
                Text(engine.clockText)
                    .font(Typography.secondary.monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(
                        .numericText(
                            value: Double(engine.elapsedSeconds)))
                    .transition(.opacity)
            }
            if let route = engine.route, engine.phase == .live {
                Label(route.label, systemImage: route.isExternal
                    ? "headphones" : (engine.speakerOn
                        ? "speaker.wave.2.fill" : "iphone"))
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .transition(.opacity)
            }
            if engine.errorCode == .micDenied {
                Button("去系统设置允许麦克风") {
                    Haptics.light()
                    if let url = URL(
                        string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(Typography.caption)
                .frame(minHeight: Theme.minTouchTarget)
            }
            if engine.errorCode?.isKeyProblem == true {
                Button("去填写 DashScope Key") {
                    Haptics.light()
                    showingKeySetup = true
                }
                .font(Typography.caption)
                .frame(minHeight: Theme.minTouchTarget)
            }
        }
        .padding(.top, Theme.spacingXL)
    }

    /// Halo around the avatar: breathes while dialing/reconnecting,
    /// follows the live voice level once connected, and sits still
    /// under Reduce Motion. The timeline pauses whenever the scale
    /// is not time-driven, so it costs nothing during a call.
    private var levelRing: some View {
        TimelineView(
            .animation(
                minimumInterval: 1.0 / 30.0,
                paused: reduceMotion
                    || engine.phase == .live
                    || engine.phase == .ended)
        ) { context in
            Circle()
                .stroke(Theme.accent.opacity(0.6), lineWidth: 3)
                .scaleEffect(ringScale(at: context.date))
                .opacity(engine.phase == .live ? 0.9 : 0.25)
        }
        .animation(
            Theme.quick(reduceMotion: reduceMotion), value: activeLevel)
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: engine.phase
        )
        .accessibilityHidden(true)
    }

    private func ringScale(at date: Date) -> CGFloat {
        if reduceMotion || engine.phase == .ended { return 1 }
        if engine.phase == .live {
            return 1 + CGFloat(activeLevel) * 0.18
        }
        // One slow breath every 2.4 s between 1.00 and 1.08.
        let phase = date.timeIntervalSinceReferenceDate
            * 2 * Double.pi / 2.4
        return 1.04 + 0.04 * CGFloat(sin(phase))
    }

    private var activeLevel: Float {
        engine.talkState == .botSpeaking
            ? engine.botLevel : engine.micLevel
    }

    /// Animated expert avatar: the mood picks the looping clip
    /// (dialing = thinking, bot speaking = executing, ended = done /
    /// error). The tap-to-interrupt control stays on the wrapper so
    /// VoiceOver still sees one button.
    private var avatar: some View {
        AnimatedAvatarView(
            mood: callMood,
            fallbackName: agent.name,
            fallbackID: agent.agentId,
            fallbackImageURL: agent.iconURL.flatMap {
                api.absoluteURL(serverRelativePath: $0)
            },
            size: 128
        )
        .overlay { levelRing }
        .onTapGesture {
            Haptics.selection()
            engine.interrupt()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("打断当前说话")
        .accessibilityAddTraits(.isButton)
    }

    private var callMood: AvatarMood {
        switch engine.phase {
        case .connecting, .reconnecting:
            return .thinking
        case .live:
            if engine.task?.status == .confirm { return .waitingConfirmation }
            return engine.talkState == .botSpeaking
                ? .executing(toolName: nil) : .idle
        case .ended:
            return engine.errorCode == nil ? .done : .error
        }
    }

    // MARK: - Captions

    private var visibleCaptions: [CallCaption] {
        captionsExpanded
            ? engine.captions
            : Array(engine.captions.suffix(2))
    }

    private var captions: some View {
        VStack(spacing: Theme.spacingS) {
            if visibleCaptions.isEmpty {
                Text(engine.phase == .live ? "字幕会显示在这里" : " ")
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            ForEach(visibleCaptions) { caption in
                captionRow(
                    caption,
                    isLatest: caption.id == visibleCaptions.last?.id)
                    .transition(
                        .opacity.combined(with: .move(edge: .bottom)))
            }
            if engine.captions.count > 2 {
                Button(captionsExpanded ? "收起字幕" : "展开字幕") {
                    setCaptionsExpanded(!captionsExpanded)
                }
                .font(Typography.caption)
                .frame(minHeight: Theme.minTouchTarget)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(Theme.spacingL)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(.ultraThinMaterial))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
        .contentShape(Rectangle())
        // Swipe up to expand, down to collapse (the button above
        // stays for discoverability and VoiceOver).
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard engine.captions.count > 2 else { return }
                    if value.translation.height < -24 {
                        setCaptionsExpanded(true)
                    } else if value.translation.height > 24 {
                        setCaptionsExpanded(false)
                    }
                }
        )
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: visibleCaptions.map(\.id)
        )
    }

    private func setCaptionsExpanded(_ expanded: Bool) {
        guard expanded != captionsExpanded else { return }
        Haptics.selection()
        withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
            captionsExpanded = expanded
        }
        var prefs = CallSettings.loadPrefs()
        prefs.captionsExpanded = captionsExpanded
        CallSettings.savePrefs(prefs)
    }

    /// Caption row: the newest line reads at full ink, earlier lines
    /// fall back to tertiary so the eye lands on what is being said
    /// right now.
    @ViewBuilder
    private func captionRow(_ caption: CallCaption, isLatest: Bool) -> some View {
        let speaker = Text(caption.isUser ? "我" : agent.name)
            .font(Typography.caption.weight(.bold))
            .foregroundStyle(caption.isUser ? Theme.textPrimary : Theme.textTertiary)
        let line = Text(caption.text)
            .font(Typography.body)
            .foregroundStyle(isLatest ? Theme.textPrimary : Theme.textTertiary)
        if dynamicTypeSize.isAccessibilitySize {
            // Stacked so neither the name nor the line truncates.
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                speaker
                line.frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            HStack(alignment: .top, spacing: Theme.spacingS) {
                speaker.frame(width: 52, alignment: .trailing)
                line.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Task card

    private func taskCard(_ task: CallTaskView) -> some View {
        VStack(alignment: .leading, spacing: Theme.spacingS) {
            HStack(spacing: Theme.spacingS) {
                Image(systemName: taskIcon(task.status))
                    .font(Typography.symbol(Typography.secondary))
                    .foregroundStyle(taskColor(task.status))
                    .contentTransition(.symbolEffect(.replace))
                Text(task.title)
                    .font(Typography.body.weight(.bold))
                    .lineLimit(1)
                Spacer()
                Text(taskStatusText(task.status))
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            if task.status == .running, !task.step.isEmpty {
                Text("正在：" + task.step)
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
            }
            if !task.summary.isEmpty {
                Text(task.summary)
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(4)
            }
            if task.isActive {
                HStack(spacing: Theme.spacingM) {
                    if task.status == .confirm {
                        Button("同意") {
                            Haptics.success()
                            engine.confirmTaskOnScreen(approve: true)
                        }
                        .buttonStyle(.primaryAction)
                        .frame(maxWidth: 120, minHeight: Theme.minTouchTarget)
                        Button("拒绝") {
                            Haptics.warning()
                            engine.confirmTaskOnScreen(approve: false)
                        }
                        .buttonStyle(.secondaryAction)
                        .frame(maxWidth: 120, minHeight: Theme.minTouchTarget)
                    }
                    Spacer()
                    Button("取消任务", role: .destructive) {
                        Haptics.warning()
                        engine.cancelTaskOnScreen()
                    }
                    .font(Typography.caption)
                    .frame(minHeight: Theme.minTouchTarget)
                }
                .transition(.opacity)
            }
        }
        .padding(Theme.spacingL)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(.ultraThinMaterial))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
        .animation(
            Theme.standard(reduceMotion: reduceMotion), value: task.status)
    }

    private func taskIcon(_ status: CallTaskStatus) -> String {
        switch status {
        case .running: return "gearshape.2"
        case .confirm: return "questionmark.circle"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .cancelled: return "xmark.circle"
        }
    }

    private func taskColor(_ status: CallTaskStatus) -> Color {
        switch status {
        case .running: return Theme.accent
        case .confirm: return Theme.warning
        case .done: return Theme.success
        case .failed: return Theme.destructive
        case .cancelled: return .secondary
        }
    }

    private func taskStatusText(_ status: CallTaskStatus) -> String {
        switch status {
        case .running: return "办理中"
        case .confirm: return "待确认"
        case .done: return "已办完"
        case .failed: return "没办成"
        case .cancelled: return "已取消"
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: Theme.spacingL) {
            HStack(spacing: Theme.spacingXL) {
                controlButton(
                    title: engine.muted ? "取消静音" : "静音",
                    systemImage: engine.muted
                        ? "mic.slash.fill" : "mic.fill",
                    isOn: engine.muted
                ) {
                    Haptics.selection()
                    engine.setMuted(!engine.muted)
                }
                controlButton(
                    title: engine.speakerOn ? "扬声器" : "听筒",
                    systemImage: engine.speakerOn
                        ? "speaker.wave.2.fill" : "speaker.slash.fill",
                    isOn: engine.speakerOn
                ) {
                    Haptics.selection()
                    engine.setSpeaker(!engine.speakerOn)
                }
                controlButton(
                    title: "音色",
                    systemImage: "person.wave.2.fill",
                    isOn: false
                ) {
                    Haptics.selection()
                    showingVoices = true
                }
            }
            Button {
                Haptics.medium()
                engine.hangup()
                dismiss()
            } label: {
                Image(systemName: "phone.down.fill")
                    .font(Typography.symbol(Typography.title))
                    .foregroundStyle(Theme.textInverse)
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(Theme.destructive))
                    .floatingShadow()
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(engine.phase == .ended ? "关闭" : "挂断")
        }
        .padding(.bottom, Theme.spacingM)
    }

    private func controlButton(
        title: String,
        systemImage: String,
        isOn: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: Theme.spacingS) {
                Image(systemName: systemImage)
                    .font(Typography.symbol(Typography.title))
                    .foregroundStyle(isOn ? Theme.textInverse : Theme.textPrimary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 56, height: 56)
                    .background {
                        if isOn {
                            Circle().fill(Theme.accent)
                        } else {
                            // Same glass as the chat header buttons —
                            // one material vocabulary across the app.
                            ZStack {
                                Circle().fill(.ultraThinMaterial)
                                Circle().strokeBorder(
                                    Theme.borderStrong, lineWidth: 1)
                            }
                        }
                    }
                Text(title)
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            .frame(minWidth: Theme.minTouchTarget)
            .contentShape(Rectangle())
            .animation(
                Theme.quick(reduceMotion: reduceMotion), value: isOn)
            .animation(
                Theme.quick(reduceMotion: reduceMotion),
                value: systemImage
            )
        }
        .buttonStyle(.pressable)
        .disabled(engine.phase == .ended)
        .opacity(engine.phase == .ended ? Theme.disabledOpacity : 1)
        .animation(
            Theme.quick(reduceMotion: reduceMotion), value: engine.phase)
    }

    private var voicePicker: some View {
        NavigationStack {
            List(CallVoices.all) { voice in
                Button {
                    Haptics.selection()
                    showingVoices = false
                    engine.switchVoice(voice.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: Theme.spacingXS) {
                            Text(voice.name)
                                .foregroundStyle(.primary)
                            Text(voice.detail)
                                .font(Typography.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        if voice.id == engine.voiceId {
                            Image(systemName: "checkmark")
                                .font(Typography.symbol(Typography.body))
                                .foregroundStyle(Theme.accent)
                                .transition(
                                    .scale.combined(with: .opacity))
                        }
                    }
                    .frame(minHeight: Theme.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
            }
            .animation(
                Theme.quick(reduceMotion: reduceMotion),
                value: engine.voiceId
            )
            .navigationTitle("选择音色")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showingVoices = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
