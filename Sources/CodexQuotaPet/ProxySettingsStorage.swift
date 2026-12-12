import Foundation
import Security
import CodexQuotaPetCore

/// Only store a reference in preferences for authenticated proxies.
enum ProxySettingsStorage {
    private static let referenceKey = "CodexQuotaPet.proxyReference"
    private static let service = "CodexQuotaPet.proxy"

    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: id]
    }

    static func restore(_ settings: AppSettings) throws -> AppSettings {
        guard let id = UserDefaults.standard.string(forKey: referenceKey) else { return settings }
        var request = query(id)
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let url = String(data: data, encoding: .utf8) else { throw StorageError.keychain }
        var restored = settings
        restored.proxyURL = url
        return restored
    }

    static func save(_ settings: AppSettings, key: String) throws {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: referenceKey)
        var stored = settings
        var reference: String?
        if settings.proxyURL.contains("@") {
            stored.proxyURL = ""
            if let previous, (try? restore(stored).proxyURL) == settings.proxyURL {
                reference = previous
            } else {
                let id = UUID().uuidString
                var request = query(id)
                request[kSecValueData as String] = Data(settings.proxyURL.utf8)
                guard SecItemAdd(request as CFDictionary, nil) == errSecSuccess else { throw StorageError.keychain }
                reference = id
            }
        }
        defaults.set(try JSONEncoder().encode(stored), forKey: key)
        defaults.set(reference, forKey: referenceKey)
        if let previous, previous != reference {
            SecItemDelete(query(previous) as CFDictionary)
        }
    }

    enum StorageError: LocalizedError {
        case keychain
        var errorDescription: String? { "无法访问代理凭据，请检查钥匙串权限后重试。" }
    }
}
