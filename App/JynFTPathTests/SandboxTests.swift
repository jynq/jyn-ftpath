import CryptoKit
import Foundation
import RemoteFileSystem
import SFTPTransport
import Testing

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
