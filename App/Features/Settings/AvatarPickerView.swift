import PhotosUI
import SwiftUI
import UIKit

/// Avatar picker: upload a custom photo (PhotosPicker → square
/// crop → 512×512 JPEG) or pick one of 36 bundled octopus
/// styles. Both are explicit choices that sync to the server
/// via `POST /api/auth/me/avatar` (octopus = its PNG upload;
/// never `avatar_icon`, which would delete an uploaded avatar).
/// Old servers without the route degrade to on-device storage
/// with a notice. See `AvatarSync` for the full rule.
struct AvatarPickerView: View {
    @EnvironmentObject private var session: AppSession
    @ObservedObject private var avatarStore = OctopusAvatarStore.shared

    @State private var photoItem: PhotosPickerItem?
    @State private var cropItem: AvatarCropItem?
    @State private var isWorking = false
    @State private var toast: ToastMessage?
    @State private var showingRemoveConfirm = false

    private let columns = [
        GridItem(.adaptive(minimum: 76), spacing: Theme.spacingM)
    ]

    private var hasRemovableAvatar: Bool {
        session.user?.avatarURL?.isEmpty == false
            || avatarStore.localCustomImage != nil
            || avatarStore.choiceIsCustom
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacingXXL) {
                customSection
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
        .overlay {
            if isWorking {
                ProgressView("正在更新头像…")
                    .padding(Theme.spacingXL)
                    .background(
                        Theme.surfaceRaised,
                        in: RoundedRectangle(
                            cornerRadius: Theme.radiusCard,
                            style: .continuous))
                    .cardShadow()
            }
        }
        .photosPicker(
            isPresented: $showingPhotoPicker,
            selection: $photoItem,
            matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await loadPickedPhoto(item) }
        }
        .sheet(item: $cropItem) { item in
            AvatarCropView(
                item: item,
                onConfirm: { data in
                    cropItem = nil
                    photoItem = nil
                    Task { await uploadCustom(data: data) }
                },
                onCancel: {
                    // Cancelling the crop changes nothing.
                    cropItem = nil
                    photoItem = nil
                })
        }
        .confirmationDialog(
            "移除头像？",
            isPresented: $showingRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button("移除头像", role: .destructive) {
                Task { await removeAvatar() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将恢复为本地选择的章鱼头像。")
        }
        .toast($toast)
        .task {
            avatarStore.configure(scope: OctopusAvatarCatalog.scope(
                profileID: session.profile?.id.uuidString,
                username: session.user?.username))
        }
    }

    @State private var showingPhotoPicker = false

    // MARK: - Custom photo section

    private var customSection: some View {
        VStack(alignment: .leading, spacing: Theme.spacingM) {
            Text("自定义")
                .font(Typography.heading)
                .foregroundStyle(Theme.textPrimary)
            HStack(spacing: Theme.spacingM) {
                Button {
                    showingPhotoPicker = true
                } label: {
                    HStack(spacing: Theme.spacingS) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(Typography.symbol(Typography.body))
                        Text("上传照片")
                            .font(Typography.body)
                        if avatarStore.choiceIsCustom {
                            Image(systemName: "checkmark.circle.fill")
                                .font(Typography.symbol(
                                    Typography.secondary))
                                .foregroundStyle(Theme.success)
                        }
                    }
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, Theme.spacingL)
                    .frame(minHeight: Theme.minTouchTarget)
                    .background(
                        Theme.settingsCard,
                        in: RoundedRectangle(
                            cornerRadius: Theme.radiusCard,
                            style: .continuous))
                    .overlay {
                        RoundedRectangle(
                            cornerRadius: Theme.radiusCard,
                            style: .continuous)
                            .strokeBorder(
                                Theme.borderSubtle, lineWidth: 1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isWorking)
                .accessibilityLabel(
                    avatarStore.choiceIsCustom
                        ? "上传照片，当前使用自定义照片"
                        : "上传照片")

                if hasRemovableAvatar {
                    Button(role: .destructive) {
                        showingRemoveConfirm = true
                    } label: {
                        Text("移除头像")
                            .font(Typography.body)
                            .foregroundStyle(Theme.destructive)
                            .padding(.horizontal, Theme.spacingL)
                            .frame(minHeight: Theme.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isWorking)
                }
                Spacer(minLength: 0)
            }
            Text("上传照片或选择章鱼都会同步到服务端，其他设备登录同一账号可见。")
                .font(Typography.caption)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    // MARK: - Octopus grid

    private func avatarCell(id: String) -> some View {
        let isSelected = !avatarStore.choiceIsCustom
            && avatarStore.selectedID == id
        return Button {
            guard !isWorking else { return }
            Haptics.light()
            Task { await selectOctopus(id: id) }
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
        .disabled(isWorking)
        .accessibilityLabel(
            OctopusAvatarCatalog.displayName(for: id)
                + (isSelected ? "，已选中" : ""))
    }

    // MARK: - Actions

    private func loadPickedPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(
            type: Data.self),
            let image = UIImage(data: data) else {
            photoItem = nil
            toast = .failure(AvatarSync.Failure.invalid.toastText)
            return
        }
        cropItem = AvatarCropItem(image: image)
    }

    private func uploadCustom(data: Data) async {
        guard data.count <= AvatarSync.maxUploadBytes else {
            toast = .failure(AvatarSync.Failure.tooLarge.toastText)
            return
        }
        guard let api = session.api else {
            toast = .failure(AvatarSync.Failure.network.toastText)
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let response: AvatarUploadResponse =
                try await api.uploadMultipart(
                    path: AvatarSync.uploadPath,
                    fieldName: AvatarSync.uploadFieldName,
                    filename: AvatarSync.customFilename,
                    mimeType: AvatarSync.customMimeType,
                    fileData: data)
            session.applyAvatarURL(response.avatarURL)
            avatarStore.markCustomUploaded()
            Haptics.success()
            toast = .success("头像已更新")
            await refreshUser()
        } catch let error as APIError {
            let failure = AvatarSync.classify(error)
            if failure == .unsupported {
                avatarStore.saveLocalCustom(data: data)
                toast = ToastMessage(
                    icon: "iphone", text: failure.toastText,
                    tone: .neutral)
            } else {
                toast = .failure(failure.toastText)
            }
        } catch {
            toast = .failure(AvatarSync.Failure.network.toastText)
        }
    }

    private func selectOctopus(id: String) async {
        guard let api = session.api else {
            toast = .failure(AvatarSync.Failure.network.toastText)
            return
        }
        guard let image = UIImage(
            named: OctopusAvatarCatalog.resourceName(for: id)),
            let data = image.pngData() else {
            toast = .failure("章鱼素材缺失，无法同步")
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let response: AvatarUploadResponse =
                try await api.uploadMultipart(
                    path: AvatarSync.uploadPath,
                    fieldName: AvatarSync.uploadFieldName,
                    filename: AvatarSync.octopusFilename(id: id),
                    mimeType: AvatarSync.octopusMimeType,
                    fileData: data)
            session.applyAvatarURL(response.avatarURL)
            avatarStore.select(id)
            Haptics.success()
            toast = .success("头像已更新")
            await refreshUser()
        } catch let error as APIError {
            let failure = AvatarSync.classify(error)
            if failure == .unsupported {
                // Old server: local choice is the whole story.
                avatarStore.select(id)
                toast = ToastMessage(
                    icon: "iphone", text: failure.toastText,
                    tone: .neutral)
            } else {
                toast = .failure(failure.toastText)
            }
        } catch {
            toast = .failure(AvatarSync.Failure.network.toastText)
        }
    }

    private func removeAvatar() async {
        guard let api = session.api else {
            // No session: still allow clearing the local copy.
            avatarStore.markRemoved()
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            try await api.sendVoid(
                method: "DELETE", path: AvatarSync.uploadPath)
            session.applyAvatarURL(nil)
            avatarStore.markRemoved()
            Haptics.success()
            toast = .success("头像已移除")
            await refreshUser()
        } catch let error as APIError {
            let failure = AvatarSync.classify(error)
            if failure == .unsupported {
                avatarStore.markRemoved()
                toast = ToastMessage(
                    icon: "iphone",
                    text: "当前服务端不支持上传，已移除本机头像",
                    tone: .neutral)
            } else {
                toast = .failure(failure.toastText)
            }
        } catch {
            toast = .failure(AvatarSync.Failure.network.toastText)
        }
    }

    /// Best-effort profile refresh so avatar_url (and anything
    /// else the server changed) matches server truth. The upload
    /// response already updated the UI, so failure is silent.
    private func refreshUser() async {
        guard let api = session.api,
              let me: OctopUser = try? await api.send(
                method: "GET", path: "/api/auth/me") else { return }
        session.updateUser(me)
    }
}
