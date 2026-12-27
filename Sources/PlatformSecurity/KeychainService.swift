#if canImport(Security)
import FileTransferDomain
import Foundation
import Security

public struct KeychainError: Error, Hashable, Sendable {
    public let status: OSStatus
}

public struct KeychainService: SecretStore {
    public enum Storage: Sendable {
        case dataProtection
        case loginKeychain
    }

    private let service: String
    private let storage: Storage

    public init(service: String, storage: Storage) {
        self.service = service
        self.storage = storage
    }

    public func secret(for identifier: SecretIdentifier) throws -> String? {
        var query = query(for: identifier)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
    }

    public func setSecret(_ secret: String, for identifier: SecretIdentifier) throws {
        let query = query(for: identifier)
        let data = Data(secret.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else { return try check(status) }
        var attributes = query
        attributes[kSecValueData] = data
        if storage == .dataProtection { attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly }
        try check(SecItemAdd(attributes as CFDictionary, nil))
    }

    public func removeSecret(for identifier: SecretIdentifier) throws {
        let status = SecItemDelete(query(for: identifier) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func query(for identifier: SecretIdentifier) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: "\(identifier.serverIdentifier.uuidString).\(identifier.kind.rawValue)",
            kSecUseDataProtectionKeychain: storage == .dataProtection,
        ]
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}
#endif
