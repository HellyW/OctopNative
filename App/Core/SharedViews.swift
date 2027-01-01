import SwiftUI

/// Shared loading / empty / error presentation so every screen speaks
/// the same language. System colours only — dark mode and Dynamic
/// Type follow the system everywhere.

struct LoadingStateView: View {
    var text: String = "加载中…"

    var body: some View {
        VStack(spacing: Theme.spacingM) {
            ProgressView()
            Text(text)
                .font(Typography.secondary)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

/// Uniform empty state: line-art glyph on a quiet disc, title,
/// explanation and an optional action. Keeps every list speaking the
/// same language instead of blank boards.
struct EmptyStateView: View {
    var title: String
    var systemImage: String
    var message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: Theme.spacingM) {
            ZStack {
                Circle()
                    .fill(Theme.overlaySubtle)
                    .frame(width: 76, height: 76)
                Image(systemName: systemImage)
                    .font(Typography.symbol(.largeTitle))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.bottom, Theme.spacingXS)
            VStack(spacing: Theme.spacingXS) {
                Text(title)
                    .font(Typography.title)
                    .foregroundStyle(Theme.textPrimary)
                Text(message)
                    .font(Typography.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.secondaryAction)
                    .frame(maxWidth: 260)
                    .padding(.top, Theme.spacingS)
            }
        }
        .padding(Theme.spacingXXL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Inline error banner for list screens (keeps already-loaded content
/// visible instead of replacing it with an alert). Thin wrapper over
/// the shared banner so all notices share one implementation.
struct ErrorBannerView: View {
    var message: String
    var onRetry: (() -> Void)?

    var body: some View {
        InfoBanner(
            icon: "exclamationmark.triangle.fill",
            text: message,
            tone: .warning
        ) {
            if let onRetry {
                Button("重试", action: onRetry)
                    .font(Typography.caption.bold())
            }
        }
    }
}

extension View {
    /// Standard error alert bound to an optional message.
    func errorAlert(_ message: Binding<String?>) -> some View {
        alert(
            "出错了",
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { if !$0 { message.wrappedValue = nil } }
            )
        ) {
            Button("好", role: .cancel) { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

/// Byte-size wording for files and documents.
enum ByteSizeText {
    static func string(_ bytes: Int?) -> String? {
        guard let bytes, bytes >= 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}
