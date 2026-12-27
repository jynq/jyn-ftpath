import Foundation
import RemoteFileSystem
import RemoteFileSystemTesting
import Testing

@Suite struct InMemoryFileSystemTests {
    @Test func movesFolderWithItsContent() async throws {
        let fileSystem = InMemoryFileSystem()
        try await fileSystem.createDirectory(at: RemotePath("/first"))
        try await fileSystem.write(to: RemotePath("/first/file"), offset: 0, source: AsyncThrowingStream {
            $0.yield(Data("text".utf8))
            $0.finish()
        })
        try await fileSystem.move(from: RemotePath("/first"), to: RemotePath("/second"))
        #expect(try await fileSystem.list(at: .root).map(\.path) == [RemotePath("/second")])
        #expect(try await fileSystem.attributes(at: RemotePath("/second/file")).size == 4)
    }

    @Test func reportsSameErrorsAsServer() async throws {
        let fileSystem = InMemoryFileSystem()
        await #expect(throws: RemoteFileError.notFound) { try await fileSystem.list(at: RemotePath("/missing")) }
        await fileSystem.disconnect()
        await #expect(throws: RemoteFileError.connectionLost) { try await fileSystem.list(at: .root) }
    }
}
