import Foundation
import Security

/// Use macOS's local login keychain, without sync or an access-group entitlement.
/// Security calls may prompt or block, so they are not made on the main actor.
actor LocalKeychainStore {
    private let service: String
    private let label: String
    private let inMemoryOnly: Bool
    private var fixturePasswords: [UUID: String] = [:]

    init(service: String, label: String, inMemoryOnly: Bool = false) {
        self.service = service
        self.label = label
        self.inMemoryOnly = inMemoryOnly
    }

    func value(for id: UUID) throws -> String? {
        if inMemoryOnly { return fixturePasswords[id] }
        var query = item(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.unavailable }
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else { throw Failure.unavailable }
        return password
    }

    func save(_ password: String, for id: UUID) throws {
        if inMemoryOnly { fixturePasswords[id] = password; return }
        let query = item(id)
        let secret = [kSecValueData as String: Data(password.utf8)]
        var status = SecItemUpdate(query as CFDictionary, secret as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = secret[kSecValueData as String]
            attributes[kSecAttrLabel as String] = label
            status = SecItemAdd(attributes as CFDictionary, nil)
            if status == errSecDuplicateItem { status = SecItemUpdate(query as CFDictionary, secret as CFDictionary) }
        }
        guard status == errSecSuccess else { throw Failure.unavailable }
    }

    func forget(_ id: UUID) throws {
        if inMemoryOnly { fixturePasswords.removeValue(forKey: id); return }
        let status = SecItemDelete(item(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
    }

    private func item(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString]
    }

    nonisolated enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? {
#if os(macOS)
            "无法访问钥匙串。请检查 macOS 的钥匙串权限，或改用手动登录。"
#else
            "无法访问钥匙串，请改用手动登录。"
#endif
        }
    }
}
