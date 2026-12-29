import Foundation
import Security

/// Minimal Keychain wrapper for the session token and server configuration.
/// Values never leave the device except to the user-configured server.
enum KeychainStore {
    private static let service = "com.hellyw.octopnative"

    enum Key: String {
        case accessToken = "access_token"
        case baseURL = "base_url"
        case username = "username"
        case cachedUser = "cached_user"
        /// User's own DashScope key for voice calls; never leaves the
        /// device except to DashScope itself.
        case dashscopeKey = "dashscope_key"
        case callEndpoint = "voice_call_endpoint"
    }

    static func save(_ value: String, for key: Key) {
        guard let data = value.data(using: .utf8) else { return }
        delete(key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load(_ key: Key) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    static func delete(_ key: Key) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
