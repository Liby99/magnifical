import Foundation
import Security

/// Device-only. No access token is persisted. Keep selections with credentials so
/// a failed Keychain update cannot enable sync for the wrong account or calendar.
struct ProviderConnection: Codable, Sendable, Identifiable {
    let id: String
    let registration: ProviderRegistration
    let label: String
    var refreshToken: String
    /// Opaque calendar IDs and labels retain the ability to remove a revoked source.
    var selected: [String: String]
}

protocol ProviderVault: Sendable {
    func read(scope: String) async throws -> [ProviderConnection]
    func write(_ connections: [ProviderConnection], scope: String) async throws
}

/// Serialize the blocking Security calls outside the main actor. Never fall back
/// to weaker storage for unsigned shells or locked devices.
actor ProviderKeychain: ProviderVault {
    static let shared = ProviderKeychain()

    private func match(_ scope: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.magnifical.calendar.provider-sessions.v1",
            kSecAttrAccount as String: scope,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func read(scope: String) throws -> [ProviderConnection] {
        var query = match(scope)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var output: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &output)
        if status == errSecMissingEntitlement {
            throw ProviderFailure.entitlement
        }
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess, let data = output as? Data,
              let connections = try? JSONDecoder().decode([ProviderConnection].self, from: data) else {
            throw ProviderFailure.keychain
        }
        return connections
    }

    func write(_ connections: [ProviderConnection], scope: String) throws {
        let query = match(scope)
        if connections.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw ProviderFailure.keychain }
            return
        }
        let fields: [String: Any] = try [
            kSecValueData as String: JSONEncoder().encode(connections),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecMissingEntitlement {
            throw ProviderFailure.entitlement
        }
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        if status == errSecMissingEntitlement {
            throw ProviderFailure.entitlement
        }
        guard status == errSecSuccess else { throw ProviderFailure.keychain }
    }
}
