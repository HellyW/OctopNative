import SwiftUI
import UIKit

/// 「设置 → 语音通话」: the user's own DashScope key (Keychain,
/// shown only as a tail hint), endpoint/model, voices and call
/// preferences. Calls connect to DashScope directly and bill to
/// the user's own account.
struct VoiceCallSettingsView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var prefs = CallSettings.loadPrefs()
    @State private var endpoint = CallSettings.loadEndpoint()
    @State private var keyInput = ""
    @State private var keyHint: String?
    @State private var urlInput = ""
    @State private var modelInput = ""
    @State private var agents: [AgentSummary] = []
    @State private var testingKey = false
    @State private var message: String?

    var body: some View {
        Form {
            keySection
            preferenceSection
            voiceSection
            if !agents.isEmpty {
                agentVoiceSection
            }
            endpointSection
        }
        .navigationTitle("语音通话")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .task {
            refreshKeyHint()
            urlInput = endpoint.isDefault ? "" : endpoint.url
            modelInput = endpoint.isDefault ? "" : endpoint.model
            await loadAgents()
        }
        .alert(
            "语音通话",
            isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } })
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    // MARK: - Key

    private var keySection: some View {
        Section {
            if let keyHint {
                LabeledContent("DashScope Key", value: keyHint)
            }
            SecureField(
                keyHint == nil ? "粘贴 DashScope API Key" : "粘贴新 Key 替换",
                text: $keyInput
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .frame(minHeight: Theme.minTouchTarget)
            HStack(spacing: Theme.spacingM) {
                Button("保存 Key") {
                    Haptics.light()
                    saveKey()
                }
                .buttonStyle(.pressable)
                .frame(minHeight: Theme.minTouchTarget)
                .disabled(keyInput.isEmpty)
                Spacer()
                if testingKey {
                    ProgressView()
                        .controlSize(.small)
                        .transition(.opacity)
                }
                Button("测试连接") {
                    Haptics.light()
                    Task { await testKey() }
                }
                .buttonStyle(.pressable)
                .frame(minHeight: Theme.minTouchTarget)
                .disabled(keyHint == nil && keyInput.isEmpty || testingKey)
            }
            if keyHint != nil {
                Button("删除 Key", role: .destructive) {
                    Haptics.warning()
                    ParticleShatter.burst(
                        text: "API Key",
                        frame: CGRect(
                            x: UIScreen.main.bounds.midX,
                            y: UIScreen.main.bounds.midY,
                            width: 1, height: 1
                        ),
                        tint: Theme.destructive
                    )
                    CallSettings.deleteAPIKey()
                    keyInput = ""
                    refreshKeyHint()
                }
            }
            Link(
                "去阿里云百炼控制台创建 Key",
                destination: URL(string: CallSettings.keyConsoleURL)!
            )
            .frame(minHeight: Theme.minTouchTarget)
        } header: {
            Text("通义实时语音")
        } footer: {
            Text("语音通话由手机直连通义千问实时模型，用你自己的 DashScope Key 计费，不经过 Octop 服务器。Key 只存本机钥匙串。")
        }
    }

    private func refreshKeyHint() {
        keyHint = CallSettings.apiKey.map { CallSettings.keyHint($0) }
    }

    private func saveKey() {
        if CallSettings.saveAPIKey(keyInput) {
            keyInput = ""
            refreshKeyHint()
            Haptics.success()
            message = "Key 已保存到钥匙串。"
        } else {
            Haptics.error()
            message = "这个 Key 看起来不对：不能为空、不能带空格，确认粘贴完整。"
        }
    }

    private func testKey() async {
        let candidate = keyInput.isEmpty
            ? CallSettings.apiKey
            : CallSettings.cleanKey(keyInput)
        guard let candidate else {
            message = "先填一个有效的 Key。"
            return
        }
        withAnimation(Theme.quick(reduceMotion: reduceMotion)) {
            testingKey = true
        }
        let result = await testRealtimeKey(
            endpoint: endpoint, apiKey: candidate)
        withAnimation(Theme.quick(reduceMotion: reduceMotion)) {
            testingKey = false
        }
        if result == nil { Haptics.success() } else { Haptics.error() }
        message = result?.message ?? "连接成功，Key 可以用。"
    }

    // MARK: - Preferences

    private var preferenceSection: some View {
        Section("通话偏好") {
            Toggle("接通先打招呼", isOn: binding(\.greeting)).tint(Theme.switchOn)
            Toggle("默认扬声器", isOn: binding(\.speaker)).tint(Theme.switchOn)
            Toggle(
                "省钱模式（文字回复，本机朗读）",
                isOn: Binding(
                    get: { prefs.costMode == .saver },
                    set: {
                        Haptics.selection()
                        prefs.costMode = $0 ? .saver : .quality
                        save()
                    }
                )
            )
            Picker("拾音灵敏度", selection: Binding(
                get: { prefs.sensitivity },
                set: {
                    Haptics.selection()
                    prefs.sensitivity = $0
                    save()
                }
            )) {
                ForEach(CallSensitivity.allCases, id: \.self) { level in
                    Text(level.label).tag(level)
                }
            }
        }
    }

    private func binding(
        _ keyPath: WritableKeyPath<CallPrefs, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { prefs[keyPath: keyPath] },
            set: {
                Haptics.selection()
                prefs[keyPath: keyPath] = $0
                save()
            }
        )
    }

    private func save() {
        CallSettings.savePrefs(prefs)
    }

    // MARK: - Voices

    private var voiceSection: some View {
        Section("默认音色") {
            ForEach(CallVoices.all) { voice in
                Button {
                    Haptics.selection()
                    withAnimation(Theme.quick(reduceMotion: reduceMotion)) {
                        prefs.voice = voice.id
                    }
                    save()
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
                        if voice.id == prefs.voice {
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
        }
    }

    private var agentVoiceSection: some View {
        Section {
            ForEach(agents) { agent in
                Picker(agent.name, selection: Binding(
                    get: { prefs.agentVoices[agent.agentId] ?? "" },
                    set: { value in
                        Haptics.selection()
                        if value.isEmpty {
                            prefs.agentVoices.removeValue(
                                forKey: agent.agentId)
                        } else {
                            prefs.agentVoices[agent.agentId] =
                                CallVoices.knownID(value)
                        }
                        save()
                    }
                )) {
                    Text("跟随默认").tag("")
                    ForEach(CallVoices.all) { voice in
                        Text(voice.name).tag(voice.id)
                    }
                }
            }
        } header: {
            Text("专家专属音色")
        } footer: {
            Text("通话中切换音色会自动记为该专家的专属音色。")
        }
    }

    private func loadAgents() async {
        guard let api = session.api else { return }
        let loaded: [AgentSummary]? = try? await api.send(
            method: "GET", path: "/api/agents",
            query: [URLQueryItem(name: "scope", value: "mine")])
        agents = loaded ?? []
    }

    // MARK: - Endpoint

    private var endpointSection: some View {
        Section {
            TextField(
                "端点（留空用默认）", text: $urlInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .frame(minHeight: Theme.minTouchTarget)
            TextField(
                "模型（留空用默认）", text: $modelInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(minHeight: Theme.minTouchTarget)
            Button("保存端点") {
                Haptics.light()
                saveEndpoint()
            }
            .buttonStyle(.pressable)
            .frame(minHeight: Theme.minTouchTarget)
        } header: {
            Text("高级")
        } footer: {
            Text("默认端点 \(CallSettings.defaultURL)，默认模型 \(CallSettings.defaultModel)。")
        }
    }

    private func saveEndpoint() {
        guard let url = CallSettings.cleanURL(urlInput),
              let model = CallSettings.cleanModel(modelInput)
        else {
            Haptics.error()
            message = "端点或模型格式不对：端点需是 wss:// 地址。"
            return
        }
        Haptics.success()
        endpoint = CallEndpoint(url: url, model: model)
        CallSettings.saveEndpoint(endpoint)
        urlInput = endpoint.isDefault ? "" : endpoint.url
        modelInput = endpoint.isDefault ? "" : endpoint.model
        message = "端点已保存。"
    }
}
