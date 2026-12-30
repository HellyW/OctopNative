import AVFoundation
import SwiftUI
import UIKit

/// Live phase of the current expert, driving the animated octopus
/// avatar (assets copied from the OctopBot fork) and the status
/// capsule under it. Official logic: this is the open expert's own
/// state, never a main-chat dispatch state.
enum AvatarMood: Equatable {
    case idle
    case thinking
    case executing(toolName: String?)
    case waitingConfirmation
    case done
    case error
    case reconnecting

    /// Bundled clip for this mood. `routing` from the fork maps to
    /// thinking under official logic (no dispatch happens here).
    var clipName: String {
        switch self {
        case .idle, .done:
            return self == .done ? "octopus-done" : "octopus-idle"
        case .thinking, .reconnecting:
            return "octopus-routing"
        case .executing:
            return "octopus-executing"
        case .waitingConfirmation:
            return "octopus-waiting"
        case .error:
            return "octopus-error"
        }
    }

    var capsuleText: String {
        switch self {
        case .idle: return "空闲"
        case .thinking: return "思考中"
        case .executing(let toolName):
            if let toolName, !toolName.isEmpty { return "执行 \(toolName)" }
            return "执行工具"
        case .waitingConfirmation: return "等待确认"
        case .done: return "已完成"
        case .error: return "出错"
        case .reconnecting: return "重连中"
        }
    }

    var isActive: Bool {
        switch self {
        case .thinking, .executing, .waitingConfirmation, .reconnecting:
            return true
        case .idle, .done, .error:
            return false
        }
    }
}

/// Circular animated avatar: muted looping H.264 clip via
/// AVPlayerLayer. Under Reduce Motion (or if a clip is missing) it
/// falls back to the static expert avatar.
struct AnimatedAvatarView: View {
    var mood: AvatarMood
    var fallbackName: String
    var fallbackImageURL: URL?
    var size: CGFloat = 56

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                AvatarView(
                    name: fallbackName,
                    imageURL: fallbackImageURL,
                    size: size,
                    cornerRadius: size / 2
                )
            } else {
                LoopingClipView(clipName: mood.clipName)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay {
                        Circle().strokeBorder(Theme.borderStrong, lineWidth: 1)
                    }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct LoopingClipView: UIViewRepresentable {
    var clipName: String

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.play(clipName: clipName)
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        view.play(clipName: clipName)
    }

    static func dismantleUIView(_ view: PlayerLayerView, coordinator: ()) {
        view.stop()
    }
}

private final class PlayerLayerView: UIView {
    private let queuePlayer = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private var currentClip: String?

    override class var layerClass: AnyClass { AVPlayerLayer.self }

    private var playerLayer: AVPlayerLayer {
        // layerClass guarantees this cast.
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        queuePlayer.isMuted = true
        queuePlayer.actionAtItemEnd = .advance
        playerLayer.player = queuePlayer
        playerLayer.videoGravity = .resizeAspectFill
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func play(clipName: String) {
        guard clipName != currentClip else {
            if queuePlayer.timeControlStatus != .playing {
                queuePlayer.play()
            }
            return
        }
        currentClip = clipName
        looper?.disableLooping()
        looper = nil
        queuePlayer.removeAllItems()
        guard let url = Bundle.main.url(forResource: clipName, withExtension: "mp4") else {
            return
        }
        let item = AVPlayerItem(url: url)
        looper = AVPlayerLooper(player: queuePlayer, templateItem: item)
        queuePlayer.play()
    }

    func stop() {
        queuePlayer.pause()
        looper?.disableLooping()
        looper = nil
        queuePlayer.removeAllItems()
        currentClip = nil
    }
}

/// Live status line under the expert name in the navigation bar:
/// coloured dot + plain-language phase. Truncates instead of
/// squeezing the action buttons.
struct ChatStatusLine: View {
    var mood: AvatarMood
    var statusText: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
                .opacity(mood.isActive && pulsing && !reduceMotion ? 0.35 : 1)
            Text(statusText)
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .onAppear { restartPulse() }
        .onChange(of: mood) { _, _ in restartPulse() }
        .accessibilityHidden(true)
    }

    private var dotColor: Color {
        switch mood {
        case .idle, .done: return Theme.success
        case .thinking, .executing, .reconnecting: return Theme.accent
        case .waitingConfirmation: return Theme.warning
        case .error: return Theme.destructive
        }
    }

    private func restartPulse() {
        pulsing = false
        guard mood.isActive, !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
            pulsing = true
        }
    }
}

/// Navigation-bar identity: small animated avatar + expert name + the
/// live status line, one row aligned with the back button and the
/// trailing action buttons (modern nav-bar placement instead of a tall
/// centred hero block).
struct ChatIdentityTitle: View {
    var mood: AvatarMood
    var statusText: String
    var expertName: String
    var imageURL: URL?

    var body: some View {
        HStack(spacing: Theme.spacingS) {
            AnimatedAvatarView(
                mood: mood,
                fallbackName: expertName,
                fallbackImageURL: imageURL,
                size: 32
            )
            VStack(alignment: .leading, spacing: 0) {
                Text(expertName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                ChatStatusLine(mood: mood, statusText: statusText)
            }
        }
        .frame(maxWidth: 240)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(expertName)，\(statusText)")
    }
}
