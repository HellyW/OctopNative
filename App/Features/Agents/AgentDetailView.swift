import SwiftUI

/// Expert detail: status, start/stop/reload, tool toggles.
/// The expert itself follows official Octop logic — this page only
/// surfaces what the server exposes.
struct AgentDetailView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State var agent: AgentSummary
    var onUpdate: ((AgentSummary) -> Void)?

    init(agent: AgentSummary, onUpdate: ((AgentSummary) -> Void)? = nil) {
        _agent = State(initialValue: agent)
        self.onUpdate = onUpdate
        _editingName = State(initialValue: agent.name)
        _editingDescription = State(initialValue: agent.description ?? "")
        _editingWelcome = State(initialValue: agent.welcomeMessage ?? "")
    }

    @State private var status: AgentStatus?
    @State private var toolSettings: ToolSettings?
    @State private var isLoading = false
    @State private var busyAction: String?
    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var toast: ToastMessage?

    @State private var editingName: String
    @State private var editingDescription: String
    @State private var editingWelcome: String
    @State private var isEditing = false

    var body: some View {
        List {
            Section {
                HStack(spacing: Theme.spacingM) {
                    AvatarView(
                        name: agent.name,
                        id: agent.agentId,
                        imageURL: agent.iconURL.flatMap {
                            session.api?.absoluteURL(
                                serverRelativePath: $0)
                        },
                        octopusID: OctopusAvatarCatalog.assignedID(
                            forExpertID: agent.agentId),
                        size: 52
                    )
                    VStack(alignment: .leading, spacing: Theme.spacingXS) {
                        Text(agent.name).font(Typography.heading)
                        if let description = agent.description, !description.isEmpty {
                            Text(description)
                                .font(Typography.secondary)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                .padding(.vertical, Theme.spacingXS)
                if let kind = agent.kind {
                    LabeledContent("类型", value: kindText(kind))
                }
                if let defaultModel = agent.defaultModel, !defaultModel.isEmpty {
                    LabeledContent("默认模型", value: defaultModel)
                }
                if agent.isShared {
                    LabeledContent("共享", value: agent.ownerUsername ?? "是")
                }
                if agent.bridge {
                    LabeledContent("来源", value: "云协作")
                }
                if isEditing {
                    HStack {
                        Spacer()
                        Button("完成") { isEditing = false }
                            .font(Typography.caption.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                        Spacer()
                    }
                } else {
                    Button("编辑信息") { isEditing = true }
                        .font(Typography.caption.weight(.medium))
                        .foregroundStyle(Theme.accent)
                        .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget)
                }
            }

            if isEditing {
                Section("编辑信息") {
                    TextField("姓名", text: $editingName)
                        .font(Typography.body)
                        .foregroundStyle(Theme.textPrimary)
                        .disableAutocorrection(true)
                    TextField("描述", text: $editingDescription)
                        .font(Typography.body)
                        .foregroundStyle(Theme.textPrimary)
                        .disableAutocorrection(true)
                    TextField("欢迎语", text: $editingWelcome)
                        .font(Typography.body)
                        .foregroundStyle(Theme.textPrimary)
                        .disableAutocorrection(true)
                    Button {
                        Task { await saveExpertInfo() }
                    } label: {
                        Text("保存")
                            .font(Typography.heading)
                            .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget)
                    }
                    .buttonStyle(.primaryAction)
                }
            }

            Section("状态") {
                if isLoading && status == nil {
                    HStack(spacing: Theme.spacingS) {
                        ProgressView().controlSize(.small)
                        Text("加载状态…").foregroundStyle(Theme.textSecondary)
                    }
                } else if let status {
                    LabeledContent("运行状态", value: status.stateText)
                    if let lastError = status.lastError, !lastError.isEmpty {
                        Text(lastError)
                            .font(Typography.caption)
                            .foregroundStyle(Theme.destructive)
                    }
                    if !status.channelNames.isEmpty {
                        LabeledContent(
                            "渠道",
                            value: status.channelNames.joined(separator: "、")
                        )
                    }
                    LabeledContent("定时任务", value: "\(status.cronJobCount) 个")
                } else {
                    Text("状态不可用")
                        .foregroundStyle(Theme.textSecondary)
                }
                // Accessibility sizes stack the actions so the labels
                // never truncate side by side.
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(spacing: Theme.spacingS) {
                            actionButton("启动", systemImage: "play.fill", action: "start")
                            actionButton("停止", systemImage: "stop.fill", action: "stop")
                            actionButton("重载", systemImage: "arrow.clockwise", action: "reload")
                        }
                    } else {
                        HStack(spacing: Theme.spacingM) {
                            actionButton("启动", systemImage: "play.fill", action: "start")
                            actionButton("停止", systemImage: "stop.fill", action: "stop")
                            actionButton("重载", systemImage: "arrow.clockwise", action: "reload")
                        }
                    }
                }
                .padding(.vertical, Theme.spacingXS)
            }

            Section("工具开关") {
                if let toolSettings {
                    if toolSettings.toggles.isEmpty {
                        Text("服务器没有返回可开关的工具。")
                            .foregroundStyle(Theme.textSecondary)
                    } else {
                        ForEach(toolSettings.toggles) { toggle in
                            Toggle(toggle.name, isOn: toggleBinding(toggle.name))
                                .tint(Theme.switchOn)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button {
                                        setTool(toggle.name, enabled: !toggle.enabled)
                                    } label: {
                                        Label(
                                            toggle.enabled ? "停用" : "启用",
                                            systemImage: toggle.enabled
                                                ? "pause.circle" : "play.circle"
                                        )
                                    }
                                    .tint(toggle.enabled ? Theme.warning : Theme.success)
                                }
                        }
                    }
                } else if isLoading {
                    HStack(spacing: Theme.spacingS) {
                        ProgressView().controlSize(.small)
                        Text("加载工具…").foregroundStyle(Theme.textSecondary)
                    }
                } else {
                    Text("工具设置不可用（旧版服务器可能不支持）。")
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            Section {
                NavigationLink {
                    CronListView(initialAgentId: agent.agentId)
                } label: {
                    Label("定时任务", systemImage: "clock.badge")
                }
                Button {
                    Haptics.light()
                    Task { await markRead() }
                } label: {
                    Label("标记全部已读", systemImage: "envelope.open")
                }
                .frame(minHeight: Theme.minTouchTarget)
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
        .navigationTitle("专家详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: noticeMessage
        )
        .animation(
            Theme.standard(reduceMotion: reduceMotion), value: status)
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: toolSettings?.toggles.map(\.enabled)
        )
        .refreshable { await load() }
        .task { await load() }
        .errorAlert($errorMessage)
        .toast($toast)
    }

    private func kindText(_ kind: String) -> String {
        switch kind {
        case "expert": return "专家"
        case "team": return "团队"
        case "managed": return "托管"
        default: return kind
        }
    }

    private func actionButton(
        _ title: String, systemImage: String, action: String
    ) -> some View {
        Button {
            Haptics.light()
            Task { await perform(action) }
        } label: {
            Group {
                if busyAction == action {
                    ProgressView().controlSize(.small)
                } else {
                    Label(title, systemImage: systemImage)
                }
            }
            .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget)
            .animation(
                Theme.quick(reduceMotion: reduceMotion),
                value: busyAction
            )
        }
        .buttonStyle(.secondaryAction)
        .disabled(busyAction != nil)
    }

    /// Shared by the Toggle row and the swipe action: optimistic
    /// update, then save with revert on failure.
    private func setTool(_ name: String, enabled: Bool) {
        Haptics.selection()
        toggleBinding(name).wrappedValue = enabled
    }

    private func toggleBinding(_ name: String) -> Binding<Bool> {
        Binding(
            get: {
                toolSettings?.toggles.first(where: { $0.name == name })?.enabled ?? false
            },
            set: { newValue in
                guard var settings = toolSettings,
                      let index = settings.toggles.firstIndex(where: { $0.name == name })
                else { return }
                Haptics.selection()
                let oldValue = settings.toggles[index].enabled
                settings.toggles[index].enabled = newValue
                toolSettings = settings
                Task { await saveToolSettings(reverting: name, to: oldValue) }
            }
        )
    }

    private var agentPath: String {
        APIClient.agentPath(agent.agentId)
    }

    private func load() async {
        guard let api = session.api else { return }
        isLoading = true
        defer { isLoading = false }
        status = try? await api.send(method: "GET", path: agentPath + "/status")
        if let data = try? await api.requestData(
            method: "GET", path: agentPath + "/tool-settings"
        ) {
            toolSettings = ToolSettings.decode(from: data)
        } else {
            toolSettings = nil
        }
    }

    private func perform(_ action: String) async {
        guard let api = session.api, busyAction == nil else { return }
        busyAction = action
        defer { busyAction = nil }
        do {
            try await api.sendVoid(method: "POST", path: agentPath + "/" + action)
            Haptics.success()
            noticeMessage = "已发送\(actionText(action))指令。"
            await load()
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func actionText(_ action: String) -> String {
        switch action {
        case "start": return "启动"
        case "stop": return "停止"
        default: return "重载"
        }
    }

    private func saveToolSettings(reverting name: String, to oldValue: Bool) async {
        guard let api = session.api, let settings = toolSettings,
              let bodyData = settings.encodedBody() else {
            return
        }
        do {
            _ = try await api.requestData(
                method: "PUT", path: agentPath + "/tool-settings", bodyData: bodyData
            )
        } catch let error as APIError {
            errorMessage = error.displayMessage
            revert(name: name, to: oldValue)
        } catch {
            errorMessage = error.localizedDescription
            revert(name: name, to: oldValue)
        }
    }

    private func revert(name: String, to value: Bool) {
        guard var settings = toolSettings,
              let index = settings.toggles.firstIndex(where: { $0.name == name })
        else { return }
        settings.toggles[index].enabled = value
        toolSettings = settings
    }

private func saveExpertInfo() async {
        guard let api = session.api else { return }
        do {
            struct Body: Encodable {
                let name: String
                let description: String?
                let welcome_message: String?
                enum CodingKeys: String, CodingKey {
                    case name
                    case description
                    case welcome_message
                }
            }
            let body = Body(
                name: editingName.trimmingCharacters(in: .whitespacesAndNewlines),
                description: editingDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : editingDescription.trimmingCharacters(in: .whitespacesAndNewlines),
                welcome_message: editingWelcome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : editingWelcome.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            let updated: AgentSummary = try await api.send(method: "PATCH", path: agentPath, body: body)
            agent = updated
            isEditing = false
            Haptics.success()
            toast = .success("专家信息已更新")
            onUpdate?(updated)
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func markRead() async {
        guard let api = session.api else { return }
        do {
            try await api.sendVoid(method: "POST", path: agentPath + "/read")
            session.noteUnreadChanged()
            Haptics.success()
            toast = .success("已标记全部已读")
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
