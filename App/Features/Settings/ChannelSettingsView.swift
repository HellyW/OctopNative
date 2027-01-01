import SwiftUI

/// 「服务器通道」设置页（F4/F5/F11/F18）：双地址编辑、选路模式、
/// 通道状态行、立即探测、锁定通道不可用一键切回自动。
/// 保存 = 校验 → 明文提示（F6）→ applyProfileEdit（探测+自动切换）。
struct ChannelSettingsView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var intranetText = ""
    @State private var extranetText = ""
    @State private var mode: ChannelMode = .auto
    @State private var probes: [ChannelKind: ChannelProbeResult] = [:]
    @State private var probingKinds: Set<ChannelKind> = []
    @State private var errorMessage: String?
    @State private var showPlaintextWarning = false
    @State private var plaintextAcknowledged = false
    @State private var isSaving = false
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                ChannelProbeField(
                    title: "内网地址",
                    placeholder: "例如 192.168.5.15:18088",
                    text: $intranetText,
                    probe: probes[.intranet],
                    isTesting: probingKinds.contains(.intranet),
                    onTest: { Task { await testChannel(.intranet) } })
                    .onChange(of: intranetText) { _, _ in probes[.intranet] = nil }
                ChannelProbeField(
                    title: "外网地址",
                    placeholder: "例如 octop.example.com",
                    text: $extranetText,
                    probe: probes[.extranet],
                    isTesting: probingKinds.contains(.extranet),
                    onTest: { Task { await testChannel(.extranet) } })
                    .onChange(of: extranetText) { _, _ in probes[.extranet] = nil }
            } footer: {
                Text("内网、外网是同一实例的两个入口，登录一次即可；至少保留一个地址。")
            }

            Section("选路") {
                Picker("模式", selection: $mode) {
                    ForEach(ChannelMode.allCases, id: \.self) { item in
                        Text(item.label).tag(item)
                    }
                }
                LabeledContent("当前通道", value: session.currentChannel?.label ?? "—")
            }

            Section("通道状态") {
                statusRow(.intranet)
                statusRow(.extranet)
                Button {
                    Task { await probeAll() }
                } label: {
                    HStack {
                        Spacer()
                        if !probingKinds.isEmpty {
                            ProgressView()
                        } else {
                            Text("立即探测")
                        }
                        Spacer()
                    }
                    .frame(minHeight: Theme.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .disabled(!probingKinds.isEmpty)
            }

            Section {
                Toggle("自动切换提示", isOn: $session.showChannelNotice)
                    .tint(Theme.switchOn)
            } footer: {
                Text("通道自动切换时在顶部短暂显示提示。")
            }

            if lockedUnavailable {
                Section {
                    Button {
                        Haptics.light()
                        mode = .auto
                    } label: {
                        HStack {
                            Spacer()
                            Text("切回自动选路")
                            Spacer()
                        }
                        .frame(minHeight: Theme.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                } footer: {
                    Text("锁定的通道当前不可达，切回自动选路可在外网可用时恢复连接。")
                }
            }

            Section {
                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        Spacer()
                        Group {
                            if isSaving {
                                ProgressView()
                                    .transition(.opacity)
                            } else {
                                Text("保存")
                                    .transition(.opacity)
                            }
                        }
                        Spacer()
                    }
                    .frame(minHeight: Theme.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.primaryAction)
                .disabled(isSaving)
                .animation(
                    Theme.standard(reduceMotion: reduceMotion),
                    value: isSaving)
            }
        }
        .navigationTitle("服务器通道")
        .toolbar(.hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .errorAlert($errorMessage)
        .onAppear(perform: load)
        .task { await probeAll() }
        .confirmationDialog(
            "外网通道使用明文 http，地址与数据可能被中途截获。仍要保存吗？",
            isPresented: $showPlaintextWarning,
            titleVisibility: .visible
        ) {
            Button("仍要保存") {
                plaintextAcknowledged = true
                Task { await save() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - Rows

    private func statusRow(_ kind: ChannelKind) -> some View {
        HStack(spacing: Theme.spacingM) {
            Text(kind.label)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            if probingKinds.contains(kind) {
                ProgressView().controlSize(.small)
            } else if let result = probes[kind] {
                ChannelProbeResultLine(result: result)
            } else {
                Text("未探测")
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .frame(minHeight: Theme.minTouchTarget)
    }

    private var lockedUnavailable: Bool {
        guard let locked = mode.lockedKind else { return false }
        guard let result = probes[locked] else { return false }
        return !result.ok
    }

    // MARK: - Actions

    private func load() {
        guard !loaded, let profile = session.profile else { return }
        loaded = true
        intranetText = profile.intranetURL ?? ""
        extranetText = profile.extranetURL ?? ""
        mode = profile.mode
    }

    private func testChannel(_ kind: ChannelKind) async {
        let urlString = kind == .intranet ? intranetText : extranetText
        guard !probingKinds.contains(kind),
              !urlString.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        probingKinds.insert(kind)
        defer { probingKinds.remove(kind) }
        let result = await session.probeChannel(urlString, kind: kind)
        probes[kind] = result
    }

    private func probeAll() async {
        await withTaskGroup(of: Void.self) { group in
            for kind in ChannelKind.allCases {
                group.addTask { await testChannel(kind) }
            }
        }
    }

    private func save() async {
        guard !isSaving else { return }
        errorMessage = nil
        let trimmedIntranet = intranetText.trimmingCharacters(in: .whitespaces)
        let trimmedExtranet = extranetText.trimmingCharacters(in: .whitespaces)
        guard !trimmedIntranet.isEmpty || !trimmedExtranet.isEmpty else {
            errorMessage = "内网、外网地址至少保留一个"
            return
        }
        var normalizedIntranet: String?
        var normalizedExtranet: String?
        if !trimmedIntranet.isEmpty {
            guard let url = APIClient.normalizeBaseURL(trimmedIntranet) else {
                errorMessage = "内网地址无效"
                return
            }
            normalizedIntranet = url.absoluteString
        }
        if !trimmedExtranet.isEmpty {
            guard let url = APIClient.normalizeBaseURL(trimmedExtranet) else {
                errorMessage = "外网地址无效"
                return
            }
            normalizedExtranet = url.absoluteString
        }
        if let locked = mode.lockedKind {
            let lockedEmpty = locked == .intranet
                ? (normalizedIntranet == nil)
                : (normalizedExtranet == nil)
            if lockedEmpty {
                errorMessage = "「\(mode.label)」需要保留对应通道的地址"
                return
            }
        }
        if !plaintextAcknowledged, let extranet = normalizedExtranet,
           ServerProfileLogic.needsPlaintextWarning(kind: .extranet, urlString: extranet) {
            showPlaintextWarning = true
            return
        }
        var draft = ServerProfile(
            id: session.profile?.id ?? UUID(),
            name: session.profile?.name ?? "服务器",
            intranetURL: normalizedIntranet,
            extranetURL: normalizedExtranet)
        draft.mode = mode
        isSaving = true
        defer { isSaving = false }
        session.applyProfileEdit(draft)
        Haptics.success()
        // 保存后停留本页：本页观察的是本地 probes（不订阅 monitor），
        // 主动重探一遍刷新通道状态行。
        await probeAll()
    }
}
