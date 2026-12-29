import SwiftUI

/// Semantic design tokens. System colours only, so dark mode,
/// increased contrast and Dynamic Type follow the system; views
/// reference these names instead of scattering literals.
enum Theme {
    // Spacing
    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 8
    static let spacingM: CGFloat = 12
    static let spacingL: CGFloat = 16
    static let spacingXL: CGFloat = 24

    // Corner radii (continuous corners everywhere)
    static let radiusS: CGFloat = 8
    static let radiusM: CGFloat = 12
    static let radiusL: CGFloat = 18
    static let radiusBubble: CGFloat = 18

    // Minimum touch target (HIG)
    static let minTouchTarget: CGFloat = 44

    // Semantic colours
    static let accent = Color.accentColor
    static let destructive = Color.red
    static let warning = Color.orange
    static let success = Color.green
    static let badge = Color.red
    static let cardBackground = Color.secondary.opacity(0.08)
    static let warningBackground = Color.orange.opacity(0.12)

    /// One animation vocabulary for the whole app. Callers pass the
    /// environment's reduce-motion flag; motion collapses to a short
    /// fade (or nothing) instead of springs.
    static func standard(reduceMotion: Bool) -> Animation? {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.35, dampingFraction: 0.85)
    }

    static func quick(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.18)
    }

    static func messageIn(reduceMotion: Bool) -> Animation? {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.32, dampingFraction: 0.9)
    }
}

extension View {
    /// Card surface used by banners, task cards and settings groups.
    func themeCard(radius: CGFloat = Theme.radiusM) -> some View {
        background(
            Theme.cardBackground,
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
    }

    /// Guarantees the HIG minimum touch target without changing layout
    /// of the visible content.
    func minTouchTarget() -> some View {
        frame(minWidth: Theme.minTouchTarget, minHeight: Theme.minTouchTarget)
            .contentShape(Rectangle())
    }
}

/// Press feedback shared by primary round buttons (send, call controls):
/// a slight scale + dim while pressed, removed under Reduce Motion.
struct PressableButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(Theme.quick(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    static var pressable: PressableButtonStyle { PressableButtonStyle() }
}
