import Foundation

/// Avatar upload / sync contract (Octop 1.0.3, verified):
/// - `POST /api/auth/me/avatar` multipart field `file`, 201
///   `{avatar_url: "/api/users/{id}/avatar?v=<updated_at>"}`
/// - `DELETE /api/auth/me/avatar`, 204
/// - `PATCH /api/auth/me {avatar_icon}` DELETES an uploaded avatar,
///   so octopus choices are synced by uploading the bundled PNG
///   through the same POST, never via `avatar_icon`.
/// - ≤5 MiB; server sniffs PNG/JPEG/WebP/GIF; 413
///   `AVATAR_TOO_LARGE`, 400 `AVATAR_INVALID`.
///
/// Sync rule: the user's last explicit choice wins and is synced
/// to the server — uploading a custom photo or tapping an octopus
/// both overwrite the server avatar. On launch the server
/// `avatar_url` is what displays. Old servers without the route
/// (404/405) degrade to on-device storage only.
enum AvatarSync {
    static let uploadPath = "/api/auth/me/avatar"
    static let uploadFieldName = "file"
    static let customFilename = "avatar.jpg"
    static let customMimeType = "image/jpeg"
    static let octopusMimeType = "image/png"
    static let maxUploadBytes = 5 * 1024 * 1024

    nonisolated static func octopusFilename(id: String) -> String {
        "octop-" + id + ".png"
    }

    /// What an upload/delete attempt means for the UI.
    enum Failure: Equatable {
        /// 413 / AVATAR_TOO_LARGE.
        case tooLarge
        /// 400 / AVATAR_INVALID.
        case invalid
        /// 404/405 — old server without the avatar route;
        /// caller degrades to local-only storage.
        case unsupported
        /// Transport failure (status 0).
        case network
        /// Anything else, with a displayable message.
        case other(String)

        var toastText: String {
            switch self {
            case .tooLarge:
                return "头像文件过大（上限 5MB），请换一张图片"
            case .invalid:
                return "图片格式不受支持，请换一张图片"
            case .unsupported:
                return "当前服务端不支持上传，已保存在本机"
            case .network:
                return "网络异常，头像未更新，请重试"
            case .other(let message):
                return message
            }
        }
    }

    nonisolated static func classify(_ error: APIError) -> Failure {
        if error.isMissingEndpoint { return .unsupported }
        if error.status == 413 || error.code == "AVATAR_TOO_LARGE" {
            return .tooLarge
        }
        if error.status == 400 || error.code == "AVATAR_INVALID" {
            return .invalid
        }
        if error.status == 0 { return .network }
        return .other(error.displayMessage)
    }

    /// Display priority after a choice has been synced (or degraded
    /// to local storage on an old server):
    /// server avatar > local custom photo > local octopus > initial.
    /// The local custom photo only exists when the server could not
    /// accept the upload, in which case there is normally no server
    /// avatar to compete with it.
    enum Source: Equatable {
        case server
        case localCustom
        case localOctopus
        case initial
    }

    nonisolated static func source(
        serverAvatarURL: String?,
        hasLocalCustom: Bool,
        hasLocalOctopus: Bool
    ) -> Source {
        if let serverAvatarURL, !serverAvatarURL.isEmpty {
            return .server
        }
        if hasLocalCustom { return .localCustom }
        if hasLocalOctopus { return .localOctopus }
        return .initial
    }

    /// On-disk filename for a locally degraded custom avatar,
    /// isolated per account scope (profile + username).
    nonisolated static func localCustomFilename(scope: String) -> String {
        let sanitized = scope.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) {
                return Character(scalar)
            }
            return "_"
        }
        return "avatar-custom-" + String(sanitized) + ".jpg"
    }
}

/// `POST /api/auth/me/avatar` 201 body. The `?v=` in the URL is
/// the cache-buster; keep the string verbatim.
struct AvatarUploadResponse: Decodable, Sendable {
    var avatarURL: String?

    private enum CodingKeys: String, CodingKey {
        case avatarURL = "avatar_url"
    }
}
