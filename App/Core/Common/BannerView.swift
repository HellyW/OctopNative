import SwiftUI

/// Shared inline notice: soft status wash, hairline edge, leading
/// icon, message and optional trailing actions. One implementation
/// for every banner in the app (connection, stalled, HITL, errors).
struct InfoBanner<Actions: View>: View {
    enum Tone {
        case warning
        case info
        case destructive
    }

    var icon: String
    var text: String
    var tone: Tone = .warning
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
        HStack(alignment: .center, spacing: Theme.spacingS) {
            Image(systemName: icon)
                .font(Typography.caption.weight(.semibold))
                .foregroundStyle(iconColor)
            Text(text)
                .font(Typography.caption)
                .foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions()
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
