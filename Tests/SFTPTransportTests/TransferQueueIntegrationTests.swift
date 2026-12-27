import FileTransferDomain
import Foundation
import LocalFileSystem
import RemoteFileSystem
import SFTPTransport
import Testing

@Suite(.serialized) struct TransferQueueIntegrationTests {
    private static let size: UInt64 = 150_000_000

    @Test(arguments: [TransferRequest.Direction.upload, .download], ["KILL", "STOP"])
    func resumesAfterBrokenConnection(direction: TransferRequest.Direction, signal: String) async throws {
        let key = try await GeneratedKey(type: "ed25519")
        let server = try await OpenSSHTestServer(authorizedKeys: [key.publicKeyText])
        defer { server.stop() }
        let localFolder = server.directory.appendingPathComponent("local")
        try FileManager.default.createDirectory(at: localFolder, withIntermediateDirectories: true)
        let local = localFolder.appendingPathComponent("file")
        let remote = server.localFile("file")
        let (source, destination) = direction == .upload ? (local, remote) : (remote, local)
        try await runTool(["/bin/sh", "-c", "head -c \(Self.size) /dev/urandom > '\(source.path)'"])

        var settings = TransferQueue.Settings()
        settings.reconnectDelays = [.milliseconds(300), .seconds(1), .seconds(2)]
        settings.stallTimeout = .seconds(1)
        let queue = TransferQueue(localFileSystem: LocalFileSystem(), settings: settings) {
            try await SFTPFileSystem.connect(
                to: server.endpoint,
                credential: .privateKey(SSHPrivateKey(openSSH: key.privateKeyText)),
                verifyHostKey: { _ in true }
            )
        }
        let updates = await queue.updates()
        let identifier = await queue.add([
            TransferRequest(
                direction: direction,
                source: RemotePath(source.path),
                destination: RemotePath(destination.path),
                size: Self.size
            ),
        ])[0]
        var isBroken = false
        var didReconnect = false
        var resumedFrom: UInt64?
        for await transfers in updates {
            guard let transfer = transfers.first else { continue }
            if !transfer.state.isActive { break }
            if !isBroken, transfer.transferredBytes > 30_000_000 {
                isBroken = true
                try await server.signalSessions(signal)
            }
            if transfer.state == .reconnecting { didReconnect = true }
            if didReconnect, transfer.state == .running { resumedFrom = min(resumedFrom ?? .max, transfer.transferredBytes) }
        }
        #expect(await queue.waitUntilInactive(identifier) == .finished)
        #expect(didReconnect)
        #expect(try #require(resumedFrom) > 10_000_000)
        try await runTool(["cmp", source.path, destination.path])
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path) == ["file"])
        await queue.shutDown()
        try await server.signalSessions("KILL")
    }

    @Test func replacesRemoteFile() async throws {
        try await OpenSSHTestServer.withConnection { fileSystem, server in
            let source = server.directory.appendingPathComponent("source")
            try Data("new".utf8).write(to: source)
            try Data("old".utf8).write(to: server.localFile("file"))
            let queue = TransferQueue(localFileSystem: LocalFileSystem()) { fileSystem }
            let identifier = await queue.add([
                TransferRequest(
                    direction: .upload, source: RemotePath(source.path),
                    destination: server.remoteDirectory.appending("file"), size: 3, replacesExisting: true
                ),
            ])[0]
            #expect(await queue.waitUntilInactive(identifier) == .finished)
            #expect(try Data(contentsOf: server.localFile("file")) == Data("new".utf8))
            #expect(try FileManager.default.contentsOfDirectory(atPath: server.remoteDirectory.rawValue) == ["file"])
        }
    }
}
