import SwiftUI

/// Voice configuration (`GET/PUT /api/voice/active`,
/// `GET /api/voice/providers`). Dictation itself is on-device
/// (Speech framework); read-aloud uses the server TTS, borrowing the
/// built-in `edge` preset when the server says `browser`.
struct VoiceSettingsView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var active: ActiveVoice?
    @State private var providers: [VoiceProvider] = []
    @State private var isLoading = false
    @State private var isUnsupported = false
    @State private var errorMessage: String?
    @State private var noticeMessage: String?

    var body: some View {
        List {
            if isUnsupported {
                Section {
                    UnsupportedCapabilityView(
                        capability: .voice, state: .unsupported
                    ) {
                        session.capabilities.reset(.voice)
                        Task { await load() }
                    }
                    .listRowBackground(Color.clear)
                }
            } else if isLoading && active == nil {
                Section {
                    HStack(spacing: Theme.spacingS) {
                        ProgressView().controlSize(.small)
                        Text("加载语音配置…").foregroundStyle(Theme.textSecondary)
                    }
                }
            } else if let active {
                Section("语音识别（输入）") {
                    optionRow(
                        title: "端侧识别（本机）", subtitle: "browser",
                        selected: active.stt == "browser"
                    ) { Task { await setActive(stt: "browser") } }
                    ForEach(providers.filter { $0.supports("stt") && $0.enabled }) { provider in
                        optionRow(
                            title: provider.name, subtitle: provider.kind,
                            selected: active.stt == provider.name
                                || active.stt == provider.id
                        ) { Task { await setActive(stt: provider.name) } }
                    }
                    Text("聊天输入框的麦克风使用端侧识别，离线可用。")
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Section("语音合成（朗读）") {
                    optionRow(
                        title: "系统借用（edge）", subtitle: "browser",
                        selected: active.tts == "browser"
                    ) { Task { await setActive(tts: "browser") } }
                    ForEach(providers.filter { $0.supports("tts") && $0.enabled }) { provider in
                        optionRow(
                            title: provider.name, subtitle: provider.kind,
                            selected: active.tts == provider.name
                                || active.tts == provider.id
                        ) { Task { await setActive(tts: provider.name) } }
                    }
                    optionRow(
                        title: "关闭朗读", subtitle: "none",
                        selected: active.tts == "none" || active.tts == "disabled"
                    ) { Task { await setActive(tts: "none") } }
                }
            }

            if let noticeMessage {
                Section {
                    Text(noticeMessage)
                        .font(Typography.caption)
                        .foregroundStyle(Theme.success)
                        .transition(.opacity)
                }
            }
        }
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: noticeMessage
        )
        .animation(
            Theme.standard(reduceMotion: reduceMotion), value: active?.stt)
        .animation(
            Theme.standard(reduceMotion: reduceMotion), value: active?.tts)
        .navigationTitle("语音")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .refreshable { await load() }
        .task { await load() }
        .errorAlert($errorMessage)
    }

    private func optionRow(
        title: String, subtitle: String, selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: Theme.spacingXS) {
                    Text(title).foregroundStyle(.primary)
                    Text(subtitle)
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(Typography.symbol(Typography.body))
                        .foregroundStyle(Theme.accent)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(minHeight: Theme.minTouchTarget)
            .contentShape(Rectangle())
            .animation(
                Theme.quick(reduceMotion: reduceMotion), value: selected)
        }
        .buttonStyle(.pressable)
    }

    private struct ActiveVoiceBody: Encodable {
        var stt: String?
        var tts: String?
    }

    private func load() async {
        guard let api = session.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            active = try await api.send(method: "GET", path: "/api/voice/active")
            providers = (try? await api.send(
                method: "GET", path: "/api/voice/providers"
            )) ?? []
            isUnsupported = false
            session.capabilities.mark(.voice, .supported)
        } catch let error as APIError {
            if error.isMissingEndpoint {
                isUnsupported = true
                session.capabilities.mark(.voice, .unsupported)
            } else {
                errorMessage = error.displayMessage
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func setActive(stt: String? = nil, tts: String? = nil) async {
        guard let api = session.api else { return }
        do {
            active = try await api.send(
                method: "PUT", path: "/api/voice/active",
                body: ActiveVoiceBody(stt: stt, tts: tts)
            )
            Haptics.success()
            noticeMessage = "语音配置已保存。"
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
