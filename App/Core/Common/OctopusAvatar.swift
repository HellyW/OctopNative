import SwiftUI
import UIKit

/// Bundled octopus avatar catalogue (36 styles, 256×256 PNG in
/// App/Resources/Avatars, decoded from .b64 siblings in CI).
///
/// Avatar priority rule (applies everywhere via `AvatarView`):
/// 1. server avatar (`avatar_url` / expert icon) — server semantics
///    are never overridden by a local choice;
/// 2. local octopus choice (user) / hash-assigned skin (expert);
/// 3. first-character placeholder tile.
enum OctopusAvatarCatalog {
    static let defaultID = "classic"

    struct Group: Equatable {
        var title: String
        var ids: [String]
    }

    static let groups: [Group] = [
        Group(title: "节日与帽子", ids: [
            "classic", "christmas", "new-year", "halloween", "birthday",
            "chef", "astronaut", "pirate", "scholar", "dj", "winter",
            "summer",
        ]),
        Group(title: "皮肤与人设", ids: [
            "mint", "lavender-spots", "sky-blue", "sunny-yellow", "robot",
            "ghost", "ninja", "king", "flower", "barista", "detective",
            "sleepy",
        ]),
        Group(title: "中国风", ids: [
            "lion-dance", "god-of-wealth", "hanfu", "peking-opera",
            "kung-fu", "tai-chi", "porcelain", "ink-wash", "paper-cut",
            "mid-autumn", "zongzi", "tea-master",
        ]),
    ]

    static var allIDs: [String] { groups.flatMap { $0.ids } }

    /// Skin/persona group — the pool experts are hash-assigned from.
    static var skinIDs: [String] { groups[1].ids }

    static let displayNames: [String: String] = [
        "classic": "经典", "christmas": "圣诞", "new-year": "新年",
        "halloween": "万圣节", "birthday": "生日", "chef": "厨师",
        "astronaut": "宇航员", "pirate": "海盗", "scholar": "学者",
        "dj": "DJ", "winter": "冬日", "summer": "夏日",
        "mint": "薄荷", "lavender-spots": "薰衣草", "sky-blue": "天蓝",
        "sunny-yellow": "明黄", "robot": "机器人", "ghost": "幽灵",
        "ninja": "忍者", "king": "国王", "flower": "花朵",
        "barista": "咖啡师", "detective": "侦探", "sleepy": "困困",
        "lion-dance": "舞狮", "god-of-wealth": "财神", "hanfu": "汉服",
        "peking-opera": "京剧", "kung-fu": "功夫", "tai-chi": "太极",
        "porcelain": "青花瓷", "ink-wash": "水墨", "paper-cut": "剪纸",
        "mid-autumn": "中秋", "zongzi": "粽子", "tea-master": "茶师",
    ]

    static func displayName(for id: String) -> String {
        displayNames[id] ?? id
    }

    /// Bundled resource name for a catalogue id.
    static func resourceName(for id: String) -> String {
        "octop-" + id
    }

    /// Unknown / stale stored ids fall back to the default style.
    static func resolve(_ storedID: String?) -> String {
        guard let storedID, allIDs.contains(storedID) else {
            return defaultID
        }
        return storedID
    }

    /// Stable expert assignment: djb2 over the expert id picks one
    /// skin style; the same expert always gets the same octopus,
    /// across launches and devices (no stored state).
    static func assignedID(forExpertID expertID: String?) -> String {
        guard let expertID, !expertID.isEmpty else { return defaultID }
        var hash: UInt64 = 5381
        for byte in expertID.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return skinIDs[Int(hash % UInt64(skinIDs.count))]
    }

    /// Per-account persistence key. Scope is profile id + username
    /// (same isolation idea as the cache/capability keys): switching
    /// channel keeps the choice, switching account/server does not
    /// leak it. Logout keeps the value, so re-login restores it.
    static func storageKey(scope: String) -> String {
        "octopusAvatar.v1." + scope
    }

    static func scope(profileID: String?, username: String?) -> String {
        let profile = (profileID?.isEmpty == false) ? profileID! : "default"
        let user = (username?.isEmpty == false) ? username! : "anonymous"
        return profile + "." + user
    }
}

/// User's locally chosen octopus avatar. Local-only preference:
/// never uploaded, never replaces a server avatar (see priority
/// rule on `OctopusAvatarCatalog`). Main-thread only: every caller
/// is a SwiftUI view lifecycle/task.
final class OctopusAvatarStore: ObservableObject {
    static let shared = OctopusAvatarStore()

    @Published private(set) var selectedID: String =
        OctopusAvatarCatalog.defaultID
    private var scope = ""

    private init() {}

    /// Bind to the signed-in account and load its saved choice.
    /// Safe to call repeatedly (settings/account/picker appear).
    func configure(scope: String) {
        guard scope != self.scope else { return }
        self.scope = scope
        let stored = UserDefaults.standard.string(
            forKey: OctopusAvatarCatalog.storageKey(scope: scope))
        selectedID = OctopusAvatarCatalog.resolve(stored)
    }

    func select(_ id: String) {
        let resolved = OctopusAvatarCatalog.resolve(id)
        selectedID = resolved
        guard !scope.isEmpty else { return }
        UserDefaults.standard.set(
            resolved,
            forKey: OctopusAvatarCatalog.storageKey(scope: scope))
    }
}

/// Bundled octopus image with rounded corners; falls back to a
/// neutral tile if the resource is missing (should not happen —
/// CI decodes every .b64 — but never crash or blank-crash layout).
struct OctopusAvatarImage: View {
    var id: String
    var size: CGFloat
    var cornerRadius: CGFloat

    var body: some View {
        Group {
            if let image = UIImage(
                named: OctopusAvatarCatalog.resourceName(for: id)) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Theme.fill
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(
            cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }
}
