import SwiftUI

/// Skeleton loading: list-row and card shaped grey blocks breathing
/// softly, standing in for spinners where content shape is known.
/// Reduce Motion renders the static mid-tone.
private struct SkeletonBlock: View {
    var width: CGFloat? = nil
    var height: CGFloat
    var radius: CGFloat = Theme.radiusControl

    @State private var breathing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.fill)
            .frame(width: width, height: height)
            .opacity(breathing ? 0.5 : 1.0)
            .onAppear {
                withAnimation(Theme.pulse(reduceMotion: reduceMotion)) {
                    breathing = true
                }
            }
    }
}

/// Rows in the shape of a conversation/thread list: avatar block plus
/// two text lines.
struct SkeletonListRow: View {
    var rows: Int = 6
    var avatarSize: CGFloat = Theme.avatarRow

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { _ in
                HStack(spacing: Theme.spacingM) {
                    SkeletonBlock(width: avatarSize, height: avatarSize)
                    VStack(alignment: .leading, spacing: Theme.spacingS) {
                        SkeletonBlock(height: 14, width: 160)
                        SkeletonBlock(height: 12, width: 230, radius: 6)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.screenMargin)
                .padding(.vertical, Theme.spacingM)
            }
        }
        .accessibilityHidden(true)
    }
}
