import SwiftUI

/// Three-dot "replying" wave for list rows and the streaming message
/// placeholder. TimelineView drives a travelling sine phase so the
/// dots breathe in sequence; Reduce Motion shows quiet static dots.
/// Purely visual — pair with a text label for VoiceOver.
struct TypingDots: View {
    var tint: Color = Theme.accent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Paused under Reduce Motion: the static dots skip per-frame
        // timeline ticks entirely.
        TimelineView(.animation(paused: reduceMotion)) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    let phase = sin((now + Double(index) * 0.22) * 5)
                    Circle()
                        .fill(tint)
                        .frame(width: 5, height: 5)
                        .opacity(reduceMotion ? 0.5 : 0.3 + 0.7 * max(0, phase))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
