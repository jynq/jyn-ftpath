import AppKit
import FileTransferDomain
import Foundation
import LocalFileSystem
import RemoteFileSystem
import Testing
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
            let writer = ServerItemWriter(
                reference: PaneItemReference(isOnServer: true, path: filePath.rawValue), isFolder: false
            ) { try await model.makeLocalCopy(of: $0) }
            let name = writer.filePromiseProvider(writer, fileNameForType: writer.fileType)
            let destination = folders.mac.appending(path: name)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                writer.filePromiseProvider(writer, writePromiseTo: destination) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
            let content = try Data(contentsOf: destination)
            #expect(name == "report.txt")
            #expect(content == Data("content".utf8))
            await model.close()
            #expect(!FileManager.default.fileExists(atPath: TransferModel.draggedFilesFolder.path(percentEncoded: false)))
        }
    }

    @Test func recognizesItemsDraggedBetweenPanesAndFromFinder() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        let writer = ServerItemWriter(
            reference: PaneItemReference(isOnServer: true, path: "/www/file"), isFolder: false
        ) { _ in throw CocoaError(.fileReadUnknown) }
        pasteboard.clearContents()
        pasteboard.writeObjects([writer])
        #expect(pasteboard.paths(for: .download) == [RemotePath("/www/file")])
        #expect(pasteboard.paths(for: .upload).isEmpty)

        pasteboard.clearContents()
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/file") as NSURL])
        #expect(pasteboard.paths(for: .upload) == [RemotePath("/tmp/file")])
        #expect(pasteboard.paths(for: .download).isEmpty)
    }
}
