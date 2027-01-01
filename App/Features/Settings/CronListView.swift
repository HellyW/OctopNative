import SwiftUI

/// Scheduled tasks per expert (`/api/agents/{id}/cron`): list,
/// enable/disable, run now, delete, create. The server sends no
/// next-run time, so schedules are described in words.
struct CronListView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var initialAgentId: String?

    @State private var agents: [AgentSummary] = []
    @State private var selectedAgentId: String?
    @State private var jobs: [CronJob] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var showingCreate = false
    @State private var isUnsupported = false
    /// Global frames of visible rows, for the delete shatter burst.
    @State private var rowFrames: [String: CGRect] = [:]

    var body: some View {
        List {
            Section("专家") {
                if agents.isEmpty {
                    Text(isLoading ? "加载专家…" : "暂无专家")
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Picker("专家", selection: agentBinding) {
                        ForEach(agents) { agent in
                            Text(agent.name).tag(agent.agentId as String?)
                        }
                    }
                }
            }

            Section("定时任务") {
                if isUnsupported {
                    UnsupportedCapabilityView(
                        capability: .cron, state: .unsupported
                    ) {
                        session.capabilities.reset(.cron)
                        Task { await loadJobs() }
                    }
                    .listRowBackground(Color.clear)
                } else if isLoading && jobs.isEmpty {
                    HStack(spacing: Theme.spacingS) {
                        ProgressView().controlSize(.small)
                        Text("加载任务…").foregroundStyle(Theme.textSecondary)
                    }
                } else if jobs.isEmpty {
                    Text("这个专家还没有定时任务。")
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    ForEach(jobs) { job in
                        jobRow(job)
                            .background {
                                GeometryReader { proxy in
                                    Color.clear.onAppear {
                                        rowFrames[job.id] =
                                            proxy.frame(in: .global)
                                    }
                                    .onChange(
                                        of: proxy.frame(in: .global)
                                    ) { _, frame in
                                        rowFrames[job.id] = frame
                                    }
                                }
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                Button {
                                    Haptics.light()
                                    Task { await runNow(job) }
                                } label: {
                                    Label("立即运行", systemImage: "play.fill")
                                }
                                .tint(Theme.accent)
                                Button {
                                    Haptics.selection()
                                    Task { await setEnabled(job, enabled: !job.enabled) }
                                } label: {
                                    Label(
                                        job.enabled ? "停用" : "启用",
                                        systemImage: job.enabled
                                            ? "pause.circle" : "play.circle"
                                    )
                                }
                                .tint(Theme.warning)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Haptics.warning()
                                    Task { await delete(job) }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button {
                                    Haptics.light()
                                    Task { await runNow(job) }
                                } label: {
                                    Label("立即运行", systemImage: "play.fill")
                                }
                                Button {
                                    Haptics.selection()
                                    Task { await setEnabled(job, enabled: !job.enabled) }
                                } label: {
                                    Label(
                                        job.enabled ? "停用" : "启用",
                                        systemImage: job.enabled
                                            ? "pause.circle" : "play.circle"
                                    )
                                }
                                Button(role: .destructive) {
                                    Haptics.warning()
                                    Task { await delete(job) }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                    }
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
            value: jobs.map(\.id)
        )
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: noticeMessage
        )
        .navigationTitle("定时任务")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingCreate = true
                } label: {
                    Image(systemName: "plus")
                        .font(Typography.symbol(Typography.body))
                }
                .disabled(selectedAgentId == nil)
                .accessibilityLabel("新建定时任务")
            }
        }
        .sheet(isPresented: $showingCreate) {
            if let selectedAgentId {
                CronCreateView(agentId: selectedAgentId) {
                    Task { await loadJobs() }
                }
                .environmentObject(session)
            }
        }
        .refreshable { await loadJobs() }
        .task { await loadAgents() }
        .errorAlert($errorMessage)
    }

    private var agentBinding: Binding<String?> {
        Binding(
            get: { selectedAgentId },
            set: { newValue in
                selectedAgentId = newValue
                Task { await loadJobs() }
            }
        )
    }

    private func jobRow(_ job: CronJob) -> some View {
        HStack(spacing: Theme.spacingM) {
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                Text(job.displayName)
                    .lineLimit(1)
                Text(job.triggerText + " · " + taskTypeText(job.taskType))
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
                if let lastRunAt = job.lastRunAt {
                    Text("上次运行 \(ChatTimeFormatter.string(from: lastRunAt))"
                         + (job.lastStatus.map { " · \($0)" } ?? ""))
                        .font(Typography.micro)
                        .foregroundStyle(Theme.textSecondary)
                }
                if let lastError = job.lastError, !lastError.isEmpty {
                    Text(lastError)
                        .font(Typography.micro)
                        .foregroundStyle(Theme.destructive)
                        .lineLimit(2)
                }
            }
            Spacer()
            Button {
                Haptics.light()
                Task { await runNow(job) }
            } label: {
                Image(systemName: "play.circle")
                    .font(Typography.symbol(Typography.body))
                    .foregroundStyle(Theme.accent)
                    .minTouchTarget()
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("立即运行 \(job.displayName)")
            Toggle("", isOn: enabledBinding(job)).tint(Theme.switchOn)
                .labelsHidden()
        }
        .padding(.vertical, Theme.spacingXS)
        .frame(minHeight: Theme.minTouchTarget)
    }

    private func taskTypeText(_ taskType: String?) -> String {
        switch taskType {
        case "agent": return "专家执行"
        case "script": return "脚本"
        default: return "提醒"
        }
    }

    private func enabledBinding(_ job: CronJob) -> Binding<Bool> {
        Binding(
            get: { jobs.first(where: { $0.id == job.id })?.enabled ?? job.enabled },
            set: { newValue in
                Haptics.selection()
                Task { await setEnabled(job, enabled: newValue) }
            }
        )
    }

    private var cronPath: String? {
        guard let selectedAgentId else { return nil }
        return APIClient.agentPath(selectedAgentId) + "/cron"
    }

    private func loadAgents() async {
        guard let api = session.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            agents = try await api.send(
                method: "GET", path: "/api/agents",
                query: [URLQueryItem(name: "scope", value: "mine")]
            )
            if selectedAgentId == nil {
                selectedAgentId = initialAgentId ?? agents.first?.agentId
            }
            await loadJobs()
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadJobs() async {
        guard let api = session.api, let cronPath else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            jobs = try await api.send(method: "GET", path: cronPath)
            isUnsupported = false
            session.capabilities.mark(.cron, .supported)
        } catch let error as APIError {
            jobs = []
            if error.isMissingEndpoint {
                isUnsupported = true
                session.capabilities.mark(.cron, .unsupported)
            } else {
                errorMessage = error.displayMessage
            }
        } catch {
            jobs = []
            errorMessage = error.localizedDescription
        }
    }

    private struct EnabledBody: Encodable {
        var enabled: Bool
    }

    private func setEnabled(_ job: CronJob, enabled: Bool) async {
        guard let api = session.api, let cronPath else { return }
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            // Optimistic; reverted on failure below via reload.
            jobs[index] = CronJob(
                copying: job, enabled: enabled
            )
        }
        do {
            let updated: CronJob = try await api.send(
                method: "PATCH",
                path: cronPath + "/" + APIClient.encodeComponent(job.id),
                body: EnabledBody(enabled: enabled)
            )
            if let index = jobs.firstIndex(where: { $0.id == job.id }) {
                jobs[index] = updated
            }
        } catch let error as APIError {
            errorMessage = error.displayMessage
            await loadJobs()
        } catch {
            errorMessage = error.localizedDescription
            await loadJobs()
        }
    }

    private func runNow(_ job: CronJob) async {
        guard let api = session.api, let cronPath else { return }
        do {
            try await api.sendVoid(
                method: "POST",
                path: cronPath + "/" + APIClient.encodeComponent(job.id) + "/run-now"
            )
            Haptics.success()
            noticeMessage = "已触发「\(job.displayName)」，运行结果会出现在会话里。"
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func delete(_ job: CronJob) async {
        guard let api = session.api, let cronPath else { return }
        do {
            try await api.sendVoid(
                method: "DELETE",
                path: cronPath + "/" + APIClient.encodeComponent(job.id)
            )
            if let frame = rowFrames[job.id] {
                ParticleShatter.burst(
                    text: job.displayName, frame: frame
                )
            }
            withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
                jobs.removeAll { $0.id == job.id }
            }
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

extension CronJob {
    init(copying other: CronJob, enabled: Bool) {
        id = other.id
        name = other.name
        trigger = other.trigger
        prompt = other.prompt
        self.enabled = enabled
        taskType = other.taskType
        lastRunAt = other.lastRunAt
        lastStatus = other.lastStatus
        lastError = other.lastError
    }
}

private struct CronCreateView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var agentId: String
    var onCreated: () -> Void

    @State private var name = ""
    @State private var prompt = ""
    @State private var triggerKind = "cron"
    @State private var cronExpression = "0 9 * * *"
    @State private var intervalMinutes = "60"
    @State private var taskType = "agent"
    @State private var isBusy = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("任务") {
                    TextField("名称（可选）", text: $name)
                        .frame(minHeight: Theme.minTouchTarget)
                    TextField("要专家做什么 / 提醒内容", text: $prompt, axis: .vertical)
                        .lineLimit(2...5)
                    Picker("类型", selection: $taskType) {
                        Text("专家执行").tag("agent")
                        Text("纯提醒").tag("text")
                    }
                }
                Section("排期") {
                    Picker("方式", selection: $triggerKind) {
                        Text("Cron 表达式").tag("cron")
                        Text("间隔").tag("interval")
                    }
                    .pickerStyle(.segmented)
                    if triggerKind == "cron" {
                        TextField("如 0 9 * * *（每天 9 点）", text: $cronExpression)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    } else {
                        HStack {
                            Text("每")
                            TextField("60", text: $intervalMinutes)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.center)
                                .frame(width: 70)
                            Text("分钟")
                        }
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(Typography.caption)
                            .foregroundStyle(Theme.destructive)
                            .transition(.opacity)
                    }
                }
            }
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: errorMessage
            )
            .animation(
                Theme.standard(reduceMotion: reduceMotion),
                value: triggerKind
            )
            .navigationTitle("新建定时任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("创建") {
                        Task { await create() }
                    }
                    .disabled(isBusy || !canCreate)
                }
            }
        }
    }

    private var trigger: String? {
        if triggerKind == "cron" {
            let expression = cronExpression
                .trimmingCharacters(in: .whitespaces)
            return expression.isEmpty ? nil : "cron:" + expression
        }
        guard let minutes = Int(intervalMinutes), minutes > 0 else { return nil }
        return "interval:\(minutes * 60)"
    }

    private var canCreate: Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && trigger != nil
    }

    private struct CreateBody: Encodable {
        var name: String?
        var trigger: String
        var prompt: String
        var enabled: Bool
        var taskType: String
        enum CodingKeys: String, CodingKey {
            case name, trigger, prompt, enabled
            case taskType = "task_type"
        }
    }

    private func create() async {
        guard let api = session.api, let trigger else { return }
        isBusy = true
        defer { isBusy = false }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        do {
            let _: CronJob = try await api.send(
                method: "POST",
                path: APIClient.agentPath(agentId) + "/cron",
                body: CreateBody(
                    name: trimmedName.isEmpty ? nil : trimmedName,
                    trigger: trigger,
                    prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                    enabled: true,
                    taskType: taskType
                )
            )
            Haptics.success()
            onCreated()
            dismiss()
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
