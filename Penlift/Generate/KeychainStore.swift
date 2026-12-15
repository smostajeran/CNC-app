import Foundation
import Security

/// Where Generate keeps the Anthropic API key. The key is read only at the moment a
/// request is sent, and is never written to a file, a preference or a log.
protocol GenerateKeyStore {
    func read() -> String?
    /// False when the key could not be stored.
    func save(_ key: String) -> Bool
    func remove()
}

/// The key as a password item in the user's keychain.
struct KeychainKeyStore: GenerateKeyStore {
    private let service = "ae.one52.penlift.generate"
    private let account = "anthropic-api-key"

    private var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func read() -> String? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let data = found as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    func save(_ key: String) -> Bool {
        let data = Data(key.utf8)
        let status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var added = item
        added[kSecValueData as String] = data
        added[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(added as CFDictionary, nil) == errSecSuccess
    }

    func remove() {
        SecItemDelete(item as CFDictionary)
    }
}

/// A key held in memory only, for the fixtures and the rehearsal.
final class MemoryKeyStore: GenerateKeyStore {
    private var key: String?

    init(key: String? = nil) {
        self.key = key
    }

    func read() -> String? { key }

    func save(_ key: String) -> Bool {
        self.key = key
        return true
    }

    func remove() {
        key = nil
    }
}
