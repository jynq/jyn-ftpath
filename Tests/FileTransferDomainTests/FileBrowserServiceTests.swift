import FileTransferDomain
import Foundation
import RemoteFileSystem
import RemoteFileSystemTesting
import Testing

@Suite struct FileBrowserServiceTests {
    private let fileSystem = InMemoryFileSystem()
    private var service: FileBrowserService { FileBrowserService(fileSystem: fileSystem) }

    private func addFile(_ path: String, size: Int = 0) async throws {
        try await fileSystem.write(to: RemotePath(path), offset: 0, source: AsyncThrowingStream {
            $0.yield(Data(count: size))
            $0.finish()
        })
    }

    @Test func showsFoldersFirstAndNumbersInNaturalOrder() async throws {
        try await addFile("/file10")
        try await addFile("/File2")
        try await fileSystem.createDirectory(at: RemotePath("/zebra"))
        let listing = try await service.open(RemotePath("."))
        #expect(listing.path == .root)
        #expect(listing.visibleItems(sortedBy: ItemComparator(field: .name), includingHidden: true).map(\.name)
            == ["zebra", "File2", "file10"])
        #expect(listing.visibleItems(sortedBy: ItemComparator(field: .name, order: .reverse), includingHidden: true)
            .map(\.name) == ["zebra", "file10", "File2"])
    }

    @Test func sortsBySizeAndHidesDotFiles() async throws {
        try await addFile("/large", size: 20)
        try await addFile("/small", size: 3)
        try await addFile("/.hidden", size: 1)
        let listing = try await service.open(.root)
        #expect(listing.visibleItems(sortedBy: ItemComparator(field: .size), includingHidden: false).map(\.name)
            == ["small", "large"])
        #expect(listing.visibleItems(sortedBy: ItemComparator(field: .size), includingHidden: true).count == 3)
    }

    @Test func createsAndRenamesInsideOpenFolder() async throws {
        let created = try await service.createFolder(named: "new", in: .root)
        #expect(created == RemotePath("/new"))
        let renamed = try await service.rename(fileSystem.attributes(at: created), to: "renamed")
        #expect(renamed == RemotePath("/renamed"))
        #expect(try await fileSystem.list(at: .root).map(\.name) == ["renamed"])
    }

    @Test(arguments: ["", "  ", ".", "..", "with/slash", "with\0null"])
    func rejectsInvalidName(name: String) async throws {
        await #expect(throws: FileBrowserError.invalidName) {
            try await service.createFolder(named: name, in: .root)
        }
    }

    @Test func reportsNameThatIsTaken() async throws {
        try await addFile("/first")
        try await addFile("/second")
        await #expect(throws: FileBrowserError.nameTaken) {
            try await service.rename(fileSystem.attributes(at: RemotePath("/first")), to: "second")
        }
        await #expect(throws: FileBrowserError.nameTaken) { try await service.createFolder(named: "first", in: .root) }
    }

    @Test func deletesFolderWithContent() async throws {
        try await fileSystem.createDirectory(at: RemotePath("/folder"))
        try await addFile("/folder/file")
        try await addFile("/kept")
        try await service.delete([fileSystem.attributes(at: RemotePath("/folder"))])
        #expect(try await fileSystem.list(at: .root).map(\.name) == ["kept"])
    }

    @Test func changesPermissionsWithoutTouchingSpecialBits() async throws {
        try await addFile("/file")
        try await fileSystem.setPermissions(FilePermissions(rawValue: 0o4755), at: RemotePath("/file"))
        try await service.setAccess(0o640, for: fileSystem.attributes(at: RemotePath("/file")))
        #expect(try await fileSystem.attributes(at: RemotePath("/file")).permissions == FilePermissions(rawValue: 0o4640))
    }

    @Test func keepsLocalFolderAfterRestart() async throws {
        let file = temporaryFile()
        try await LocalFolderStore(file: file).save(bookmark: Data([1, 2]))
        #expect(try await LocalFolderStore(file: file).bookmark() == Data([1, 2]))
    }
}
