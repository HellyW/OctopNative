import SwiftUI

/// Lightweight bottom toast: icon + one line, auto-dismissed after
/// two seconds. For quiet confirmations (copied, marked read) that
/// don't deserve an alert.
struct ToastMessage: Equatable {
    enum Tone {
        case success
        case failure
        case neutral
    }

    var icon: String
    var text: String
    var tone: Tone = .neutral

    static func success(_ text: String) -> ToastMessage {
        .init(icon: "checkmark.circle.fill", text: text, tone: .success)
    }

    static func failure(_ text: String) -> ToastMessage {
        .init(icon: "xmark.circle.fill", text: text, tone: .failure)
    }
}

private struct ToastModifier: ViewModifier {
    @Binding var message: ToastMessage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var iconColor: Color {
        switch message?.tone {
        case .success: return Theme.success
        case .failure: return Theme.destructive
        default: return Theme.accent
        }
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let message {
                HStack(spacing: Theme.spacingS) {
                    Image(systemName: message.icon)
                        .font(Typography.symbol(Typography.caption))
                        .foregroundStyle(iconColor)
                    Text(message.text)
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, Theme.spacingL)
                .padding(.vertical, Theme.spacingM)
                .background(
                    Theme.surfaceRaised,
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(Theme.borderSubtle, lineWidth: 1)
                }
                .cardShadow()
                .padding(.bottom, Theme.spacingXXXL)
                .transition(
                    .move(edge: .bottom).combined(with: .opacity)
                )
                .accessibilityElement(children: .combine)
                .task {
                    try? await Task.sleep(for: .seconds(2))
                    dismiss()
                }
            }
        }
        .animation(Theme.enter(reduceMotion: reduceMotion), value: message)
    }

    private func dismiss() {
        withAnimation(Theme.exit(reduceMotion: reduceMotion)) {
            message = nil
        }
    }
}

extension View {
    func toast(_ message: Binding<ToastMessage?>) -> some View {
        modifier(ToastModifier(message: message))
    }
}
