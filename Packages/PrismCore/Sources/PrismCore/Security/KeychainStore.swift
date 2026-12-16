#if os(macOS)
import CryptoKit
#endif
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
        #if os(macOS)
        if status == errSecMissingEntitlement {
            try saveLocalDevFallback(data, account: account)
            return
        }
        #endif
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        #if os(macOS)
        deleteLocalDevFallback(account: account)
        #endif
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
        #if os(macOS)
        if status == errSecMissingEntitlement || status == errSecItemNotFound {
            return loadLocalDevFallback(account: account)
        }
        #endif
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
        #if os(macOS)
        if status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement {
            deleteLocalDevFallback(account: account)
            return
        }
        #endif
        guard status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    #if os(macOS)
    private func localDevFallbackURL(account: String) -> URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("PrismPlay/DevCredentials", isDirectory: true)
        let digest = SHA256.hash(data: Data("\(service):\(account)".utf8))
        let filename = digest.map { String(format: "%02x", $0) }.joined() + ".bin"
        return dir.appendingPathComponent(filename, isDirectory: false)
    }

    private func saveLocalDevFallback(_ data: Data, account: String) throws {
        guard let url = localDevFallbackURL(account: account) else {
            throw KeychainError.unexpectedStatus(errSecMissingEntitlement)
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func loadLocalDevFallback(account: String) -> Data? {
        guard let url = localDevFallbackURL(account: account) else { return nil }
        return try? Data(contentsOf: url)
    }

    private func deleteLocalDevFallback(account: String) {
        guard let url = localDevFallbackURL(account: account) else { return }
        try? FileManager.default.removeItem(at: url)
    }
    #endif
}
