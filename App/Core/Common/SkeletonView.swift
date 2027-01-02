import SwiftUI

/// Skeleton loading: list-row and card shaped grey blocks breathing
/// softly, standing in for spinners where content shape is known.
/// Reduce Motion renders the static mid-tone.
private struct SkeletonBlock: View {
    var width: CGFloat? = nil
    var height: CGFloat
    var radius: CGFloat = Theme.radiusControl

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // phaseAnimator, not withAnimation(.repeatForever): a
        // repeating state animation can leak into page layout
        // transactions (see ChatStatusLine).
        let block = RoundedRectangle(
            cornerRadius: radius, style: .continuous)
            .fill(Theme.fill)
            .frame(width: width, height: height)
        if reduceMotion {
            block.opacity(0.75)
        } else {
            block.phaseAnimator([1.0, 0.5]) { content, phase in
                content.opacity(phase)
            } animation: { _ in
                .easeInOut(duration: 0.7)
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
                        SkeletonBlock(width: 160, height: 14)
                        SkeletonBlock(width: 230, height: 12)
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
