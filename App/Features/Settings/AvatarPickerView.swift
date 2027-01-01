import SwiftUI

/// Octopus avatar picker: three catalogue groups in a grid.
/// Tapping a style applies it immediately and persists it for this
/// account (local only — a server avatar, when present, still wins
/// in `AvatarView`; see OctopusAvatarCatalog priority rule).
struct AvatarPickerView: View {
    @EnvironmentObject private var session: AppSession
    @ObservedObject private var avatarStore = OctopusAvatarStore.shared

    private let columns = [
        GridItem(.adaptive(minimum: 76), spacing: Theme.spacingM)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacingXXL) {
                ForEach(OctopusAvatarCatalog.groups, id: \.title) { group in
                    VStack(alignment: .leading, spacing: Theme.spacingM) {
                        Text(group.title)
                            .font(Typography.heading)
                            .foregroundStyle(Theme.textPrimary)
                        LazyVGrid(columns: columns, spacing: Theme.spacingL) {
                            ForEach(group.ids, id: \.self) { id in
                                avatarCell(id: id)
                            }
                        }
                    }
                }
            }
            .padding(Theme.screenMargin)
        }
        .background(Theme.settingsBg)
        .navigationTitle("更换头像")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            avatarStore.configure(scope: OctopusAvatarCatalog.scope(
                profileID: session.profile?.id.uuidString,
                username: session.user?.username))
        }
    }

    private func avatarCell(id: String) -> some View {
        let isSelected = avatarStore.selectedID == id
        return Button {
            avatarStore.select(id)
            Haptics.light()
        } label: {
            VStack(spacing: Theme.spacingXS) {
                OctopusAvatarImage(
                    id: id, size: 72, cornerRadius: Theme.radiusCard)
                    .overlay(alignment: .topTrailing) {
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(Typography.symbol(Typography.secondary))
                                .foregroundStyle(
                                    Theme.textInverse, Theme.success)
                                .offset(x: 4, y: -4)
                        }
                    }
                    .overlay {
                        RoundedRectangle(
                            cornerRadius: Theme.radiusCard,
                            style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? Theme.textPrimary
                                    : Theme.borderSubtle,
                                lineWidth: isSelected ? 2 : 1)
                    }
                Text(OctopusAvatarCatalog.displayName(for: id))
                    .font(Typography.caption)
                    .foregroundStyle(
                        isSelected
                            ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
            }
            .frame(minHeight: Theme.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            OctopusAvatarCatalog.displayName(for: id)
                + (isSelected ? "，已选中" : ""))
    }
}
