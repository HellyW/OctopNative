import SwiftUI

/// Expert / user avatar: remote icon when available, otherwise the
/// first character on an accent tile (WeChat-style rounded square).
/// One implementation for the conversation list, expert detail,
/// settings header and the call screen.
struct AvatarView: View {
    var name: String
    var imageURL: URL?
    var size: CGFloat = 48
    var cornerRadius: CGFloat = Theme.radiusS

    var body: some View {
        Group {
            if let imageURL {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        initialTile
                    }
                }
            } else {
                initialTile
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }

    private var initialTile: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Theme.accent.opacity(0.85))
            .overlay {
                Text(String(name.prefix(1)))
                    .font(size >= 72 ? .largeTitle.bold() : .title3.bold())
                    .foregroundStyle(.white)
            }
    }
}

/// Unread count capsule (99+ cap), shared by list rows.
struct UnreadBadge: View {
    var count: Int

    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : String(count))
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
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
}
