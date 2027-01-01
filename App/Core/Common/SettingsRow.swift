import SwiftUI

/// Settings list row: brand icon tile, title, optional subtitle and
/// trailing content (value text, toggle, chevron). One implementation
/// for every settings-style row; collapses to a stacked layout at
/// accessibility text sizes.
struct SettingsRow<Trailing: View>: View {
    var icon: String
    var title: String
    var subtitle: String?
    var isMuted: Bool = false
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isAccessibilitySize: Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    var body: some View {
        Group {
            if isAccessibilitySize {
                VStack(alignment: .leading, spacing: Theme.spacingS) {
                    leading
                    trailing()
                }
            } else {
                HStack(spacing: Theme.spacingM) {
                    leading
                    Spacer(minLength: 0)
                    trailing()
                }
            }
        }
        .padding(.vertical, Theme.spacingXS)
        // Hairline separator starts under the title text, not the
        // icon tile (inset-grouped row leading ≈ spacingXL).
        .alignmentGuide(.listRowSeparatorLeading) { _ in
            Theme.spacingXL + Theme.settingsIcon + Theme.spacingM
        }
    }

    private var leading: some View {
        HStack(spacing: Theme.spacingM) {
            SettingsIconTile(systemImage: icon, isMuted: isMuted)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(
                        isMuted ? Theme.textTertiary : Theme.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
    }
}

extension SettingsRow where Trailing == EmptyView {
    init(icon: String, title: String, subtitle: String? = nil,
         isMuted: Bool = false) {
        self.init(icon: icon, title: title, subtitle: subtitle,
                  isMuted: isMuted, trailing: { EmptyView() })
    }
}
