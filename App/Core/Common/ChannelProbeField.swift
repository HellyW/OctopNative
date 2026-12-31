import SwiftUI

/// 通道地址输入行（登录页 serverStep 与设置页共用）：地址框 + 行内
/// 「测试」按钮 + 探测结果行。测试回调由页面提供（登录页走
/// session.probeChannel，设置页同）。
struct ChannelProbeField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let probe: ChannelProbeResult?
    let isTesting: Bool
    let onTest: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacingXS) {
            Text(title)
                .font(Typography.caption.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: Theme.spacingS) {
                TextField(placeholder, text: $text)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, Theme.spacingM)
                    .frame(minHeight: Theme.minTouchTarget)
                    .background(
                        Theme.fill,
                        in: RoundedRectangle(
                            cornerRadius: Theme.radiusField,
                            style: .continuous)
                    )
                Button {
                    Haptics.light()
                    onTest()
                } label: {
                    Group {
                        if isTesting {
                            ProgressView()
                        } else {
                            Text("测试")
                                .font(Typography.caption.weight(.medium))
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    .frame(minHeight: Theme.minTouchTarget)
                }
                .buttonStyle(.plain)
                .disabled(isTesting || text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let probe {
                ChannelProbeResultLine(result: probe)
                    .transition(.opacity)
            }
        }
    }
}

/// 探测结果行：通（含延迟）/ 可达但未初始化 / 失败文案。
struct ChannelProbeResultLine: View {
    let result: ChannelProbeResult

    var body: some View {
        line
            .font(Typography.caption.weight(.medium))
            .foregroundStyle(color)
    }

    private var line: some View {
        let text: String
        let icon: String
        if result.ok, result.setupRequired {
            text = "可达，但服务器尚未初始化"
            icon = "exclamationmark.triangle.fill"
        } else if result.ok {
            let latency = result.latencyMS.map { " · \($0)ms" } ?? ""
            text = "可达\(latency)"
            icon = "checkmark.circle.fill"
        } else {
            text = result.errorText ?? "无法连接"
            icon = "xmark.circle.fill"
        }
        return Label(text, systemImage: icon)
    }

    private var color: Color {
        if result.ok, result.setupRequired { return Theme.warning }
        if result.ok { return Theme.success }
        return Theme.destructive
    }
}
