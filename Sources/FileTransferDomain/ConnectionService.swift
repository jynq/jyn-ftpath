import Foundation
import RemoteFileSystem

public enum ConnectionError: Error, Hashable, Sendable {
    case passwordRequired
    case unknownHostKey(HostKey)
    case changedHostKey(trusted: HostKey, presented: HostKey)
    case keyFileUnavailable
}

public struct ConnectionService: Sendable {
    private let connector: any RemoteConnector
    private let secretStore: any SecretStore
    private let keyFileReader: any KeyFileReader
    private let serverStore: ServerStore
    private let hostKeyStore: HostKeyStore

    public init(
        connector: any RemoteConnector,
        secretStore: any SecretStore,
        keyFileReader: any KeyFileReader,
        serverStore: ServerStore,
        hostKeyStore: HostKeyStore
    ) {
        self.connector = connector
        self.secretStore = secretStore
        self.keyFileReader = keyFileReader
        self.serverStore = serverStore
        self.hostKeyStore = hostKeyStore
    }

    public func connect(
        to server: SavedServer, secret: String?, remembersSecret: Bool
    ) async throws -> any RemoteFileSystem {
        var server = server
        let secretIdentifier = server.secretIdentifier
        let typedSecret = secret.flatMap { $0.isEmpty ? nil : $0 }
        let secret = try typedSecret ?? secretStore.secret(for: secretIdentifier)
        let credential = try credential(for: &server, secret: secret)
        let fileSystem = try await openConnection(to: server, credential: credential)
        do {
            if !remembersSecret {
                try secretStore.removeSecret(for: secretIdentifier)
            } else if let typedSecret {
                try secretStore.setSecret(typedSecret, for: secretIdentifier)
            }
            try await serverStore.save(server)
        } catch {
            await fileSystem.disconnect()
            throw error
        }
        return fileSystem
    }

    public func reconnect(to server: SavedServer, secret: String?) async throws -> any RemoteFileSystem {
        var server = server
        let typedSecret = secret.flatMap { $0.isEmpty ? nil : $0 }
        let secret = try typedSecret ?? secretStore.secret(for: server.secretIdentifier)
        return try await openConnection(to: server, credential: credential(for: &server, secret: secret))
    }

    public func trust(_ hostKey: HostKey, for server: SavedServer) async throws {
        try await hostKeyStore.trust(hostKey, host: server.host, port: server.port)
    }

    public func forget(_ server: SavedServer) async throws {
        for kind in SecretIdentifier.Kind.allCases {
            try secretStore.removeSecret(for: SecretIdentifier(serverIdentifier: server.id, kind: kind))
        }
        try await serverStore.remove(server.id)
    }

    private func credential(
        for server: inout SavedServer, secret: String?
    ) throws -> ConnectionRequest.Credential {
        switch server.authentication {
        case .password:
            guard let secret else { throw ConnectionError.passwordRequired }
            return .password(secret)
        case .privateKey(var reference):
            guard let content = try? keyFileReader.readKeyFile(bookmark: reference.bookmark) else {
                throw ConnectionError.keyFileUnavailable
            }
            if let renewedBookmark = content.renewedBookmark {
                reference.bookmark = renewedBookmark
                server.authentication = .privateKey(reference)
            }
            return .privateKey(text: content.text, passphrase: secret)
        }
    }

    private func openConnection(
        to server: SavedServer, credential: ConnectionRequest.Credential
    ) async throws -> any RemoteFileSystem {
        let trustedKey = try await hostKeyStore.trustedKey(host: server.host, port: server.port)
        let presentedKey = PresentedHostKey()
        let request = ConnectionRequest(
            host: server.host, port: server.port, username: server.username, credential: credential
        )
        do {
            return try await connector.connect(request) { hostKey in
                presentedKey.set(hostKey)
                return hostKey == trustedKey
            }
        } catch RemoteFileError.hostKeyRejected {
            guard let presented = presentedKey.value else { throw RemoteFileError.hostKeyRejected }
            guard let trustedKey else { throw ConnectionError.unknownHostKey(presented) }
            throw ConnectionError.changedHostKey(trusted: trustedKey, presented: presented)
        }
    }
}

private final class PresentedHostKey: @unchecked Sendable {
    private let lock = NSLock()
    private var hostKey: HostKey?

    var value: HostKey? { lock.withLock { hostKey } }

    func set(_ newValue: HostKey) {
        lock.withLock { hostKey = newValue }
    }
}

public extension SavedServer {
    var secretIdentifier: SecretIdentifier {
        let kind: SecretIdentifier.Kind = authentication == .password ? .password : .passphrase
        return SecretIdentifier(serverIdentifier: id, kind: kind)
    }
}
