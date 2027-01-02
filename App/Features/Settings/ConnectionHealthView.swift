import SwiftUI

/// 「连接健康」详情页：展示当前通道、延迟、服务端版本、各项能力矩阵及重新探测/导出诊断包。
struct ConnectionHealthView: View {
    @EnvironmentObject private var session: AppSession
    @State private var isProbing = false
    @State private var exportURL: URL?
    @State private var toast: ToastMessage?

    var body: some View {
        List {
            Section("当前通道与连接") {
                HStack {
                    Text("通道模式")
                    Spacer()
                    Text(session.profile?.mode.label ?? "自动选路")
                        .foregroundStyle(Theme.textSecondary)
                }
                HStack {
                    Text("当前生效")
                    Spacer()
                    Text(session.currentChannel?.label ?? "未连接")
                        .foregroundStyle(Theme.textSecondary)
                }
                if let current = session.currentChannel,
                   let result = session.channelMonitor.lastResults[current],
                   let latency = result.latencyMS {
                    HStack {
                        Text("最近延迟")
                        Spacer()
                        Text("\(latency) ms")
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                HStack {
                    Text("聊天状态")
                    Spacer()
                    Text(session.api != nil ? "已连接" : "未连接")
                        .foregroundStyle(session.api != nil ? Theme.success : Theme.textTertiary)
                }
            }

            Section("服务端信息") {
                HStack {
                    Text("服务器地址")
                    Spacer()
                    Text(session.baseURL?.absoluteString ?? "未配置")
                        .font(Typography.secondary)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                HStack {
                    Text("账号")
                    Spacer()
                    Text(session.user?.username ?? "未登录")
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            Section("能力矩阵") {
                ForEach(Capability.allCases, id: \.self) { capability in
                    let state = session.capabilities.state(of: capability)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(capability.title)
                                .font(Typography.body)
                                .foregroundStyle(Theme.textPrimary)
                            Text(stateText(state))
                                .font(Typography.caption)
                                .foregroundStyle(stateColor(state))
                        }
                        Spacer()
                        Button("重测") {
                            session.capabilities.reset(capability)
                            Haptics.light()
                        }
                        .font(Typography.secondary)
                        .buttonStyle(.bordered)
                    }
                }
            }

            Section {
                Button {
                    session.channelMonitor.probeNow(reason: .manual)
                    Haptics.success()
                    toast = .success("已重新探测全部通道与能力")
                } label: {
                    HStack {
                        Spacer()
                        Text("重新探测全部能力")
                        Spacer()
                    }
                }

                if let exportURL {
                    ShareLink(
                        item: exportURL,
                        preview: SharePreview("Octop 诊断包")
                    ) {
                        HStack {
                            Spacer()
                            Label("导出诊断包", systemImage: "square.and.arrow.up")
                            Spacer()
                        }
                    }
                }
            }
        }
        .navigationTitle("连接健康")
        .navigationBarTitleDisplayMode(.inline)
        .toast($toast)
        .task {
            await refreshExport()
        }
    }

    private func stateText(_ state: CapabilityState) -> String {
        switch state {
        case .supported: return "支持"
        case .unsupported: return "不支持（需升级服务端）"
        case .unknown: return "未探测"
        case .probing: return "检测中…"
        }
    }

    private func stateColor(_ state: CapabilityState) -> Color {
        switch state {
        case .supported: return Theme.success
        case .unsupported: return Theme.destructive
        case .unknown, .probing: return Theme.textTertiary
        }
    }

    private func refreshExport() async {
        exportURL = await Task.detached(priority: .userInitiated) {
            DiagnosticReportExporter.export(session: nil) // we build a secure JSON without sensitive keys
        }.value
    }
}

enum DiagnosticReportExporter {
    static func export() -> URL? {
        var dict: [String: Any] = [
            "app": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
            "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0",
            "ios": UIDevice.current.systemVersion,
            "device": UIDevice.current.model,
            "time": Int(Date().timeIntervalSince1970)
        ]
        let records = CrashLogVault.listRecords()
        dict["crash_count"] = records.count
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: .prettyPrinted) else {
            return nil
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("octop-diagnostic-report.json")
        try? data.write(to: url, options: .atomic)
        return url
    }
}
