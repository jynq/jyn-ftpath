import Foundation
import RemoteFileSystem

public struct HostKey: Codable, Hashable, Sendable {
    public let openSSHPublicKey: String
    public let fingerprint: String

    public init(openSSHPublicKey: String, fingerprint: String) {
        self.openSSHPublicKey = openSSHPublicKey
        self.fingerprint = fingerprint
    }
}

public struct ConnectionRequest: Hashable, Sendable {
    public enum Credential: Hashable, Sendable {
        case password(String)
        case privateKey(text: String, passphrase: String?)
    }

    public let host: String
    public let port: Int
    public let username: String
    public let credential: Credential

    public init(host: String, port: Int, username: String, credential: Credential) {
        self.host = host
        self.port = port
        self.username = username
        self.credential = credential
    }
}

public protocol RemoteConnector: Sendable {
    func connect(
        _ request: ConnectionRequest,
        verifyHostKey: @escaping @Sendable (HostKey) -> Bool
    ) async throws -> any RemoteFileSystem
}

public struct SecretIdentifier: Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case password
        case passphrase
    }

    public let serverIdentifier: UUID
    public let kind: Kind

    public init(serverIdentifier: UUID, kind: Kind) {
        self.serverIdentifier = serverIdentifier
        self.kind = kind
    }
}

public protocol SecretStore: Sendable {
    func secret(for identifier: SecretIdentifier) throws -> String?
    func setSecret(_ secret: String, for identifier: SecretIdentifier) throws
    func removeSecret(for identifier: SecretIdentifier) throws
}

public struct KeyFileContent: Hashable, Sendable {
    public let text: String
    public let renewedBookmark: Data?

    public init(text: String, renewedBookmark: Data? = nil) {
        self.text = text
        self.renewedBookmark = renewedBookmark
    }
}

public protocol KeyFileReader: Sendable {
    func readKeyFile(bookmark: Data) throws -> KeyFileContent
}
