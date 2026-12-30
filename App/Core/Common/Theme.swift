import SwiftUI
import UIKit

/// Semantic design tokens — one language for the whole app.
///
/// Source of truth is the OctopBot fork's design system
/// (`src/theme/tokens.ts` + `palettes.ts`, Ardot design file):
/// a monochrome "ink" identity on black/white alpha overlays, the
/// iOS text-style ramp, continuous corners, hairline borders and
/// near-invisible ambient shadows. Where the fork and Apple's HIG
/// differ, HIG metrics win (44 pt targets, system text styles,
/// inset-grouped lists) — the same rule the fork itself follows.
/// Mainstream chat conventions (WeChat list density, Claude/ChatGPT
/// reading measure) only tune spacing inside those tokens; nothing
/// here invents a second palette.
///
/// Views reference these names only. No hex, no ad-hoc opacity, no
/// one-off radii in feature code — new values land here first.
enum Theme {
    // MARK: - Colour (fork tokens, light / dark pairs)

    /// Page background: white / pure black.
    static let bg = dynamic(light: 0xFFFFFF, dark: 0x000000)
    /// Inset-grouped list background (systemGroupedBackground).
    static let groupedBg = dynamic(light: 0xF2F2F7, dark: 0x000000)
    /// Card / grouped-row surface.
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x1C1C1E)
    /// Surface on a tinted fill (segmented thumb, raised chip).
    static let surfaceRaised = dynamic(light: 0xFFFFFF, dark: 0x2C2C2E)
    /// Subtle fill: user bubble tint base, active row, code chip
    /// (fork: black 4% / white 8%).
    static let overlaySubtle = dynamicAlpha(
        light: (0, 0, 0, 0.04), dark: (255, 255, 255, 0.08))
    /// Pressed-row highlight, one step stronger.
    static let overlayPressed = dynamicAlpha(
        light: (0, 0, 0, 0.08), dark: (255, 255, 255, 0.12))
    /// Hairline container edge (fork: black 6% / white 12%).
    static let borderSubtle = dynamicAlpha(
        light: (0, 0, 0, 0.06), dark: (255, 255, 255, 0.12))
    /// Stronger hairline for floating controls (black 8% / white 14%).
    static let borderStrong = dynamicAlpha(
        light: (0, 0, 0, 0.08), dark: (255, 255, 255, 0.14))
    /// Control fill: search fields, segmented tracks (iOS system fill).
    static let fill = dynamicAlpha(
        light: (118, 118, 128, 0.12), dark: (118, 118, 128, 0.24))

    static let textPrimary = dynamic(light: 0x000000, dark: 0xFFFFFF)
    static let textSecondary = dynamicAlpha(
        light: (60, 60, 67, 0.60), dark: (235, 235, 245, 0.60))
    /// Real small labels, still ≥4.5:1 on bg and surface (fork note).
    static let textTertiary = dynamicAlpha(
        light: (0, 0, 0, 0.55), dark: (255, 255, 255, 0.55))
    static let textPlaceholder = dynamicAlpha(
        light: (60, 60, 67, 0.30), dark: (235, 235, 245, 0.30))
    /// Ink on an accent fill.
    static let textInverse = dynamic(light: 0xFFFFFF, dark: 0x000000)

    /// The fork's default "ink" palette: near-black in light mode,
    /// near-white in dark. The design is monochrome — colour is
    /// reserved for status, never decoration.
    static let accent = dynamic(light: 0x111827, dark: 0xF3F4F6)
    /// Soft accent wash behind the user bubble / selected rows.
    /// One step stronger than `overlaySubtle` so a bubble reads as a
    /// bubble, not a smudge — with the ink palette this is a neutral
    /// overlay, never a saturated tint.
    static let accentSoft = dynamicAlpha(
        light: (0, 0, 0, 0.06), dark: (255, 255, 255, 0.10))
    /// Native control tint (iOS systemBlue): links, checkmarks,
    /// carets — independent of the ink accent, as in the fork.
    static let controlTint = dynamic(light: 0x007AFF, dark: 0x0A84FF)
    /// Product-mark red (launch screen, unread emphasis).
    static let brand = dynamic(light: 0xE5383B, dark: 0xFF5C57)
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
    /// Native switch-on green, independent of accent.
    static let switchOn = dynamic(light: 0x34C759, dark: 0x30D158)

    /// Ambient shadow under the composer (fork: black 5%, r32).
    static let shadow = dynamicAlpha(
        light: (0, 0, 0, 0.05), dark: (0, 0, 0, 0.40))
    /// Lift under pills and chips (fork: black 3%, y4, r20).
    static let shadowSoft = dynamicAlpha(
        light: (0, 0, 0, 0.03), dark: (0, 0, 0, 0.30))

    /// Legacy aliases kept so call sites read semantically.
    static let cardBackground = overlaySubtle

    // MARK: - Spacing (fork ladder: 4 / 8 / 12 / 16 / 20 / 24 / 32)

    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 8
    static let spacingM: CGFloat = 12
    static let spacingL: CGFloat = 16
    static let spacingXL: CGFloat = 20
    static let spacingXXL: CGFloat = 24
    static let spacingXXXL: CGFloat = 32
    /// Leading/trailing screen margin on compact widths.
    static let screenMargin: CGFloat = 16
    /// User-bubble insets (fork ChatPieces: 14 × 10 — one point
    /// taller than the fork so the rounder 20 pt corners breathe).
    static let bubblePaddingH: CGFloat = 14
    static let bubblePaddingV: CGFloat = 10

    // MARK: - Corner radii (continuous corners, modern chat scale)

    static let radiusChip: CGFloat = 6
    static let radiusPill: CGFloat = 10
    static let radiusField: CGFloat = 12
    static let radiusCard: CGFloat = 14
    static let radiusInput: CGFloat = 14
    static let radiusActionCard: CGFloat = 16
    static let radiusBubble: CGFloat = 20
    static let radiusSheet: CGFloat = 24
    // Legacy scale, mapped onto the ladder.
    static let radiusS: CGFloat = 10
    static let radiusM: CGFloat = 14
    static let radiusL: CGFloat = 20

    // MARK: - Layout

    /// HIG minimum touch target; smaller glyphs reach it via padding.
    static let minTouchTarget: CGFloat = 44
    /// Conversation-row avatar (WeChat density).
    static let avatarRow: CGFloat = 48
    /// Extra leading for CJK message text: fork `reading` is body
    /// 17/25 against the system 17/22, i.e. +3 line spacing.
    static let readingLineSpacing: CGFloat = 3
    /// Opacity of a control that cannot be used right now (fork 0.4).
    static let disabledOpacity: Double = 0.4
    /// Settings leading-icon tile: small quiet glyph on a fill.
    static let settingsIcon: CGFloat = 28
    static let settingsIconRadius: CGFloat = 8
    /// Chat custom-header avatar (Muse-style centre identity).
    static let headerAvatar: CGFloat = 40
    /// Chat custom-header identity max width before truncation.
    static let headerIdentityMaxWidth: CGFloat = 240
    /// Composer capsule: WeChat-style field.
    static let composerFieldHeight: CGFloat = 40
    static let composerFieldPaddingV: CGFloat = 9
    /// Dictation wave bars in the composer.
    static let dictationBarWidth: CGFloat = 3

    // MARK: - Motion (fork: press 120 ms, state 200 ms, sheet 300 ms)

    /// One animation vocabulary for the whole app. Callers pass the
    /// environment's reduce-motion flag; motion collapses to a short
    /// fade (or nothing) instead of springs.
    static func standard(reduceMotion: Bool) -> Animation? {
        reduceMotion
            ? .easeOut(duration: 0.12)
            : .spring(response: 0.35, dampingFraction: 0.85)
    }

    static func quick(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.2)
    }

    /// Press feedback: near-imperceptible by design (fork 120 ms).
    static func press(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.12)
    }

    static func messageIn(reduceMotion: Bool) -> Animation? {
        reduceMotion
            ? .easeOut(duration: 0.12)
            : .spring(response: 0.32, dampingFraction: 0.9)
    }

    // MARK: - Dynamic colour plumbing

    private static func dynamic(light: Int, dark: Int) -> Color {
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
    /// Card surface: soft overlay fill + hairline edge. The fork's
    /// cards are defined by the hairline, not by a grey block.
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

    /// Raised surface (sheets, floating cards): solid surface,
    /// hairline, ambient shadow.
    func themeRaisedCard(radius: CGFloat = Theme.radiusActionCard) -> some View {
        background(
            Theme.surface,
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
        .shadow(color: Theme.shadowSoft, radius: 20, x: 0, y: 4)
    }

    /// Hairline ring for circular floating controls over material.
    func hairlineRing() -> some View {
        overlay {
            Circle().strokeBorder(Theme.borderStrong, lineWidth: 1)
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
/// Fork `PressableScale`: 120 ms, dim is the primary signal.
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

/// Primary action: ink fill, inverse label, continuous 12 pt corners.
/// One filled button per screen; everything else is secondary/plain.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.textInverse)
            .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget + 4)
            .background(
                Theme.accent,
                in: RoundedRectangle(
                    cornerRadius: Theme.radiusInput, style: .continuous)
            )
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

/// Secondary action: soft overlay fill, primary label, hairline.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(Theme.textPrimary)
            .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget + 4)
            .background(
                configuration.isPressed
                    ? Theme.overlayPressed : Theme.overlaySubtle,
                in: RoundedRectangle(
                    cornerRadius: Theme.radiusInput, style: .continuous)
            )
            .overlay {
                RoundedRectangle(
                    cornerRadius: Theme.radiusInput, style: .continuous)
                    .strokeBorder(Theme.borderSubtle, lineWidth: 1)
            }
            .opacity(isEnabled ? 1.0 : Theme.disabledOpacity)
            .animation(
                Theme.press(reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var secondaryAction: SecondaryButtonStyle { SecondaryButtonStyle() }
}

/// Settings-style leading icon: a small quiet glyph on a
/// near-invisible fill. No colored blocks — the row text carries the
/// hierarchy; muted state greys the glyph for proven-unsupported
/// capabilities.
struct SettingsIconTile: View {
    var systemImage: String
    var isMuted: Bool = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.footnote.weight(.medium))
            .foregroundStyle(isMuted ? Theme.textTertiary : Theme.textSecondary)
            .frame(width: Theme.settingsIcon, height: Theme.settingsIcon)
            .background(
                Theme.fill,
                in: RoundedRectangle(
                    cornerRadius: Theme.settingsIconRadius,
                    style: .continuous)
            )
            .accessibilityHidden(true)
    }
}
