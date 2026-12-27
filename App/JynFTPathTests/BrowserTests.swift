import AppKit
import FileTransferDomain
import Foundation
import LocalFileSystem
import RemoteFileSystem
import SwiftUI
import Testing
@testable import JynFTPath

@MainActor
@Suite(.serialized) struct BrowserTests {
    private func withFolder(_ operation: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await operation(folder)
    }

    private func pane(at folder: URL) -> PaneModel {
        PaneModel(side: .mac, fileSystem: LocalFileSystem(), root: RemotePath(folder.path(percentEncoded: false)))
    }

    @Test func remembersLocalFolderAfterRestart() async throws {
        try await withFolder { folder in
            let shared = folder.appending(path: "shared")
            try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: false)
            try Data().write(to: shared.appending(path: "file"))
            let storage = folder.appending(path: "storage")
            let first = AppModel(environment: AppEnvironment(directory: storage, keychainService: "unused"))
            await first.chooseLocalFolder(.success(shared))
            let second = AppModel(environment: AppEnvironment(directory: storage, keychainService: "unused"))
            await second.restoreLocalFolder()
            #expect(second.localPane?.visibleItems.map(\.name) == ["file"])
            #expect(second.localPane?.canGoUp == false)
        }
    }

    @Test func navigatesAndKeepsUserInsideChosenFolder() async throws {
        try await withFolder { folder in
            let nested = folder.appending(path: "nested")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
            let pane = pane(at: folder)
            await pane.open(RemotePath(folder.path(percentEncoded: false)))
            await pane.activate(try #require(pane.visibleItems.first))
            #expect(pane.path?.name == "nested")
            await pane.createFolder(named: "created")
            #expect(pane.selectedItems.map(\.name) == ["created"])
            await pane.goUp()
            #expect(pane.visibleItems.map(\.name) == ["nested"])
            #expect(!pane.canGoUp)
            await pane.createFolder(named: "nested")
            #expect(pane.errorMessage != nil)
        }
    }

    @Test func movesDeletedFileToTrash() async throws {
        try await withFolder { folder in
            let name = "jyn-ftpath-\(UUID().uuidString)"
            try Data().write(to: folder.appending(path: name))
            let pane = pane(at: folder)
            await pane.open(RemotePath(folder.path(percentEncoded: false)))
            await pane.delete(pane.visibleItems)
            #expect(pane.errorMessage == nil)
            #expect(pane.visibleItems.isEmpty)
        }
    }

    @Test func scrollsTenThousandFilesSmoothly() async throws {
        try await withFolder { folder in
            for index in 0..<10_000 { try Data().write(to: folder.appending(path: "file\(index).txt")) }
            let pane = pane(at: folder)
            let clock = ContinuousClock()
            let loading = await clock.measure { await pane.open(RemotePath(folder.path(percentEncoded: false))) }
            #expect(pane.visibleItems.count == 10_000)

            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: PaneView(
                pane: pane, title: Text(verbatim: ""), transfer: { _ in }, receive: { _ in },
                makeFile: { URL(fileURLWithPath: $0.rawValue) }
            ) { EmptyView() })
            window.orderFront(nil)
            defer { window.close() }
            try await Task.sleep(for: .seconds(1))
            let tableView = try #require(window.contentView.flatMap(findTable))
            #expect(tableView.numberOfRows == 10_000)
            let scrollView = try #require(tableView.enclosingScrollView)
            var durations: [Duration] = []
            for step in 0..<300 {
                durations.append(clock.measure {
                    scrollView.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step * 120)))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                    window.layoutIfNeeded()
                    window.displayIfNeeded()
                    CATransaction.flush()
                })
                await Task.yield()
            }
            let sorted = durations.sorted()
            print("loading=\(loading) median=\(sorted[150]) slowest5percent=\(sorted[285]) slowest=\(sorted[299])")
            #expect(sorted[285] < .milliseconds(16))
        }
    }

    private func findTable(in view: NSView) -> NSTableView? {
        view as? NSTableView ?? view.subviews.lazy.compactMap(findTable).first
    }
}
