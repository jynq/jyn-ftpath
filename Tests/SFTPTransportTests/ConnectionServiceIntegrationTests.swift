import FileTransferDomain
import Foundation
import SFTPTransport
import Testing

private struct EmptySecretStore: SecretStore {
    func secret(for identifier: SecretIdentifier) -> String? { nil }
    func setSecret(_ secret: String, for identifier: SecretIdentifier) {}
    func removeSecret(for identifier: SecretIdentifier) {}
}

private struct PlainKeyFileReader: KeyFileReader {
    func readKeyFile(bookmark: Data) -> KeyFileContent {
        KeyFileContent(text: String(decoding: bookmark, as: UTF8.self))
    }
}

@Suite struct ConnectionServiceIntegrationTests {
    @Test func blocksRealServerAfterItsKeyIsReplaced() async throws {
        let key = try await GeneratedKey(type: "ed25519")
        let first = try await OpenSSHTestServer(authorizedKeys: [key.publicKeyText])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = ConnectionService(
            connector: SFTPConnector(),
            secretStore: EmptySecretStore(),
            keyFileReader: PlainKeyFileReader(),
            serverStore: ServerStore(file: directory.appendingPathComponent("servers.json")),
            hostKeyStore: HostKeyStore(file: directory.appendingPathComponent("hostKeys.json"))
        )
        let server = SavedServer(
            host: "127.0.0.1",
            port: first.port,
            username: NSUserName(),
            authentication: .privateKey(KeyFileReference(fileName: "key", bookmark: Data(key.privateKeyText.utf8)))
        )

        let unknown = await #expect(throws: ConnectionError.self) {
            try await service.connect(to: server, secret: nil, remembersSecret: false)
        }
        guard case .unknownHostKey(let trusted) = unknown else {
            first.stop()
            Issue.record("\(String(describing: unknown))")
            return
        }
        #expect(trusted.fingerprint == first.hostKeyFingerprint)
        try await service.trust(trusted, for: server)
        await (try service.connect(to: server, secret: nil, remembersSecret: false)).disconnect()
        first.stop()

        let second = try await OpenSSHTestServer(authorizedKeys: [key.publicKeyText], port: first.port)
        defer { second.stop() }
        let changed = await #expect(throws: ConnectionError.self) {
            try await service.connect(to: server, secret: nil, remembersSecret: false)
        }
        guard case .changedHostKey(trusted, let presented) = changed else {
            Issue.record("\(String(describing: changed))")
            return
        }
        #expect(presented.fingerprint == second.hostKeyFingerprint)
    }
}
