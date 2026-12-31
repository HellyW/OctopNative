import SwiftUI

@main
struct OctopNativeApp: App {
    @StateObject private var session = AppSession()

    init() {
        CrashLogVault.bootstrap()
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
                        .font(.subheadline)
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
        .onChange(of: scenePhase) { _, phase in
            session.isForeground = phase == .active
        }
    }
}
