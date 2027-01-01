import QuickLook
import SwiftUI
import UIKit

/// One attachment inside a message. Images load with the Bearer header
/// (media/preview for workspace files, the frame URL for live pushes);
/// tapping an image opens it full-screen (pinch / double-tap / swipe
/// down to dismiss), tapping any other attachment downloads it to a
/// temp file and opens QuickLook. SVG is offered as a file, not drawn
/// inline.
struct AttachmentView: View {
    @EnvironmentObject private var session: AppSession

    var agentId: String
    var attachment: AttachmentDisplay
    var onDarkBubble: Bool = false

    @State private var image: UIImage?
    @State private var previewFile: PreviewFile?
    @State private var showingImageViewer = false
    @State private var isDownloading = false
    @State private var errorMessage: String?

    private var isInlineImage: Bool {
        attachment.kind == "image"
            && !(attachment.mediaType?.contains("svg") ?? false)
            && !(attachment.filename.lowercased().hasSuffix(".svg"))
    }

    var body: some View {
        Group {
            if isInlineImage {
                imageBody
            } else {
                fileBody
            }
        }
        .errorAlert($errorMessage)
        .sheet(item: $previewFile) { file in
            QuickLookPreview(url: file.url)
                .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showingImageViewer) {
            if let image {
                ImageViewerView(image: image, filename: attachment.filename)
            }
        }
    }

    @ViewBuilder
    private var imageBody: some View {
        Button {
            Task { await openImage() }
        } label: {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Theme.overlaySubtle
                        if isDownloading {
                            ProgressView()
                        } else {
                            Image(systemName: "photo")
                                .font(Typography.symbol(Typography.secondary))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
            }
            .frame(width: 200, height: 150)
            .clipShape(
                RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
            )
            .overlay {
                RoundedRectangle(
                    cornerRadius: Theme.radiusControl, style: .continuous)
                    .strokeBorder(Theme.borderSubtle, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("图片附件 \(attachment.filename)")
        .accessibilityHint("点按全屏查看")
        .task { await loadImage() }
    }

    private var fileBody: some View {
        Button {
            Task { await openPreview() }
        } label: {
            HStack(spacing: Theme.spacingS) {
                Image(systemName: Self.iconName(for: attachment.kind))
                    .font(Typography.symbol(Typography.secondary))
                    .foregroundStyle(Self.iconTint(for: attachment.kind))
                Text(attachment.filename)
                    .font(Typography.caption)
                    .lineLimit(1)
                if isDownloading {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, Theme.spacingM)
            .padding(.vertical, Theme.spacingS)
            .frame(minHeight: Theme.minTouchTarget)
            .themeCard(radius: Theme.radiusField)
            .foregroundStyle(Theme.textPrimary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("附件 \(attachment.filename)，点开预览")
    }

    static func iconName(for kind: String) -> String {
        switch kind {
        case "image": return "photo"
        case "video": return "film"
        case "audio": return "waveform"
        default: return "doc"
        }
    }

    /// Type-tinted icon so a chip's kind reads at a glance: images in
    /// the status-info blue, video/audio/video magenta-orange… all
    /// from the Theme status ramp, never ad-hoc colours.
    static func iconTint(for kind: String) -> Color {
        switch kind {
        case "image": return Theme.info
        case "video": return Theme.warning
        case "audio": return Theme.accent
        default: return Theme.textSecondary
        }
    }

    /// Server-relative path this attachment loads from, if known.
    private var downloadPath: String? {
        if let url = attachment.url, !url.isEmpty {
            // Live file frames: preview serves images/video only, so a
            // file with a workspace path goes through download.
            if attachment.kind == "file", let workspacePath = attachment.workspacePath {
                return APIClient.workspaceDownloadPath(
                    agentId: agentId, workspacePath: workspacePath
                )
            }
            return url
        }
        guard let workspacePath = attachment.workspacePath, !workspacePath.isEmpty else {
            return nil
        }
        if attachment.kind == "image" || attachment.kind == "video"
            || attachment.kind == "audio" {
            return APIClient.mediaPreviewPath(
                agentId: agentId, workspacePath: workspacePath,
                mediaType: attachment.mediaType
            )
        }
        return APIClient.workspaceDownloadPath(
            agentId: agentId, workspacePath: workspacePath
        )
    }

    private func loadImage() async {
        if let localData = attachment.localData,
           let localImage = UIImage(data: localData) {
            image = localImage
            return
        }
        guard image == nil, let api = session.api, let path = downloadPath else {
            return
        }
        isDownloading = true
        defer { isDownloading = false }
        if let data = try? await api.downloadData(serverRelativePath: path) {
            image = UIImage(data: data)
        }
    }

    /// Full-screen viewer for inline images; loads first if the inline
    /// download has not landed yet, and only falls back to an error
    /// (never silently to QuickLook) when there is nothing to show.
    private func openImage() async {
        if image == nil {
            await loadImage()
        }
        if image != nil {
            showingImageViewer = true
        } else {
            errorMessage = "图片还没加载出来，请稍后再试。"
        }
    }

    private func openPreview() async {
        guard !isDownloading else { return }
        if let localData = attachment.localData {
            writeAndPreview(data: localData)
            return
        }
        guard let api = session.api, let path = downloadPath else {
            errorMessage = "这个附件没有可下载的地址。"
            return
        }
        isDownloading = true
        defer { isDownloading = false }
        do {
            let data = try await api.downloadData(serverRelativePath: path)
            writeAndPreview(data: data)
        } catch let error as APIError {
            errorMessage = error.displayMessage
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func writeAndPreview(data: Data) {
        let safeName = attachment.filename
            .components(separatedBy: CharacterSet(charactersIn: "/:"))
            .joined(separator: "_")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent(safeName.isEmpty ? "attachment" : safeName)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url)
            previewFile = PreviewFile(url: url)
        } catch {
            errorMessage = "无法打开附件：\(error.localizedDescription)"
        }
    }
}

struct PreviewFile: Identifiable {
    var url: URL
    var id: String { url.absoluteString }
}

/// QuickLook wrapper for a downloaded temp file.
struct QuickLookPreview: UIViewControllerRepresentable {
    var url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        context.coordinator.url = url
        controller.reloadData()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        func previewController(
            _ controller: QLPreviewController,
            previewItemAt index: Int
        ) -> QLPreviewItem {
            url as NSURL
        }
    }
}

/// Full-screen image viewer: pinch to zoom (1x–4x), drag to pan while
/// zoomed, double-tap toggles 2.5x / reset, swipe down at 1x dismisses
/// (the background fades with the drag). The dismiss drag only tracks
/// downward movement at 1x, so it never fights pinch/pan or the
/// navigation edge-swipe behind the cover.
private struct ImageViewerView: View {
    var image: UIImage
    var filename: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var dismissDrag: CGFloat = 0

    private var isZoomed: Bool { scale > 1.01 }

    var body: some View {
        ZStack {
            Theme.lightboxBackdrop
                .opacity(1.0 - min(dismissDrag / 400, 0.6))
                .ignoresSafeArea()

            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .offset(
                    x: offset.width,
                    y: offset.height + dismissDrag
                )
                .gesture(magnification)
                .simultaneousGesture(drag)
                .onTapGesture(count: 2) { toggleZoom() }
                .accessibilityLabel(filename)

            VStack {
                HStack(spacing: Theme.spacingM) {
                    Text(filename)
                        .font(Typography.secondary)
                        .foregroundStyle(Theme.textInverse)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Typography.symbol(Typography.title))
                            .foregroundStyle(Theme.textInverse)
                            .minTouchTarget()
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("关闭")
                }
                .padding(.horizontal, Theme.spacingL)
                Spacer()
            }
            .opacity(1.0 - min(dismissDrag / 200, 1.0))
        }
    }

    private var magnification: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(max(lastScale * value, 1), 4)
            }
            .onEnded { _ in
                lastScale = scale
                if !isZoomed {
                    withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
                        offset = .zero
                        lastOffset = .zero
                    }
                }
            }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                if isZoomed {
                    offset = CGSize(
                        width: lastOffset.width + value.translation.width,
                        height: lastOffset.height + value.translation.height
                    )
                } else {
                    dismissDrag = max(0, value.translation.height)
                }
            }
            .onEnded { value in
                if isZoomed {
                    lastOffset = offset
                } else if dismissDrag > 120
                    || value.predictedEndTranslation.height > 240 {
                    dismiss()
                } else {
                    withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
                        dismissDrag = 0
                    }
                }
            }
    }

    private func toggleZoom() {
        Haptics.light()
        withAnimation(Theme.standard(reduceMotion: reduceMotion)) {
            if isZoomed {
                scale = 1
                lastScale = 1
                offset = .zero
                lastOffset = .zero
            } else {
                scale = 2.5
                lastScale = 2.5
            }
        }
    }
}
