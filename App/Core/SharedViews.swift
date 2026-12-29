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
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

struct EmptyStateView: View {
    var title: String
    var systemImage: String
    var message: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
                .foregroundStyle(Theme.textSecondary)
        } description: {
            Text(message)
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Inline error banner for list screens (keeps already-loaded content
/// visible instead of replacing it with an alert).
struct ErrorBannerView: View {
    var message: String
    var onRetry: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: Theme.spacingS) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
            Text(message)
                .font(.footnote)
                .foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onRetry {
                Button("重试", action: onRetry)
                    .font(.footnote.bold())
            }
        }
        .padding(Theme.spacingM)
        .background(
            Theme.warningBackground,
            in: RoundedRectangle(
                cornerRadius: Theme.radiusCard, style: .continuous)
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderSubtle, lineWidth: 1)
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
