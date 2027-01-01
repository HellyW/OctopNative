import SwiftUI

/// 「连接应用」capability probe. Detection only — no device tool
/// is implemented or executed in this version. The probe registers
/// one harmless confirmation-gated tool while this page is open
/// and watches for a `device_tool_call`: receiving one proves the
/// server supports device presence (supported, normal entry);
/// silence is inconclusive, so the feature stays greyed with
/// upgrade guidance and a re-probe path, never hidden.
struct ConnectAppsProbeView: View {
    @ObservedObject private var capabilities: CapabilityStore
    @ObservedObject private var socket: SessionSocket

    init(capabilities: CapabilityStore, socket: SessionSocket) {
        _capabilities = ObservedObject(wrappedValue: capabilities)
        _socket = ObservedObject(wrappedValue: socket)
    }
    private var state: CapabilityState { capabilities.state(of: .connectApps) }
    private var presence: DeviceProbeLogic.Presence {
        DeviceProbeLogic.presence(
            registered: socket.probeRegistered,
            callReceived: socket.presenceCallReceived
        )
    }

    var body: some View {
        List {
            Section {
                statusRow
            } footer: {
                Text(footerText)
            }

            Section("探测状态") {
                LabeledContent("会话连接") {
                    Text(socket.isConnected ? "已连接" : "未连接")
                        .foregroundStyle(Theme.textSecondary)
                }
                LabeledContent("探针注册") {
                    Text(socket.probeRegistered ? "已发送" : "未发送")
                        .foregroundStyle(Theme.textSecondary)
                }
                LabeledContent("收到 device_tool_call") {
                    Text(socket.presenceCallReceived ? "是" : "否")
                        .foregroundStyle(Theme.textSecondary)
                }
                if let name = socket.lastProbeCallName {
                    LabeledContent("最近调用", value: name)
                }
            }

            Section {
                Button {
                    Haptics.selection()
                    reprobe()
                } label: {
                    Label("重新探测", systemImage: "arrow.clockwise")
                        .frame(minHeight: Theme.minTouchTarget)
                }
            } footer: {
                Text("探针只在本页打开期间注册，离开即注销；不申请任何系统权限，收到的调用一律安全拒绝、绝不执行。")
            }

            Section("如何验证") {
                Text("保持本页打开，去任意专家对话里让它「读一下我手机的剪贴板」。若服务端支持连接应用，专家会发起调用，本页随即显示已证实支持；若专家说没有这个能力，大概率是官方版服务端（无 device presence），需要升级服务端，或另行决定走本地协议方案。")
                    .font(Typography.secondary)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .navigationTitle("连接应用")
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            if state != .supported {
                capabilities.beginProbing(.connectApps)
            }
            socket.startDeviceProbe()
        }
        .onDisappear {
            socket.stopDeviceProbe()
            if capabilities.state(of: .connectApps) == .probing {
                // Inconclusive is not unsupported: back to unknown.
                capabilities.mark(.connectApps, .unknown)
            }
        }
    }

    private var statusRow: some View {
        HStack(spacing: Theme.spacingM) {
            SettingsIconTile(
                systemImage: "apps.iphone",
                isMuted: state != .supported
            )
            VStack(alignment: .leading, spacing: Theme.spacingXS) {
                Text("连接应用")
                    .font(Typography.body)
                    .foregroundStyle(
                        state.isGreyed
                            ? Theme.textSecondary : Theme.textPrimary)
                Text(statusCaption)
                    .font(Typography.secondary)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            if state == .probing {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.vertical, Theme.spacingXS)
        .opacity(state.isGreyed ? 0.75 : 1.0)
    }

    private var statusCaption: String {
        switch state {
        case .supported:
            return "服务端已证实支持 device presence，可走服务端通道"
        case .probing:
            return "正在检测服务端支持情况…"
        case .unknown:
            return "尚未证实当前服务端是否支持"
        case .unsupported:
            return "当前服务端版本不支持此功能，请升级服务端后重试"
        }
    }

    private var footerText: String {
        switch presence {
        case .confirmed:
            return "已收到 device_tool_call，服务端支持连接应用。工具实现将在后续版本开放。"
        case .awaitingCall:
            return "探针已注册、尚未收到调用。未收到不等于绝对不支持——需要专家实际发起一次调用才能证实（见下方验证方法）。在证实之前，连接应用保持置灰。"
        case .notProbing:
            return "探针未注册。点「重新探测」或保持本页打开等待连接恢复。"
        }
    }

    private func reprobe() {
        capabilities.reset(.connectApps)
        capabilities.beginProbing(.connectApps)
        socket.stopDeviceProbe()
        socket.startDeviceProbe()
    }
}
