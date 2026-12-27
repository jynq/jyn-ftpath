import FileTransferDomain
import Foundation
import Testing

func temporaryFile() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathComponent("store.json")
}

@Suite struct ServerStoreTests {
    private let server = SavedServer(
        name: "Aurora",
        host: "aurora.example.com",
        port: 2222,
        username: "deploy",
        authentication: .privateKey(KeyFileReference(fileName: "id_ed25519", bookmark: Data([1, 2])))
    )

    @Test func keepsServersAfterRestart() async throws {
        let file = temporaryFile()
        try await ServerStore(file: file).save(server)
        #expect(try await ServerStore(file: file).servers() == [server])
    }

    @Test func replacesServerWithSameIdentifier() async throws {
        let store = ServerStore(file: temporaryFile())
        try await store.save(server)
        var changed = server
        changed.host = "new.example.com"
        try await store.save(changed)
        #expect(try await store.servers() == [changed])
    }

    @Test func removesServer() async throws {
        let file = temporaryFile()
        let store = ServerStore(file: file)
        try await store.save(server)
        try await store.remove(server.id)
        #expect(try await ServerStore(file: file).servers().isEmpty)
    }

    @Test func reportsDamagedFileInsteadOfOverwritingIt() async throws {
        let file = temporaryFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("damaged".utf8).write(to: file)
        await #expect(throws: DecodingError.self) { try await ServerStore(file: file).save(server) }
        #expect(try Data(contentsOf: file) == Data("damaged".utf8))
    }
}

@Suite struct HostKeyStoreTests {
    private let hostKey = HostKey(openSSHPublicKey: "ssh-ed25519 AAAA", fingerprint: "SHA256:first")

    @Test func keepsTrustedKeyAfterRestart() async throws {
        let file = temporaryFile()
        try await HostKeyStore(file: file).trust(hostKey, host: "Example.com", port: 22)
        #expect(try await HostKeyStore(file: file).trustedKey(host: "example.com", port: 22) == hostKey)
    }

    @Test func separatesServersOnDifferentPorts() async throws {
        let store = HostKeyStore(file: temporaryFile())
        try await store.trust(hostKey, host: "example.com", port: 22)
        #expect(try await store.trustedKey(host: "example.com", port: 2222) == nil)
    }
}
