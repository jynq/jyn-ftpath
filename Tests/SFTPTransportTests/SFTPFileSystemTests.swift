import Foundation
import RemoteFileSystem
import SFTPTransport
import Testing

func randomData(count: Int) -> Data {
    var generator = SystemRandomNumberGenerator()
    var data = Data(capacity: count + 8)
    while data.count < count {
        withUnsafeBytes(of: generator.next()) { data.append(contentsOf: $0) }
    }
    return Data(data.prefix(count))
}

func stream(_ data: Data, pieceSize: Int) -> AsyncThrowingStream<Data, Error> {
    AsyncThrowingStream { continuation in
        var offset = 0
        while offset < data.count {
            let end = min(offset + pieceSize, data.count)
            continuation.yield(data.subdata(in: offset..<end))
            offset = end
        }
        continuation.finish()
    }
}

func collect(_ stream: AsyncThrowingStream<Data, Error>) async throws -> Data {
    var result = Data()
    for try await piece in stream { result.append(piece) }
    return result
}

struct SourceFailure: Error {}

@Suite(.serialized) struct SFTPConnectionTests {
    @Test(arguments: KeyVariant.all)
    func logsInWithEncryptedKey(variant: KeyVariant) async throws {
        let generated = try await GeneratedKey(type: variant.type, bits: variant.bits, passphrase: "secret")
        let server = try await OpenSSHTestServer(authorizedKeys: [generated.publicKeyText])
        defer { server.stop() }
        let key = try SSHPrivateKey(openSSH: generated.privateKeyText, passphrase: "secret")
        let fileSystem = try await SFTPFileSystem.connect(
            to: server.endpoint, credential: .privateKey(key), verifyHostKey: { _ in true }
        )
        #expect(try await fileSystem.attributes(at: server.remoteDirectory).kind == .directory)
        await fileSystem.disconnect()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SFTP_TEST_PASSWORD"] != nil))
    func logsInWithPassword() async throws {
        let password = try #require(ProcessInfo.processInfo.environment["SFTP_TEST_PASSWORD"])
        let server = try await OpenSSHTestServer(authorizedKeys: [])
        defer { server.stop() }
        let fileSystem = try await SFTPFileSystem.connect(
            to: server.endpoint, credential: .password(password), verifyHostKey: { _ in true }
        )
        #expect(try await fileSystem.attributes(at: server.remoteDirectory).kind == .directory)
        await fileSystem.disconnect()
        await #expect(throws: RemoteFileError.authenticationFailed) {
            try await SFTPFileSystem.connect(
                to: server.endpoint, credential: .password(password + "wrong"), verifyHostKey: { _ in true }
            )
        }
    }

    @Test func reportsRejectedKey() async throws {
        let generated = try await GeneratedKey(type: "ed25519")
        let server = try await OpenSSHTestServer(authorizedKeys: [])
        defer { server.stop() }
        await #expect(throws: RemoteFileError.authenticationFailed) {
            try await SFTPFileSystem.connect(
                to: server.endpoint,
                credential: .privateKey(SSHPrivateKey(openSSH: generated.privateKeyText)),
                verifyHostKey: { _ in true }
            )
        }
    }

    @Test func passesServerFingerprintAndStopsWhenRejected() async throws {
        let generated = try await GeneratedKey(type: "ed25519")
        let server = try await OpenSSHTestServer(authorizedKeys: [generated.publicKeyText])
        defer { server.stop() }
        await #expect(throws: RemoteFileError.hostKeyRejected) {
            try await SFTPFileSystem.connect(
                to: server.endpoint,
                credential: .privateKey(SSHPrivateKey(openSSH: generated.privateKeyText)),
                verifyHostKey: { hostKey in
                    #expect(hostKey.fingerprint == server.hostKeyFingerprint)
                    return false
                }
            )
        }
    }

    @Test func reportsUnreachableServer() async throws {
        await #expect(throws: RemoteFileError.connectionFailed) {
            try await SFTPFileSystem.connect(
                to: SFTPEndpoint(host: "127.0.0.1", port: 1, username: "nobody"),
                credential: .password(""),
                verifyHostKey: { _ in true }
            )
        }
    }
}

@Suite(.serialized) struct SFTPFileSystemTests {
    @Test func listsDirectoryWithAttributes() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            try Data(count: 1234).write(to: server.localFile("zażółć.txt"))
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o640, .modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                ofItemAtPath: server.localFile("zażółć.txt").path
            )
            try FileManager.default.createDirectory(at: server.localFile("folder"), withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(at: server.localFile("link"), withDestinationURL: server.localFile("folder"))

            let items = try await fileSystem.list(at: server.remoteDirectory).sorted { $0.name < $1.name }

            #expect(items.map(\.name) == ["folder", "link", "zażółć.txt"])
            #expect(items.map(\.kind) == [.directory, .symbolicLink, .file])
            let file = try #require(items.last)
            #expect(file.size == 1234)
            #expect(file.permissions == FilePermissions(rawValue: 0o640))
            #expect(file.modificationDate == Date(timeIntervalSince1970: 1_700_000_000))
            #expect(file.path == server.remoteDirectory.appending("zażółć.txt"))
        }
    }

    @Test func listsMoreEntriesThanOneResponseHolds() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            for index in 0..<350 { try Data().write(to: server.localFile("file\(index)")) }
            #expect(try await fileSystem.list(at: server.remoteDirectory).count == 350)
        }
    }

    @Test func keepsListingDuringLongSession() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            for _ in 0..<300 { _ = try await fileSystem.list(at: server.remoteDirectory) }
        }
    }

    @Test func listsManyDirectoriesAtOnce() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            try Data().write(to: server.localFile("file"))
            try await withThrowingTaskGroup(of: Int.self) { group in
                for _ in 0..<300 { group.addTask { try await fileSystem.list(at: server.remoteDirectory).count } }
                for try await count in group { #expect(count == 1) }
            }
        }
    }

    @Test(arguments: [0, 1, 32_000, 32_768, 5_000_001])
    func transfersContentUnchangedInBothDirections(size: Int) async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            let content = randomData(count: size)
            let path = server.remoteDirectory.appending("file")
            try await fileSystem.write(to: path, offset: 0, source: stream(content, pieceSize: 70_001))
            #expect(try Data(contentsOf: server.localFile("file")) == content)
            #expect(try await collect(fileSystem.read(from: path, offset: 0)) == content)
        }
    }

    @Test func replacesLongerFileWhenWritingFromStart() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            try Data(count: 500).write(to: server.localFile("file"))
            try await fileSystem.write(
                to: server.remoteDirectory.appending("file"), offset: 0, source: stream(Data("new".utf8), pieceSize: 3)
            )
            #expect(try Data(contentsOf: server.localFile("file")) == Data("new".utf8))
        }
    }

    @Test func resumesTransferFromOffset() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            let content = randomData(count: 300_000)
            let path = server.remoteDirectory.appending("file")
            try content.prefix(100_000).write(to: server.localFile("file"))
            try await fileSystem.write(
                to: path, offset: 100_000, source: stream(Data(content.dropFirst(100_000)), pieceSize: 50_000)
            )
            #expect(try Data(contentsOf: server.localFile("file")) == content)
            #expect(try await collect(fileSystem.read(from: path, offset: 123_456)) == Data(content.dropFirst(123_456)))
        }
    }

    @Test func passesOnFailureOfUploadSource() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            let source = AsyncThrowingStream<Data, Error> { continuation in
                continuation.yield(Data(count: 10))
                continuation.finish(throwing: SourceFailure())
            }
            await #expect(throws: SourceFailure.self) {
                try await fileSystem.write(to: server.remoteDirectory.appending("file"), offset: 0, source: source)
            }
        }
    }

    @Test func staysUsableAfterReaderStopsEarly() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            try Data(count: 5_000_000).write(to: server.localFile("file"))
            for try await _ in fileSystem.read(from: server.remoteDirectory.appending("file"), offset: 0) { break }
            #expect(try await fileSystem.list(at: server.remoteDirectory).count == 1)
        }
    }

    @Test func managesFilesAndDirectories() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            let folder = server.remoteDirectory.appending("folder")
            try await fileSystem.createDirectory(at: folder)
            try Data("text".utf8).write(to: server.localFile("file"))
            try await fileSystem.move(from: server.remoteDirectory.appending("file"), to: folder.appending("moved"))
            try await fileSystem.setPermissions(FilePermissions(rawValue: 0o600), at: folder.appending("moved"))
            let item = try await fileSystem.attributes(at: folder.appending("moved"))
            #expect(item.permissions == FilePermissions(rawValue: 0o600))
            #expect(item.size == 4)
            try await fileSystem.remove(at: folder.appending("moved"))
            try await fileSystem.remove(at: folder)
            #expect(try await fileSystem.list(at: server.remoteDirectory).isEmpty)
        }
    }

    @Test func removesLinkWithoutTouchingItsTarget() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            try FileManager.default.createDirectory(at: server.localFile("target"), withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(at: server.localFile("link"), withDestinationURL: server.localFile("target"))
            try await fileSystem.remove(at: server.remoteDirectory.appending("link"))
            #expect(try await fileSystem.list(at: server.remoteDirectory).map(\.name) == ["target"])
        }
    }

    @Test func reportsMissingItem() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            let missing = server.remoteDirectory.appending("missing")
            await #expect(throws: RemoteFileError.notFound) { try await fileSystem.attributes(at: missing) }
            await #expect(throws: RemoteFileError.notFound) { try await fileSystem.list(at: missing) }
            await #expect(throws: RemoteFileError.notFound) { try await fileSystem.remove(at: missing) }
            await #expect(throws: RemoteFileError.notFound) { try await collect(fileSystem.read(from: missing, offset: 0)) }
            await #expect(throws: RemoteFileError.notFound) {
                try await fileSystem.write(to: missing.appending("file"), offset: 0, source: stream(Data(), pieceSize: 1))
            }
        }
    }

    @Test func reportsLostConnection() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            await fileSystem.disconnect()
            await #expect(throws: RemoteFileError.connectionLost) {
                try await fileSystem.list(at: server.remoteDirectory)
            }
        }
    }

    @Test func endsTransferWhenConnectionCloses() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            try Data(count: 50_000_000).write(to: server.localFile("file"))
            await #expect(throws: RemoteFileError.connectionLost) {
                for try await _ in fileSystem.read(from: server.remoteDirectory.appending("file"), offset: 0) {
                    await fileSystem.disconnect()
                }
            }
        }
    }

    @Test func findsStartingFolderAsAbsolutePath() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, _ in
            let path = try await fileSystem.canonicalPath(of: RemotePath("."))
            #expect(path.rawValue.hasPrefix("/"))
        }
    }

    @Test func removesFolderTreeWithoutFollowingLinks() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            let nested = server.localFile("tree/nested")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try Data().write(to: nested.appendingPathComponent("file"))
            try FileManager.default.createDirectory(at: server.localFile("kept"), withIntermediateDirectories: false)
            try Data().write(to: server.localFile("kept/file"))
            try FileManager.default.createSymbolicLink(
                at: nested.appendingPathComponent("link"), withDestinationURL: server.localFile("kept")
            )
            let tree = try #require(try await fileSystem.list(at: server.remoteDirectory).first { $0.name == "tree" })
            try await fileSystem.removeTree(at: tree)
            #expect(try await fileSystem.list(at: server.remoteDirectory).map(\.name) == ["kept"])
            #expect(FileManager.default.fileExists(atPath: server.localFile("kept/file").path))
        }
    }

    @Test func refusesToRenameOverExistingFile() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            try Data("first".utf8).write(to: server.localFile("first"))
            try Data("second".utf8).write(to: server.localFile("second"))
            await #expect(throws: RemoteFileError.self) {
                try await fileSystem.move(
                    from: server.remoteDirectory.appending("first"), to: server.remoteDirectory.appending("second")
                )
            }
            #expect(try Data(contentsOf: server.localFile("second")) == Data("second".utf8))
        }
    }
}
