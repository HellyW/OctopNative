import SwiftUI
import UIKit

/// Stable placeholder colour pair for an identity, hashed from its id
/// (djb2 over UTF-8) so the same expert always lands on the same
/// harmonious wash. Six indigo-adjacent families; dark mode gets its
/// own deeper pair, not an inversion.
enum AvatarPalette {
    static func color(for id: String) -> (bg: Color, fg: Color) {
        var hash: UInt64 = 5381
        for byte in id.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        let palettes: [(lightBg: Int, lightFg: Int, darkBg: Int, darkFg: Int)] = [
            (0xE9E9FB, 0x4646C0, 0x2B2B4F, 0xABABF2), // indigo
            (0xE1EDFB, 0x2E62B6, 0x20334C, 0x8CBAF0), // blue
            (0xDFF1EE, 0x1E7568, 0x1D3734, 0x79C6BB), // teal
            (0xEFE8FA, 0x7747BC, 0x322A4A, 0xBC9BE9), // violet
            (0xF9E8ED, 0xAC4469, 0x432A36, 0xE592AC), // rose
            (0xF9EFE0, 0x9C6B18, 0x40321D, 0xD9AC67), // amber
        ]
        let p = palettes[Int(hash % UInt64(palettes.count))]
        return (
            bg: Theme.dynamic(light: p.lightBg, dark: p.darkBg),
            fg: Theme.dynamic(light: p.lightFg, dark: p.darkFg)
        )
    }
}

/// Expert / user avatar: remote icon when available, otherwise the
/// first character on a hashed wash tile (WeChat-style rounded
/// square, 28% of the edge). One implementation for the conversation
/// list, expert detail, settings header and the call screen — the
/// same identity keeps the same colour everywhere.
struct AvatarView: View {
    var name: String
    var id: String?
    var imageURL: URL?
    /// Bundled octopus style shown when there is no server avatar
    /// (user's local choice / expert's hash-assigned skin).
    var octopusID: String?
    /// On-device custom photo, only when an old server could not
    /// accept the upload. Callers resolve `AvatarSync.source` and
    /// pass exactly one of imageURL / localImage / octopusID as
    /// the winner; the order below is just a safety net.
    var localImage: UIImage?
    var size: CGFloat = 48
    /// nil → rounded square at 28% of the edge; pass `size / 2` for
    /// circular contexts (call screen).
    var cornerRadius: CGFloat?

    private var effectiveRadius: CGFloat {
        cornerRadius ?? size * 0.28
    }

    var body: some View {
        Group {
            if let imageURL {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        fallbackTile
                    }
                }
            } else {
                fallbackTile
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(
            cornerRadius: effectiveRadius, style: .continuous))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var fallbackTile: some View {
        if let localImage {
            Image(uiImage: localImage)
                .resizable()
                .scaledToFill()
        } else if let octopusID {
            OctopusAvatarImage(
                id: octopusID, size: size, cornerRadius: effectiveRadius)
        } else {
            initialTile
        }
    }

    private var initialTile: some View {
        let colors = AvatarPalette.color(for: id ?? name)
        return RoundedRectangle(
            cornerRadius: effectiveRadius, style: .continuous)
            .fill(colors.bg)
            .overlay {
                Text(String(name.prefix(1)))
                    .font(.system(
                        size: size * 0.42, weight: .semibold))
                    .foregroundStyle(colors.fg)
            }
            .overlay {
                RoundedRectangle(
                    cornerRadius: effectiveRadius, style: .continuous)
                    .strokeBorder(Theme.borderSubtle, lineWidth: 1)
            }
    }
}

/// Expert avatar with a single rule everywhere it appears: an
/// expert-configured avatar (server icon) wins; without one the
/// default animated octopus clip plays (Reduce Motion falls back to
/// the static octopus skin inside AnimatedAvatarView).
struct AgentAvatarView: View {
    @EnvironmentObject private var session: AppSession

    var agent: AgentSummary
    var size: CGFloat
    var mood: AvatarMood = .idle

    var body: some View {
        if let iconPath = agent.iconURL,
           let url = session.api?.absoluteURL(serverRelativePath: iconPath) {
            AvatarView(
                name: agent.name,
                id: agent.agentId,
                imageURL: url,
                octopusID: OctopusAvatarCatalog.assignedID(
                    forExpertID: agent.agentId),
                // Circular, matching the animated clip's silhouette so
                // switching sources never changes the outline.
                size: size,
                cornerRadius: size / 2
            )
        } else {
            AnimatedAvatarView(
                mood: mood,
                fallbackName: agent.name,
                fallbackID: agent.agentId,
                fallbackImageURL: nil,
                size: size
            )
        }
    }
}

/// Unread count capsule (99+ cap), shared by list rows.
struct UnreadBadge: View {
    var count: Int

    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : String(count))
                .font(Typography.micro.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.textInverse)
                .padding(.horizontal, count > 9 ? 6 : 5)
                .frame(minWidth: 18, minHeight: 18)
                .background(Theme.badge, in: Capsule())
                .accessibilityLabel("\(count) 条未读")
        }
    }
}

/// WeChat-style list timestamp: today HH:mm, yesterday 昨天,
/// this year M月d日, older yyyy/M/d. Formatters are cached — the
/// previous per-row allocation ran on every list render.
enum ChatTimeFormatter {
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    private static let yearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/M/d"
        return formatter
    }()

    static func string(from date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return timeFormatter.string(from: date)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天"
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return dayFormatter.string(from: date)
        }
        return yearFormatter.string(from: date)
    }

    /// "今天 09:30" style separator stamp for the chat stream.
    static func separatorString(from date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return "今天 " + timeFormatter.string(from: date)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天 " + timeFormatter.string(from: date)
        }
        return dayFormatter.string(from: date) + " " + timeFormatter.string(from: date)
    }
}
