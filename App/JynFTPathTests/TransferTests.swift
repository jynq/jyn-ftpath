import FileTransferDomain
import Foundation
import LocalFileSystem
import RemoteFileSystem
import Testing
import UniformTypeIdentifiers
@testable import JynFTPath

@MainActor
@Suite(.serialized) struct TransferTests {
    private struct Folders {
        let mac: URL
        let server: URL
    }

    private func withFolders(_ operation: (Folders) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let folders = Folders(mac: folder.appending(path: "mac"), server: folder.appending(path: "server"))
        for url in [folders.mac, folders.server] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        try await operation(folders)
    }

    private func path(_ url: URL) -> RemotePath { RemotePath(url.path(percentEncoded: false)) }

    private func makeModel(folderDidChange: @escaping (TransferRequest.Direction) -> Void = { _ in }) -> TransferModel {
        TransferModel(
            localFileSystem: LocalFileSystem(), serverFileSystem: LocalFileSystem(),
            openServerConnection: { LocalFileSystem() }, folderDidChange: folderDidChange
        )
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    @Test func uploadsFolderAndRefreshesServerPane() async throws {
        try await withFolders { folders in
            let site = folders.mac.appending(path: "site")
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: false)
            try Data("page".utf8).write(to: site.appending(path: "index.html"))
            var changes: [TransferRequest.Direction] = []
            let model = makeModel { changes.append($0) }
            await model.transfer([path(site)], direction: .upload, into: path(folders.server))
            try await waitUntil { model.summary.finishedCount == 1 }
            #expect(model.errorMessage == nil)
            #expect(try Data(contentsOf: folders.server.appending(path: "site/index.html")) == Data("page".utf8))
            #expect(changes.last == .upload)
            await model.close()
        }
    }

    @Test func asksBeforeReplacingFile() async throws {
        try await withFolders { folders in
            try Data("new".utf8).write(to: folders.mac.appending(path: "file"))
            try Data("old".utf8).write(to: folders.server.appending(path: "file"))
            let model = makeModel()
            await model.transfer([path(folders.mac.appending(path: "file"))], direction: .upload, into: path(folders.server))
            let question = try #require(model.conflictQuestion)
            #expect(try Data(contentsOf: folders.server.appending(path: "file")) == Data("old".utf8))
            await model.resolve(question, with: .replace)
            try await waitUntil { model.summary.finishedCount == 1 }
            #expect(try Data(contentsOf: folders.server.appending(path: "file")) == Data("new".utf8))
            await model.close()
        }
    }

    @Test func givesFinderDownloadedFile() async throws {
        try await withFolders { folders in
            try Data("content".utf8).write(to: folders.server.appending(path: "report.txt"))
            let model = makeModel()
            let filePath = path(folders.server.appending(path: "report.txt"))
            let item = PaneItem(
                reference: PaneItemReference(isOnServer: true, path: filePath.rawValue), isFolder: false
            ) { try await model.makeLocalCopy(of: filePath) }
            let provider = NSItemProvider()
            provider.register(item)
            let (name, content) = try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.data.identifier) { url, error in
                    continuation.resume(with: Result {
                        guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                        return (url.lastPathComponent, try Data(contentsOf: url))
                    })
                }
            }
            #expect(name == "report.txt")
            #expect(content == Data("content".utf8))
            await model.close()
            #expect(!FileManager.default.fileExists(atPath: TransferModel.draggedFilesFolder.path(percentEncoded: false)))
        }
    }

    @Test func recognizesItemsDraggedBetweenPanesAndFromFinder() async throws {
        let paneProvider = NSItemProvider()
        paneProvider.register(PaneItem(
            reference: PaneItemReference(isOnServer: true, path: "/www/file"), isFolder: false
        ) { throw CocoaError(.fileReadUnknown) })
        let paneItem = try await load(paneProvider)
        #expect(paneItem.path(for: .download) == RemotePath("/www/file"))
        #expect(paneItem.path(for: .upload) == nil)

        let finderProvider = NSItemProvider(object: URL(fileURLWithPath: "/tmp/file") as NSURL)
        let file = try await load(finderProvider)
        #expect(file.path(for: .upload) == RemotePath("/tmp/file"))
        #expect(file.path(for: .download) == nil)
    }

    private func load(_ provider: NSItemProvider) async throws -> DroppedItem {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadTransferable(type: DroppedItem.self) { continuation.resume(with: $0) }
        }
    }
}
