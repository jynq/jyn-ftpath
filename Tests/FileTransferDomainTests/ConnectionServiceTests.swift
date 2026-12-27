import FileTransferDomain
import Foundation
import RemoteFileSystem
import RemoteFileSystemTesting
import Testing

private actor RequestLog {
    private(set) var requests: [ConnectionRequest] = []
    func append(_ request: ConnectionRequest) { requests.append(request) }
}

private struct FakeConnector: RemoteConnector {
    var hostKey = HostKey(openSSHPublicKey: "ssh-ed25519 AAAA", fingerprint: "SHA256:first")
    var failure: RemoteFileError?
    let log = RequestLog()

    func connect(
        _ request: ConnectionRequest, verifyHostKey: @escaping @Sendable (HostKey) -> Bool
    ) async throws -> any RemoteFileSystem {
        guard verifyHostKey(hostKey) else { throw RemoteFileError.hostKeyRejected }
        await log.append(request)
        if let failure { throw failure }
        return InMemoryFileSystem()
    }
}

private final class FakeSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [SecretIdentifier: String] = [:]

    func secret(for identifier: SecretIdentifier) -> String? { lock.withLock { secrets[identifier] } }
    func setSecret(_ secret: String, for identifier: SecretIdentifier) { lock.withLock { secrets[identifier] = secret } }
    func removeSecret(for identifier: SecretIdentifier) { _ = lock.withLock { secrets.removeValue(forKey: identifier) } }
}

private struct FakeKeyFileReader: KeyFileReader {
    var content: KeyFileContent? = KeyFileContent(text: "key text")

    func readKeyFile(bookmark: Data) throws -> KeyFileContent {
        guard let content else { throw CocoaError(.fileNoSuchFile) }
        return content
    }
}

@Suite struct ConnectionServiceTests {
    private let secretStore = FakeSecretStore()
    private let serverStore = ServerStore(file: temporaryFile())
    private let hostKeyStore = HostKeyStore(file: temporaryFile())
    private let connector = FakeConnector()
    private let passwordServer = SavedServer(host: "example.com", username: "deploy", authentication: .password)
    private let keyServer = SavedServer(
        host: "example.com",
        username: "deploy",
        authentication: .privateKey(KeyFileReference(fileName: "id", bookmark: Data([1])))
    )

    private func service(
        connector: FakeConnector? = nil, keyFileReader: FakeKeyFileReader = FakeKeyFileReader()
    ) -> ConnectionService {
        ConnectionService(
            connector: connector ?? self.connector,
            secretStore: secretStore,
            keyFileReader: keyFileReader,
            serverStore: serverStore,
            hostKeyStore: hostKeyStore
        )
    }

    private func trustServer() async throws {
        try await hostKeyStore.trust(connector.hostKey, host: "example.com", port: 22)
    }

    @Test func asksBeforeTrustingNewServer() async throws {
        await #expect(throws: ConnectionError.unknownHostKey(connector.hostKey)) {
            try await service().connect(to: passwordServer, secret: "secret", remembersSecret: true)
        }
        #expect(await connector.log.requests.isEmpty)
        #expect(try await serverStore.servers().isEmpty)
    }

    @Test func connectsAfterUserTrustsServer() async throws {
        try await service().trust(connector.hostKey, for: passwordServer)
        let fileSystem = try await service().connect(to: passwordServer, secret: "secret", remembersSecret: false)
        #expect(try await fileSystem.list(at: .root).isEmpty)
    }

    @Test func blocksServerWhoseKeyChanged() async throws {
        try await trustServer()
        let otherKey = HostKey(openSSHPublicKey: "ssh-ed25519 BBBB", fingerprint: "SHA256:second")
        let changedConnector = FakeConnector(hostKey: otherKey)
        await #expect(throws: ConnectionError.changedHostKey(trusted: connector.hostKey, presented: otherKey)) {
            try await service(connector: changedConnector).connect(to: passwordServer, secret: "secret", remembersSecret: true)
        }
        #expect(await changedConnector.log.requests.isEmpty)
    }

    @Test func reconnectsWithRememberedPassword() async throws {
        try await trustServer()
        _ = try await service().connect(to: passwordServer, secret: "secret", remembersSecret: true)
        let restored = try #require(try await serverStore.servers().first)
        _ = try await service().connect(to: restored, secret: nil, remembersSecret: true)
        #expect(await connector.log.requests.last?.credential == .password("secret"))
    }

    @Test func reconnectsWithTypedPasswordWithoutStoringIt() async throws {
        try await trustServer()
        _ = try await service().reconnect(to: passwordServer, secret: "secret")
        #expect(await connector.log.requests.last?.credential == .password("secret"))
        #expect(try await serverStore.servers().isEmpty)
        await #expect(throws: ConnectionError.passwordRequired) {
            try await service().reconnect(to: passwordServer, secret: "")
        }
    }

    @Test func removesPasswordWhenUserStopsRememberingIt() async throws {
        try await trustServer()
        _ = try await service().connect(to: passwordServer, secret: "secret", remembersSecret: true)
        _ = try await service().connect(to: passwordServer, secret: nil, remembersSecret: false)
        await #expect(throws: ConnectionError.passwordRequired) {
            try await service().connect(to: passwordServer, secret: "", remembersSecret: true)
        }
    }

    @Test func keepsNothingWhenLoginFails() async throws {
        try await trustServer()
        let failing = FakeConnector(failure: .authenticationFailed)
        await #expect(throws: RemoteFileError.authenticationFailed) {
            try await service(connector: failing).connect(to: passwordServer, secret: "wrong", remembersSecret: true)
        }
        #expect(secretStore.secret(for: SecretIdentifier(serverIdentifier: passwordServer.id, kind: .password)) == nil)
        #expect(try await serverStore.servers().isEmpty)
    }

    @Test func sendsKeyWithPassphraseAndWithout() async throws {
        try await trustServer()
        _ = try await service().connect(to: keyServer, secret: "", remembersSecret: true)
        #expect(await connector.log.requests.last?.credential == .privateKey(text: "key text", passphrase: nil))
        _ = try await service().connect(to: keyServer, secret: "phrase", remembersSecret: true)
        _ = try await service().connect(to: keyServer, secret: nil, remembersSecret: true)
        #expect(await connector.log.requests.last?.credential == .privateKey(text: "key text", passphrase: "phrase"))
    }

    @Test func savesRenewedBookmark() async throws {
        try await trustServer()
        let reader = FakeKeyFileReader(content: KeyFileContent(text: "key text", renewedBookmark: Data([2])))
        _ = try await service(keyFileReader: reader).connect(to: keyServer, secret: nil, remembersSecret: true)
        #expect(try await serverStore.servers().first?.authentication
            == .privateKey(KeyFileReference(fileName: "id", bookmark: Data([2]))))
    }

    @Test func reportsMissingKeyFile() async throws {
        await #expect(throws: ConnectionError.keyFileUnavailable) {
            try await service(keyFileReader: FakeKeyFileReader(content: nil))
                .connect(to: keyServer, secret: nil, remembersSecret: true)
        }
    }

    @Test func forgetsServerWithItsSecret() async throws {
        try await trustServer()
        _ = try await service().connect(to: passwordServer, secret: "secret", remembersSecret: true)
        try await service().forget(passwordServer)
        #expect(try await serverStore.servers().isEmpty)
        #expect(secretStore.secret(for: SecretIdentifier(serverIdentifier: passwordServer.id, kind: .password)) == nil)
    }
}
