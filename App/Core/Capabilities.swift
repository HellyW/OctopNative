import Foundation
import SwiftUI

/// Server-capability adaptation, Wilson's rule for every version:
/// a capability the server does not support is shown greyed with
/// "upgrade the server" guidance — never hidden, never a raw
/// error. `unsupported` means proven (endpoint 404/405);
/// `unknown` means not yet proven either way, and the copy keeps
/// that distinction. Results persist per server + account, so
/// switching servers re-probes from scratch.
enum Capability: String, CaseIterable {
    case connectApps
    case knowledge
    case cron
    case voice
    case usage
    case modelPicker

    var title: String {
        switch self {
        case .connectApps: return "连接应用"
        case .knowledge: return "知识库"
        case .cron: return "定时任务"
        case .voice: return "语音"
        case .usage: return "用量统计"
        case .modelPicker: return "模型选择"
        }
    }
}

enum CapabilityState: String, Equatable {
    case unknown
    case probing
    case supported
    case unsupported

    /// Greyed presentation applies to proven-unsupported and to
    /// not-yet-proven alike; only the wording differs.
    var isGreyed: Bool {
        self == .unsupported || self == .unknown
    }

    func greyedCaption(capability: Capability) -> String {
        switch self {
        case .unsupported:
            return "当前服务端版本不支持\(capability.title)，请升级服务端后重试"
        case .unknown:
            return "尚未确认当前服务端是否支持\(capability.title)"
        case .probing:
            return "正在检测服务端支持情况…"
        case .supported:
            return ""
        }
    }
}

@MainActor
final class CapabilityStore: ObservableObject {
    @Published private(set) var states: [Capability: CapabilityState] = [:]
    private var scopeKey = ""

    /// Bind to one server + account; persisted states for exactly
    /// that pair load, everything else starts unknown.
    func configure(server: String, username: String) {
        scopeKey = "capability." + server + "." + username + "."
        var loaded: [Capability: CapabilityState] = [:]
        for capability in Capability.allCases {
            if let raw = UserDefaults.standard.string(
                forKey: scopeKey + capability.rawValue),
               let state = CapabilityState(rawValue: raw),
               state != .probing {
                loaded[capability] = state
            }
        }
        states = loaded
    }

    func state(of capability: Capability) -> CapabilityState {
        states[capability] ?? .unknown
    }

    func beginProbing(_ capability: Capability) {
        states[capability] = .probing
    }

    func mark(_ capability: Capability, _ state: CapabilityState) {
        states[capability] = state
        guard !scopeKey.isEmpty, state != .probing else { return }
        UserDefaults.standard.set(
            state.rawValue, forKey: scopeKey + capability.rawValue)
    }

    /// Manual re-probe: forget the persisted verdict.
    func reset(_ capability: Capability) {
        states[capability] = .unknown
        guard !scopeKey.isEmpty else { return }
        UserDefaults.standard.removeObject(
            forKey: scopeKey + capability.rawValue)
    }

    /// Endpoint-missing errors prove unsupported; anything else
    /// leaves the state untouched (a network failure is not proof).
    func note(error: Error, for capability: Capability) {
        if let apiError = error as? APIError, apiError.isMissingEndpoint {
            mark(capability, .unsupported)
        }
    }
}

/// Greyed capability explanation + re-probe, shared by every
/// feature page whose server endpoint may be missing.
struct UnsupportedCapabilityView: View {
    var capability: Capability
    var state: CapabilityState
    var onRetry: (() -> Void)?

    var body: some View {
        VStack(spacing: Theme.spacingM) {
            Image(systemName: "arrow.up.circle")
                .font(Typography.symbol(.largeTitle))
                .foregroundStyle(Theme.textTertiary)
            Text(capability.title)
                .font(Typography.heading)
                .foregroundStyle(Theme.textSecondary)
            Text(state.greyedCaption(capability: capability))
                .font(Typography.secondary)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            if state == .unknown {
                Text("未探测到不等于确定不支持，升级或确认服务端版本后可重新检测。")
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .multilineTextAlignment(.center)
            }
            if let onRetry {
                Button("重新检测", action: onRetry)
                    .buttonStyle(.secondaryAction)
                    .frame(maxWidth: 220)
            }
        }
        .padding(Theme.spacingXXL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
