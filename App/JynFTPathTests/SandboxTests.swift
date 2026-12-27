import CryptoKit
import FileTransferDomain
import Foundation
import RemoteFileSystem
import SFTPTransport
import Testing
@testable import JynFTPath

@Suite(.serialized) struct SandboxTests {
    private let environment = ProcessInfo.processInfo.environment

    @Test func runsInsideSandbox() throws {
        #expect(environment["APP_SANDBOX_CONTAINER_ID"] != nil)
        let outsideFile = try #require(environment["SFTP_OUTSIDE_FILE"])
        #expect(throws: CocoaError.self) { try Data("changed".utf8).write(to: URL(fileURLWithPath: outsideFile)) }
    }

    @Test(arguments: ["ED25519", "ECDSA", "RSA"])
    func logsInWithEncryptedKey(type: String) async throws {
        let fileSystem = try await connect(keyType: type)
        #expect(try await fileSystem.list(at: remoteDirectory()).isEmpty)
        await fileSystem.disconnect()
    }

    @Test func transfersOneGigabyteInBothDirections() async throws {
        let fileSystem = try await connect(keyType: "ED25519")
        let path = try remoteDirectory().appending("gigabyte")
        let content = GeneratedContent(blockCount: 1024)
        let uploadStart = Date()
        try await fileSystem.write(to: path, offset: 0, source: AsyncThrowingStream { await content.next() })
        let downloadStart = Date()
        var hash = SHA256()
        for try await piece in fileSystem.read(from: path, offset: 0) { hash.update(data: piece) }
        let end = Date()
        #expect(try await fileSystem.attributes(at: path).size == 1 << 30)
        #expect(await content.digest() == Data(hash.finalize()))
        try await fileSystem.remove(at: path)
        await fileSystem.disconnect()
        print("upload=\(1024 / downloadStart.timeIntervalSince(uploadStart)) download=\(1024 / end.timeIntervalSince(downloadStart))")
    }

    @Test func reconnectsAfterRestartWithoutAskingForAnything() async throws {
        try await withSavedServer { directory, keychainService, server in
            let restarted = AppEnvironment(directory: directory, keychainService: keychainService)
            let restored = try #require(try await restarted.serverStore.servers().first)
            #expect(restored.id == server.id)
            let fileSystem = try await restarted.connectionService.connect(
                to: restored, secret: nil, remembersSecret: true
            )
            #expect(try await fileSystem.attributes(at: remoteDirectory()).kind == .directory)
            await fileSystem.disconnect()
        }
    }

    @Test func blocksServerWhoseKeyChanged() async throws {
        try await withSavedServer { directory, keychainService, server in
            let restarted = AppEnvironment(directory: directory, keychainService: keychainService)
            let otherKey = HostKey(openSSHPublicKey: "ssh-ed25519 AAAA", fingerprint: "SHA256:other")
            try await restarted.connectionService.trust(otherKey, for: server)
            let error = await #expect(throws: ConnectionError.self) {
                try await restarted.connectionService.connect(to: server, secret: nil, remembersSecret: true)
            }
            guard case .changedHostKey(otherKey, let presented) = error else {
                Issue.record("\(String(describing: error))")
                return
            }
            #expect(presented.fingerprint == environment["SFTP_FINGERPRINT"])
        }
    }

    private func withSavedServer(
        _ operation: (URL, String, SavedServer) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keychainService = "pl.com.jyn.ftpath.tests.\(UUID().uuidString)"
        let appEnvironment = AppEnvironment(directory: directory, keychainService: keychainService)
        let keyFile = directory.appending(path: "key")
        let encodedKey = try #require(environment["SFTP_KEY_ECDSA"])
        try #require(Data(base64Encoded: encodedKey)).write(to: keyFile)
        let server = SavedServer(
            host: "127.0.0.1",
            port: try #require(environment["SFTP_PORT"].flatMap(Int.init)),
            username: try #require(environment["SFTP_USER"]),
            authentication: .privateKey(KeyFileReference(
                fileName: "key", bookmark: try appEnvironment.bookmarkManager.createReadOnlyBookmark(for: keyFile)
            ))
        )
        let passphrase = try #require(environment["SFTP_PASSPHRASE"])
        let service = appEnvironment.connectionService
        let error = await #expect(throws: ConnectionError.self) {
            try await service.connect(to: server, secret: passphrase, remembersSecret: true)
        }
        guard case .unknownHostKey(let hostKey) = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(hostKey.fingerprint == environment["SFTP_FINGERPRINT"])
        try await service.trust(hostKey, for: server)
        await (try service.connect(to: server, secret: passphrase, remembersSecret: true)).disconnect()
        do {
            try await operation(directory, keychainService, server)
            try await service.forget(server)
        } catch {
            try? await service.forget(server)
            throw error
        }
    }

    private func remoteDirectory() throws -> RemotePath {
        RemotePath(try #require(environment["SFTP_DIRECTORY"]))
    }

    private func connect(keyType: String) async throws -> SFTPFileSystem {
        let encodedKey = try #require(environment["SFTP_KEY_\(keyType)"])
        let keyText = String(decoding: try #require(Data(base64Encoded: encodedKey)), as: UTF8.self)
        let endpoint = SFTPEndpoint(
            host: "127.0.0.1",
            port: try #require(environment["SFTP_PORT"].flatMap(Int.init)),
            username: try #require(environment["SFTP_USER"])
        )
        let fingerprint = try #require(environment["SFTP_FINGERPRINT"])
        let key = try SSHPrivateKey(openSSH: keyText, passphrase: environment["SFTP_PASSPHRASE"])
        return try await SFTPFileSystem.connect(to: endpoint, credential: .privateKey(key)) {
            $0.fingerprint == fingerprint
        }
    }
}

private actor GeneratedContent {
    private let block = Data((0..<1 << 20).map { _ in UInt8.random(in: .min ... .max) })
    private var remainingBlocks: Int
    private var hash = SHA256()

    init(blockCount: Int) {
        remainingBlocks = blockCount
    }

    func next() -> Data? {
        guard remainingBlocks > 0 else { return nil }
        remainingBlocks -= 1
        var piece = block
        withUnsafeBytes(of: remainingBlocks) { piece.replaceSubrange(0..<$0.count, with: $0) }
        hash.update(data: piece)
        return piece
    }

    func digest() -> Data { Data(hash.finalize()) }
}
