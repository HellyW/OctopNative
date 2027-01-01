import SwiftUI
import UIKit

/// Square-crop geometry, pure functions so the math is unit
/// tested without a view. Model: the image is shown aspect-fill
/// into a square crop box of side `cropSide` points, then scaled
/// by `scale` (≥1, relative to aspect-fill) and translated by
/// `offset` points. The crop output is always 512×512 JPEG.
enum AvatarCropMath {
    static let outputSide = 512
    static let jpegQuality: CGFloat = 0.85
    static let maxScale: CGFloat = 4

    /// Aspect-fill scale: image points → crop-box points at
    /// `scale == 1`.
    nonisolated static func baseScale(
        imageSize: CGSize, cropSide: CGFloat
    ) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0,
              cropSide > 0 else { return 1 }
        return max(
            cropSide / imageSize.width,
            cropSide / imageSize.height)
    }

    nonisolated static func clampedScale(_ scale: CGFloat) -> CGFloat {
        min(max(scale, 1), maxScale)
    }

    /// Offset range that keeps the crop box fully covered.
    nonisolated static func clampedOffset(
        _ offset: CGSize,
        imageSize: CGSize,
        cropSide: CGFloat,
        scale: CGFloat
    ) -> CGSize {
        let base = baseScale(imageSize: imageSize, cropSide: cropSide)
        let displayedWidth = imageSize.width * base * scale
        let displayedHeight = imageSize.height * base * scale
        let maxX = max(CGFloat(0), (displayedWidth - cropSide) / 2)
        let maxY = max(CGFloat(0), (displayedHeight - cropSide) / 2)
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY))
    }

    /// Source rectangle (in image coordinates) covered by the
    /// crop box. Square, inside the image bounds.
    nonisolated static func sourceRect(
        imageSize: CGSize,
        cropSide: CGFloat,
        scale: CGFloat,
        offset: CGSize
    ) -> CGRect {
        let base = baseScale(imageSize: imageSize, cropSide: cropSide)
        let factor = base * scale
        guard factor > 0 else {
            return CGRect(origin: .zero, size: imageSize)
        }
        let clamped = clampedOffset(
            offset, imageSize: imageSize,
            cropSide: cropSide, scale: scale)
        let side = cropSide / factor
        let originX = (imageSize.width - side) / 2
            - clamped.width / factor
        let originY = (imageSize.height - side) / 2
            - clamped.height / factor
        return CGRect(
            x: min(max(originX, 0), max(imageSize.width - side, 0)),
            y: min(max(originY, 0), max(imageSize.height - side, 0)),
            width: side, height: side)
    }

    /// Renders the crop to 512×512 JPEG data (quality ~0.85, far
    /// under the server's 5 MiB cap). Orientation is normalised
    /// first so HEIC/camera photos crop the way they display.
    static func jpegData(
        image: UIImage,
        cropSide: CGFloat,
        scale: CGFloat,
        offset: CGSize
    ) -> Data? {
        let normalized = normalized(image)
        guard let cgImage = normalized.cgImage else { return nil }
        let pixelSize = CGSize(
            width: CGFloat(cgImage.width),
            height: CGFloat(cgImage.height))
        let rect = sourceRect(
            imageSize: pixelSize, cropSide: cropSide,
            scale: scale, offset: offset)
        guard let cropped = cgImage.cropping(to: rect) else {
            return nil
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(
                width: CGFloat(outputSide),
                height: CGFloat(outputSide)),
            format: format)
        let rendered = renderer.image { _ in
            UIImage(cgImage: cropped).draw(in: CGRect(
                x: 0, y: 0,
                width: CGFloat(outputSide),
                height: CGFloat(outputSide)))
        }
        return rendered.jpegData(compressionQuality: jpegQuality)
    }

    /// Redraws at pixel size with orientation baked in.
    private static func normalized(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up,
              let cgImage = image.cgImage else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(
            size: image.size, format: format)
        _ = cgImage
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}

/// Identifiable wrapper so the crop sheet can be item-driven.
struct AvatarCropItem: Identifiable {
    let id = UUID()
    var image: UIImage
}

/// Square avatar cropper: drag to pan, pinch to zoom, confirm
/// outputs 512×512 JPEG via `onConfirm`. Cancelling changes
/// nothing (the caller keeps the current avatar).
struct AvatarCropView: View {
    var item: AvatarCropItem
    var onConfirm: (Data) -> Void
    var onCancel: () -> Void

    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var gestureScale: CGFloat = 1
    @State private var gestureOffset: CGSize = .zero
    @State private var isRendering = false

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let cropSide = min(
                    geometry.size.width - Theme.spacingXL * 2,
                    geometry.size.height - Theme.spacingXXXL * 2)
                VStack(spacing: Theme.spacingXL) {
                    Spacer(minLength: 0)
                    cropBox(side: cropSide)
                    Text("拖动调整位置，双指缩放")
                        .font(Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.settingsBg)
            .navigationTitle("裁剪头像")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onCancel() }
                        .disabled(isRendering)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        confirm()
                    } label: {
                        if isRendering {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("使用照片")
                        }
                    }
                    .disabled(isRendering)
                }
            }
        }
    }

    private func cropBox(side: CGFloat) -> some View {
        let imageSize = item.image.size
        let base = AvatarCropMath.baseScale(
            imageSize: imageSize, cropSide: side)
        let displayedWidth = imageSize.width * base * scale
        let displayedHeight = imageSize.height * base * scale
        return ZStack {
            Image(uiImage: item.image)
                .resizable()
                .frame(width: displayedWidth, height: displayedHeight)
                .offset(x: offset.width, y: offset.height)
            gridLines(side: side)
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(
            cornerRadius: Theme.radiusCard, style: .continuous))
        .overlay {
            RoundedRectangle(
                cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderSubtle, lineWidth: 1)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture()
                .onChanged { value in
                    offset = AvatarCropMath.clampedOffset(
                        CGSize(
                            width: gestureOffset.width
                                + value.translation.width,
                            height: gestureOffset.height
                                + value.translation.height),
                        imageSize: imageSize,
                        cropSide: side, scale: scale)
                }
                .onEnded { _ in
                    gestureOffset = offset
                }
                .simultaneously(with: MagnificationGesture()
                    .onChanged { value in
                        scale = AvatarCropMath.clampedScale(
                            gestureScale * value)
                        offset = AvatarCropMath.clampedOffset(
                            offset, imageSize: imageSize,
                            cropSide: side, scale: scale)
                    }
                    .onEnded { _ in
                        gestureScale = scale
                        gestureOffset = offset
                    })
        )
        .accessibilityLabel("头像裁剪区域，拖动调整位置，双指缩放")
        .onAppear { lastCropSide = side }
        .onChange(of: side) { _, newSide in
            lastCropSide = newSide
        }
    }

    private func gridLines(side: CGFloat) -> some View {
        Path { path in
            let third = side / 3
            for index in 1...2 {
                let position = third * CGFloat(index)
                path.move(to: CGPoint(x: position, y: 0))
                path.addLine(to: CGPoint(x: position, y: side))
                path.move(to: CGPoint(x: 0, y: position))
                path.addLine(to: CGPoint(x: side, y: position))
            }
        }
        .stroke(Theme.textInverse.opacity(0.35), lineWidth: 0.5)
        .frame(width: side, height: side)
        .allowsHitTesting(false)
    }

    private func confirm() {
        // Crop side is view-relative; recompute against a fixed
        // reference side — sourceRect only depends on the ratio
        // offset/cropSide and scale, so any consistent side with
        // the offset scaled by the same factor is equivalent.
        // The view stores offset in points of the actual box, so
        // pass the box side captured at render time via state.
        isRendering = true
        let image = item.image
        let currentScale = scale
        let currentOffset = offset
        let side = lastCropSide
        Task.detached(priority: .userInitiated) {
            let data = AvatarCropMath.jpegData(
                image: image, cropSide: side,
                scale: currentScale, offset: currentOffset)
            await MainActor.run {
                isRendering = false
                if let data {
                    onConfirm(data)
                } else {
                    onCancel()
                }
            }
        }
    }

    @State private var lastCropSide: CGFloat = 320
}
