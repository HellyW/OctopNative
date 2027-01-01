import SwiftUI

/// Shared inline notice: soft status wash, hairline edge, leading
/// icon, message and optional actions. One implementation for every
/// banner in the app (connection, stalled, HITL, errors).
///
/// `actionLayout` picks how actions sit: `.inline` trails the text
/// (short notices, one button); `.stacked` puts them in a row under
/// the text, falling back to a column at accessibility widths — long
/// Chinese guidance wraps instead of squeezing buttons sideways.
struct InfoBanner<Actions: View>: View {
    enum Tone {
        case warning
        case info
        case destructive
    }

    enum ActionLayout {
        case inline
        case stacked
    }

    var icon: String
    var text: String
    var tone: Tone = .warning
    var actionLayout: ActionLayout = .inline
    @ViewBuilder var actions: () -> Actions

    private var wash: Color {
        switch tone {
        case .warning: return Theme.warningBackground
        case .info: return Theme.infoSoft
        case .destructive: return Theme.destructiveSoft
        }
    }

    private var iconColor: Color {
        switch tone {
        case .warning: return Theme.warning
        case .info: return Theme.info
        case .destructive: return Theme.destructive
        }
    }

    var body: some View {
        Group {
            switch actionLayout {
            case .inline:
                HStack(alignment: .center, spacing: Theme.spacingS) {
                    Image(systemName: icon)
                        .font(Typography.symbol(Typography.caption))
                        .foregroundStyle(iconColor)
                    Text(text)
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    actions()
                }
            case .stacked:
                VStack(alignment: .leading, spacing: Theme.spacingS) {
                    HStack(alignment: .top, spacing: Theme.spacingS) {
                        Image(systemName: icon)
                            .font(Typography.symbol(Typography.caption))
                            .foregroundStyle(iconColor)
                        Text(text)
                            .font(Typography.caption)
                            .foregroundStyle(Theme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // Buttons in a row at regular sizes, a column when
                    // accessibility text sizes would overflow the width.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Theme.spacingL) {
                            actions()
                        }
                        VStack(alignment: .leading, spacing: Theme.spacingXS) {
                            actions()
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Theme.spacingM)
        .padding(.vertical, Theme.spacingS)
        .background(
            wash,
            in: RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
    }
}
