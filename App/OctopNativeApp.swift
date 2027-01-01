import AVFAudio
import SwiftUI

@main
struct OctopNativeApp: App {
    @StateObject private var session = AppSession()

    init() {
        CrashLogVault.bootstrap()
        // AVFoundation's default session category (soloAmbient) is
        // non-mixable: the looping avatar clip on the chat page would
        // interrupt other apps' audio the moment it starts. Base
        // category mixes with others; voice features (dictation,
        // TTS, calls) set their own categories explicitly and keep
        // their duck/pause semantics.
        try? AVAudioSession.sharedInstance().setCategory(
            .ambient, options: [.mixWithOthers])
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .tint(Theme.accent)
        }
    }
}

/// Root switch by sign-in state. Signed in = WeChat-style two tabs
/// （会话 / 设置）on the system TabView: iOS 26 renders the Liquid Glass
/// tab bar automatically, iOS 17 gets the classic bar. No custom tab
/// bar, no drawer.
struct RootView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch session.state {
            case .restoring:
                VStack(spacing: Theme.spacingL) {
                    ProgressView()
                    Text("正在恢复会话…")
                        .font(Typography.secondary)
                        .foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            case .signedOut:
                LoginView()
                    .transition(.opacity)
            case .signedIn:
                TabView {
                    ConversationsView()
                        .tabItem {
                            Label(
                                "会话",
                                systemImage: "bubble.left.and.bubble.right.fill")
                        }
                    SettingsView()
                        .tabItem {
                            Label("设置", systemImage: "gearshape.fill")
                        }
                }
                .transition(.opacity)
            }
        }
        .animation(
            Theme.standard(reduceMotion: reduceMotion),
            value: session.state
        )
        .overlay(alignment: .top) {
            ChannelNoticeView(text: session.channelNotice)
                .animation(
                    Theme.standard(reduceMotion: reduceMotion),
                    value: session.channelNotice
                )
        }
        .overlay {
            ParticleShatter.Overlay()
        }
        .onChange(of: scenePhase) { _, phase in
            session.isForeground = phase == .active
        }
    }
}

/// 通道自动切换的顶部轻提示：中性色胶囊，2s 由 AppSession 自动清除
/// （§10.2 开关关闭时不出现）。区别于 ErrorBannerView 的红色语义。
struct ChannelNoticeView: View {
    let text: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let text {
            Label(text, systemImage: "arrow.triangle.branch")
                .font(Typography.caption)
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, Theme.spacingM)
                .padding(.vertical, Theme.spacingS)
                .background(
                    Capsule().fill(Theme.overlaySubtle)
                )
                .overlay(Capsule().strokeBorder(Theme.borderSubtle, lineWidth: 1))
                .padding(.top, Theme.spacingS)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .move(edge: .top).combined(with: .opacity)
                )
        }
    }
}
