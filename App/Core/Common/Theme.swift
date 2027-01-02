import SwiftUI
import UIKit

/// Semantic design tokens — one language for the whole app. (v2)
///
/// v2 keeps the ink system's discipline (hairline borders, continuous
/// corners, system text styles, HIG metrics) and adds the brand layer:
/// a deep-sea indigo accent reserved for primary actions, selection,
/// links, the send key and unread badges — under ~5% of any screen.
/// Neutrals form a four-layer ramp (light: white / near-white greys,
/// dark: three near-black steps, never pure black), text is a solid
/// four-step ramp with audited contrast (≥12 / 7 / 4.5 / 3), and
/// status colours always ship with a soft wash for banners and chips.
///
/// Views reference these names only. No hex, no ad-hoc opacity, no
/// one-off radii in feature code — new values land here first.
enum Theme {
    // MARK: - Colour (light / dark pairs)

    /// Page background: warm white (Muse's paper tint) / near-black
    /// indigo-grey.
    static let bg = dynamic(light: 0xFDFCF9, dark: 0x0D0D10)
    /// Inset-grouped list background (2% indigo-grey in light).
    static let groupedBg = dynamic(light: 0xF4F4F8, dark: 0x0D0D10)
    /// Card / grouped-row surface (dark: first raised step).
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x17181C)
    /// Surface on a tinted fill (segmented thumb, raised chip).
    static let surfaceRaised = dynamic(light: 0xFAFAFC, dark: 0x202128)
    /// Subtle fill: user bubble tint base, active row, code chip.
    static let overlaySubtle = dynamicAlpha(
        light: (0, 0, 0, 0.04), dark: (255, 255, 255, 0.08))
    /// Pressed-row highlight, one step stronger.
    static let overlayPressed = dynamicAlpha(
        light: (0, 0, 0, 0.08), dark: (255, 255, 255, 0.12))
    /// Hairline container edge.
    static let borderSubtle = dynamicAlpha(
        light: (0, 0, 0, 0.06), dark: (255, 255, 255, 0.12))
    /// Stronger hairline for floating controls.
    static let borderStrong = dynamicAlpha(
        light: (0, 0, 0, 0.08), dark: (255, 255, 255, 0.14))
    /// Settings page ramp (2027-01 redesign): plain black/white/grey,
    /// no tint. Page / card / icon-tile steps, light and dark.
    static let settingsBg = dynamic(light: 0xF2F2F0, dark: 0x0A0A0C)
    static let settingsCard = dynamic(light: 0xFFFFFF, dark: 0x1B1B1E)
    static let settingsIconTile = dynamic(light: 0xF0F0F2, dark: 0x2C2C31)
    /// Control fill: search fields, segmented tracks (iOS system fill).
    static let fill = dynamicAlpha(
        light: (118, 118, 128, 0.12), dark: (118, 118, 128, 0.24))
    /// Scrim under drawers and modals.
    static let scrim = dynamicAlpha(
        light: (0, 0, 0, 0.32), dark: (0, 0, 0, 0.45))
    /// Immersive lightbox backdrop (photo viewer). True black on
    /// purpose — images need the darkest surround in both modes.
    static let lightboxBackdrop = Color.black

    /// Text ramp: solid values, contrast audited against bg/surface.
    /// ≥12 / 7 / 4.5 / 3 (WCAG), light and dark.
    static let textPrimary = dynamic(light: 0x1A1B1E, dark: 0xF2F2F5)
    static let textSecondary = dynamic(light: 0x48494F, dark: 0xB4B5BC)
    static let textTertiary = dynamic(light: 0x6C6D74, dark: 0x8E8F98)
    static let textPlaceholder = dynamic(light: 0x909197, dark: 0x6A6B75)
    /// Ink on brand / destructive fills — constant white in both
    /// modes (the accent stays saturated enough in dark).
    static let textInverse = Color.white

    /// Brand accent: deep-sea indigo. Primary buttons, selection,
    /// links, send key, unread badges — accent colour, not decor.
    static let accent = dynamic(light: 0x5B5BD6, dark: 0x7B7BE8)
    /// Soft accent wash behind the user bubble / selected rows / tiles.
    static let accentSoft = dynamicAlpha(
        light: (91, 91, 214, 0.10), dark: (123, 123, 232, 0.18))
    /// Product-mark red: destructive emphasis and launch screen only.
    static let brand = dynamic(light: 0xE5383B, dark: 0xFF5C57)
    /// Unread badge rides the brand accent.
    static let badge = accent

    static let destructive = dynamic(light: 0xD70015, dark: 0xFF6961)
    static let destructiveSoft = dynamicAlpha(
        light: (214, 48, 53, 0.12), dark: (240, 106, 110, 0.16))
    static let warning = dynamic(light: 0xB25000, dark: 0xFF9F0A)
    static let warningBackground = dynamicAlpha(
        light: (255, 149, 0, 0.12), dark: (255, 159, 10, 0.16))
    static let success = dynamic(light: 0x248A3D, dark: 0x30D158)
    static let successSoft = dynamicAlpha(
        light: (36, 138, 61, 0.12), dark: (48, 209, 88, 0.16))
    /// Neutral-informational status (connecting, hints).
    static let info = dynamic(light: 0x3E70DB, dark: 0x6AA2F2)
    static let infoSoft = dynamicAlpha(
        light: (62, 112, 219, 0.10), dark: (106, 162, 242, 0.16))
    /// Native switch-on green, independent of accent.
    static let switchOn = dynamic(light: 0x34C759, dark: 0x30D158)

    /// Card shadow: barely-there lift (dark keeps enough alpha to
    /// read at all on the near-black ramp; layering there is led by
    /// surface steps + hairlines).
    static let shadowCard = dynamicAlpha(
        light: (0, 0, 0, 0.04), dark: (0, 0, 0, 0.20))
    /// Floating-layer shadow (sheets, composer, drawers).
    static let shadowFloating = dynamicAlpha(
        light: (0, 0, 0, 0.10), dark: (0, 0, 0, 0.28))

    // MARK: - Spacing (4 / 8 / 12 / 16 / 20 / 24 / 32)

    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 8
    static let spacingM: CGFloat = 12
    static let spacingL: CGFloat = 16
    static let spacingXL: CGFloat = 20
    static let spacingXXL: CGFloat = 24
    static let spacingXXXL: CGFloat = 32
    /// Leading/trailing screen margin on compact widths.
    static let screenMargin: CGFloat = 16
    /// User-bubble insets (14 × 10 so the 20 pt corners breathe).
    static let bubblePaddingH: CGFloat = 14
    static let bubblePaddingV: CGFloat = 10

    // MARK: - Corner radii (ladder: 8 / 12 / 16 / 20 / 24)

    /// Small controls, chips, icon tiles.
    static let radiusControl: CGFloat = 8
    /// Text fields and primary/secondary buttons.
    static let radiusField: CGFloat = 12
    /// Cards, tool cards, code blocks.
    static let radiusCard: CGFloat = 16
    /// Message bubbles.
    static let radiusBubble: CGFloat = 20
    /// Bottom sheets and drawers.
    static let radiusSheet: CGFloat = 24
    /// Decorative stroke shapes (quote bars), not containers.
    static let radiusStroke: CGFloat = 2

    // MARK: - Layout

    /// HIG minimum touch target; smaller glyphs reach it via padding.
    static let minTouchTarget: CGFloat = 44
    /// Conversation-row avatar (WeChat density, v2 scale).
    static let avatarRow: CGFloat = 56
    /// Extra leading for CJK message text: body 17/22 plus 3 ≈ 1.45.
    static let readingLineSpacing: CGFloat = 3
    /// Opacity of a control that cannot be used right now.
    static let disabledOpacity: Double = 0.4
    /// Settings leading-icon tile: neutral glyph on a grey wash.
    static let settingsIcon: CGFloat = 28
    /// Settings list row height (redesign spec).
    static let settingsRowHeight: CGFloat = 48
    /// Settings profile-card avatar edge.
    static let settingsAvatar: CGFloat = 58
    /// Chat custom-header avatar (Muse-style centre identity).
    static let headerAvatar: CGFloat = 40
    /// Chat custom-header identity max width before truncation.
    static let headerIdentityMaxWidth: CGFloat = 240
    /// Composer capsule: WeChat-style field.
    static let composerFieldHeight: CGFloat = 40
    static let composerFieldPaddingV: CGFloat = 9
    /// Dictation wave bars in the composer.
    static let dictationBarWidth: CGFloat = 3

    // MARK: - Motion

    /// One animation vocabulary for the whole app. Callers pass the
    /// environment's reduce-motion flag; motion collapses to a short
    /// fade (or nothing) instead of springs.
    static func enter(reduceMotion: Bool) -> Animation? {
        reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.25)
    }

    static func exit(reduceMotion: Bool) -> Animation? {
        reduceMotion ? .easeOut(duration: 0.12) : .easeIn(duration: 0.2)
    }

    static func standard(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.12)
            : .spring(response: 0.35, dampingFraction: 0.85)
    }

    static func quick(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.2)
    }

    /// Press feedback: near-imperceptible by design (120 ms).
    static func press(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.12)
    }

    static func messageIn(reduceMotion: Bool) -> Animation? {
        reduceMotion
            ? .easeOut(duration: 0.12)
            : .spring(response: 0.32, dampingFraction: 0.9)
    }

    /// Ambient breathing (skeletons, idle indicators). Nil under
    /// Reduce Motion so callers render the static end state.
    static func pulse(reduceMotion: Bool) -> Animation? {
        reduceMotion
            ? nil
            : .easeInOut(duration: 0.7).repeatForever(autoreverses: true)
    }

    /// High-frequency level tracking (waveforms, volume bars).
    static func levelFollow(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.12)
    }

    // MARK: - Dynamic colour plumbing

    /// Dynamic light/dark pair builder — also used by palette
    /// helpers (avatar hash colours) outside this file.
    static func dynamic(light: Int, dark: Int) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    private static func dynamicAlpha(
        light: (Int, Int, Int, Double),
        dark: (Int, Int, Int, Double)
    ) -> Color {
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat(c.0) / 255.0,
                green: CGFloat(c.1) / 255.0,
                blue: CGFloat(c.2) / 255.0,
                alpha: CGFloat(c.3)
            )
        })
    }
}

/// Conversation-row avatar scale (小 / 中 / 大). The choice is a
/// display preference only — it never changes which avatar renders,
/// just the row's edge length. Medium keeps the original 56 pt row.
enum ConversationAvatarSize: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    /// `@AppStorage` key shared by the settings picker and the list.
    static let storageKey = "conversationAvatarSize"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }

    /// Square edge of the row avatar.
    var edge: CGFloat {
        switch self {
        case .small: return 40
        case .medium: return Theme.avatarRow
        case .large: return 72
        }
    }
}

private extension UIColor {
    convenience init(rgb: Int) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255.0,
            green: CGFloat((rgb >> 8) & 0xFF) / 255.0,
            blue: CGFloat(rgb & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}

extension View {
    /// Card surface: soft overlay fill + hairline edge. Cards are
    /// defined by the hairline, not by a grey block.
    func themeCard(radius: CGFloat = Theme.radiusCard) -> some View {
        background(
            Theme.overlaySubtle,
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
    }

    /// Raised surface (sheets, floating cards, composer): solid
    /// surface, hairline, floating shadow.
    func themeRaisedCard(radius: CGFloat = Theme.radiusCard) -> some View {
        background(
            Theme.surface,
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
        .floatingShadow()
    }

    /// Card-tier ambient shadow (barely-there lift).
    func cardShadow() -> some View {
        shadow(color: Theme.shadowCard, radius: 8, x: 0, y: 2)
    }

    /// Floating-tier shadow (sheets, composer, drawers).
    func floatingShadow() -> some View {
        shadow(color: Theme.shadowFloating, radius: 24, x: 0, y: 8)
    }

    /// Floating-chrome surface: Liquid Glass on iOS 26; earlier
    /// systems fall back to the ultraThin material + hairline ring
    /// the app already uses for floating controls. `floating: true`
    /// adds the card lift in the fallback branch only — real glass
    /// carries its own depth, and stacking a shadow on it doubles
    /// the edge. `enabled: false` passes the view through bare, for
    /// alternating solid states (e.g. a control's accent-on state
    /// next to its glass-off state).
    @ViewBuilder
    func glassChrome<S: InsettableShape>(
        enabled: Bool = true,
        floating: Bool = false,
        in shape: S
    ) -> some View {
        if !enabled {
            self
        } else if #available(iOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            let material = background(.ultraThinMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(Theme.borderStrong, lineWidth: 1)
                }
            if floating {
                material.cardShadow()
            } else {
                material
            }
        }
    }

    /// Guarantees the HIG minimum touch target without changing
    /// layout of the visible content.
    func minTouchTarget() -> some View {
        frame(minWidth: Theme.minTouchTarget, minHeight: Theme.minTouchTarget)
            .contentShape(Rectangle())
    }
}

/// Press feedback shared by round buttons (send, call controls):
/// a slight scale + dim while pressed, removed under Reduce Motion.
struct PressableButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1.0)
            .opacity(configuration.isPressed ? 0.7 : 1.0)
            .animation(
                Theme.press(reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    static var pressable: PressableButtonStyle { PressableButtonStyle() }
}

/// Primary action: brand fill, capsule, HIG-minimum 44 pt tall. One
/// filled button per screen; everything else is secondary/plain.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.textInverse)
            .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget)
            .background(Theme.accent, in: Capsule())
            .opacity(
                !isEnabled
                    ? Theme.disabledOpacity
                    : (configuration.isPressed ? 0.8 : 1.0)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1.0)
            .animation(
                Theme.press(reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primaryAction: PrimaryButtonStyle { PrimaryButtonStyle() }
}

/// Secondary action: glass capsule (Liquid Glass on iOS 26, material
/// below), 44 pt — same geometry family as the primary, without the
/// fill so colour stays reserved for the primary action.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(Theme.textPrimary)
            .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget)
            .glassChrome(in: Capsule())
            .opacity(
                isEnabled
                    ? (configuration.isPressed ? 0.75 : 1.0)
                    : Theme.disabledOpacity
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)
            .animation(
                Theme.press(reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var secondaryAction: SecondaryButtonStyle { SecondaryButtonStyle() }
}

/// Warning action: warning fill, capsule, HIG-minimum 44 pt tall — for
/// irreversible-but-not-destructive confirmations.
struct WarningButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.textInverse)
            .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget)
            .background(Theme.warning, in: Capsule())
            .opacity(
                !isEnabled
                    ? Theme.disabledOpacity
                    : (configuration.isPressed ? 0.8 : 1.0)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1.0)
            .animation(
                Theme.press(reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

extension ButtonStyle where Self == WarningButtonStyle {
    static var warningAction: WarningButtonStyle { WarningButtonStyle() }
}

/// Destructive action: destructive fill, capsule, HIG-minimum 44 pt
/// tall — for sign-out / delete / other data-loss confirmations.
struct DestructiveButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.textInverse)
            .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget)
            .background(Theme.destructive, in: Capsule())
            .opacity(
                !isEnabled
                    ? Theme.disabledOpacity
                    : (configuration.isPressed ? 0.8 : 1.0)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1.0)
            .animation(
                Theme.press(reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

extension ButtonStyle where Self == DestructiveButtonStyle {
    static var destructiveAction: DestructiveButtonStyle { DestructiveButtonStyle() }
}


/// Settings-style leading icon: neutral glyph on a grey wash —
/// black/white/grey only; purple is reserved for the tab bar's
/// selected state. Muted state greys the glyph further for
/// proven-unsupported capabilities.
struct SettingsIconTile: View {
    var systemImage: String
    var isMuted: Bool = false

    var body: some View {
        Image(systemName: systemImage)
            .font(Typography.symbol(Typography.secondary))
            .foregroundStyle(isMuted ? Theme.textTertiary : Theme.textPrimary)
            .frame(width: Theme.settingsIcon, height: Theme.settingsIcon)
            .background(
                Theme.settingsIconTile,
                in: RoundedRectangle(
                    cornerRadius: Theme.radiusControl, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}
