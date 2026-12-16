import Foundation
import Security
import Synchronization

public enum KeychainError: Error, LocalizedError, Sendable {
    case unexpectedStatus(OSStatus)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case let .unexpectedStatus(status):
            "Keychain operation failed with OSStatus \(status)."
        case .encodingFailed:
            "Failed to encode value for Keychain storage."
        }
    }
}

private final class EphemeralKeychainBacking: Sendable {
    private let storage = Mutex<[String: Data]>([:])

    func save(_ data: Data, account: String) {
        storage.withLock { $0[account] = data }
    }

    func load(account: String) -> Data? {
        storage.withLock { $0[account] }
    }

    func delete(account: String) {
        _ = storage.withLock { $0.removeValue(forKey: account) }
    }
}

public struct KeychainStore: Sendable {
    public let service: String
    private let ephemeral: EphemeralKeychainBacking?

    public init(service: String = "org.prismplay.credentials") {
        self.service = service
        self.ephemeral = nil
    }

    private init(service: String, ephemeral: EphemeralKeychainBacking) {
        self.service = service
        self.ephemeral = ephemeral
    }

    public static func inMemory(service: String = "org.prismplay.tests") -> KeychainStore {
        KeychainStore(service: service, ephemeral: EphemeralKeychainBacking())
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    public func save(_ data: Data, account: String) throws {
        if let ephemeral {
            ephemeral.save(data, account: account)
            return
        }
        let baseQuery = baseQuery(account: account)
        SecItemDelete(baseQuery as CFDictionary)

        var insertQuery = baseQuery
        insertQuery[kSecValueData as String] = data
        insertQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = SecItemAdd(insertQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    public func saveCodable<T: Encodable>(_ value: T, account: String) throws {
        let data = try JSONEncoder().encode(value)
        try save(data, account: account)
    }

    public func load(account: String) throws -> Data? {
        if let ephemeral {
            return ephemeral.load(account: account)
        }
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound || status == errSecMissingEntitlement {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        return item as? Data
    }

    public func loadCodable<T: Decodable>(_ type: T.Type, account: String) throws -> T? {
        guard let data = try load(account: account) else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }

    public func delete(account: String) throws {
        if let ephemeral {
            ephemeral.delete(account: account)
            return
        }
        let query = baseQuery(account: account)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
