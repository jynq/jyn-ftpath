import Foundation
import LocalFileSystem
import RemoteFileSystem
import Testing

@Suite struct LocalFileSystemTests {
    private let fileSystem = LocalFileSystem()

    private func withDirectory(_ operation: (URL, RemotePath) async throws -> Void) async throws {
        let directory = URL(fileURLWithPath: "/tmp/local-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await operation(directory, RemotePath(directory.path))
    }

    @Test func listsFilesFoldersAndBrokenLinks() async throws {
        try await withDirectory { directory, path in
            try Data(count: 12).write(to: directory.appendingPathComponent("file"))
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent("folder"), withIntermediateDirectories: false
            )
            try FileManager.default.createSymbolicLink(
                atPath: directory.appendingPathComponent("link").path, withDestinationPath: "missing"
            )
            try await fileSystem.setPermissions(FilePermissions(rawValue: 0o600), at: path.appending("file"))
            let items = try await fileSystem.list(at: path).sorted { $0.name < $1.name }
            #expect(items.map(\.kind) == [.file, .directory, .symbolicLink])
            #expect(items.first?.size == 12)
            #expect(items.first?.permissions == FilePermissions(rawValue: 0o600))
            let modificationDate = try #require(items.first?.modificationDate)
            #expect(abs(modificationDate.timeIntervalSinceNow) < 60)
        }
    }

    @Test func readsAndWritesFromOffset() async throws {
        try await withDirectory { directory, path in
            let content = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
            let file = path.appending("file")
            for range in [0..<1_000_000, 1_000_000..<3_000_000] {
                try await fileSystem.write(to: file, offset: UInt64(range.lowerBound), source: AsyncThrowingStream {
                    $0.yield(content.subdata(in: range))
                    $0.finish()
                })
            }
            #expect(try Data(contentsOf: directory.appendingPathComponent("file")) == content)
            var received = Data()
            for try await piece in fileSystem.read(from: file, offset: 5) { received.append(piece) }
            #expect(received == content.dropFirst(5))
        }
    }

    @Test func refusesToReplaceExistingFileOnMove() async throws {
        try await withDirectory { directory, path in
            try Data("first".utf8).write(to: directory.appendingPathComponent("first"))
            try Data("second".utf8).write(to: directory.appendingPathComponent("second"))
            await #expect(throws: (any Error).self) {
                try await fileSystem.move(from: path.appending("first"), to: path.appending("second"))
            }
            #expect(try Data(contentsOf: directory.appendingPathComponent("second")) == Data("second".utf8))
        }
    }

    @Test func createsMovesAndRemoves() async throws {
        try await withDirectory { _, path in
            try await fileSystem.createDirectory(at: path.appending("first"))
            try await fileSystem.move(from: path.appending("first"), to: path.appending("second"))
            #expect(try await fileSystem.attributes(at: path.appending("second")).kind == .directory)
            try await fileSystem.remove(at: path.appending("second"))
            #expect(try await fileSystem.list(at: path).isEmpty)
        }
    }

    @Test func reportsMissingItem() async throws {
        try await withDirectory { _, path in
            let missing = path.appending("missing")
            await #expect(throws: RemoteFileError.notFound) { try await fileSystem.list(at: missing) }
            await #expect(throws: RemoteFileError.notFound) { try await fileSystem.attributes(at: missing) }
            await #expect(throws: RemoteFileError.notFound) { try await fileSystem.remove(at: missing) }
            await #expect(throws: RemoteFileError.notFound) {
                for try await _ in fileSystem.read(from: missing, offset: 0) {}
            }
        }
    }
}
