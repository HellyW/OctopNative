import SwiftUI
import UIKit

/// Particle-shatter delete effect: fragments of the deleted item
/// (text glyphs and small dots) burst outward and fade — the
/// "bubble breaks into dust" affordance, shared by every delete
/// scene in the app.
///
/// Usage: capture the row's global frame, then at the moment the
/// row is removed call `ParticleShatter.burst(text:icon:frame:tint:)`.
/// A single app-root overlay renders the particles, so the effect
/// survives the row's own removal from the list.
@MainActor
enum ParticleShatter {
    /// One burst session: what to shatter, where it was.
    struct Burst: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var icon: String?
        var frame: CGRect
        var tint: Color
    }

    static let duration: TimeInterval = 0.7

    static let controller = Controller()

    /// Fire a shatter burst at the given global frame. Each call
    /// replaces the previous burst — deletions are one-per-gesture.
    static func burst(
        text: String,
        icon: String? = nil,
        frame: CGRect,
        tint: Color = Theme.textSecondary
    ) {
        Haptics.medium()
        controller.fire(
            Burst(text: text, icon: icon, frame: frame, tint: tint)
        )
    }

    /// App-root overlay owner: holds the active burst and its clock.
    @MainActor
    final class Controller: ObservableObject {
        @Published private(set) var burst: Burst?
        @Published private(set) var progress: Double = 0

        func fire(_ newBurst: Burst) {
            // Reduce Motion: no particles at all — the haptic above is
            // the only feedback, matching the app-wide convention.
            guard !UIAccessibility.isReduceMotionEnabled else { return }
            burst = newBurst
            progress = 0
            withAnimation(.easeOut(duration: duration)) {
                progress = 1
            }
            Task { @MainActor in
                try? await Task.sleep(
                    nanoseconds: UInt64(duration * 1_100_000_000)
                )
                if burst == newBurst {
                    withAnimation(.none) {
                        burst = nil
                        progress = 0
                    }
                }
            }
        }
    }

    /// The overlay to mount once at the app root, above all tabs.
    /// Rendered in the global coordinate space so burst frames
    /// captured from any screen position land exactly where the
    /// deleted row was.
    struct Overlay: View {
        @ObservedObject private var controller = ParticleShatter.controller

        var body: some View {
            ZStack {
                if let burst = controller.burst {
                    ParticleField(progress: controller.progress, burst: burst)
                }
            }
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: .topLeading
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The particle field: leading text characters and small dots flying
/// out from the burst frame, fading as they go.
private struct ParticleField: View {
    var progress: Double
    var burst: ParticleShatter.Burst

    /// Deterministic pseudo-random per index so layout is stable
    /// across re-renders of the same burst.
    private func unit(_ n: Int) -> CGFloat {
        let x = sin(Double(n) * 12.9898) * 43758.5453
        return CGFloat(x - x.rounded())
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(Array(burst.text.prefix(6)).enumerated()), id: \.offset) { index, glyph in
                Text(String(glyph))
                    .font(Typography.secondary)
                    .foregroundStyle(burst.tint.opacity(0.7))
                    .position(
                        x: burst.frame.midX
                            + (unit(index * 3 + 1) * 2 - 1) * 90 * CGFloat(progress),
                        y: burst.frame.midY
                            + (unit(index * 3 + 2) * 2 - 1) * 70 * CGFloat(progress)
                            - 40 * CGFloat(progress)
                    )
                    .opacity(1 - progress)
                    .rotationEffect(
                        .degrees(Double(unit(index * 3 + 3) * 2 - 1) * 40 * progress)
                    )
            }
            ForEach(0..<10, id: \.self) { index in
                Circle()
                    .fill(burst.tint.opacity(0.5))
                    .frame(
                        width: 4 + abs(unit(index)) * 3,
                        height: 4 + abs(unit(index)) * 3
                    )
                    .position(
                        x: burst.frame.midX
                            + (unit(index * 7 + 1) * 2 - 1) * 130 * CGFloat(progress),
                        y: burst.frame.midY
                            + (unit(index * 7 + 2) * 2 - 1) * 100 * CGFloat(progress)
                            - 60 * CGFloat(progress)
                    )
                    .opacity((1 - progress) * 0.9)
            }
        }
    }
}
