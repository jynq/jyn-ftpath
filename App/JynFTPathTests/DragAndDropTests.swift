import AppKit
import FileTransferDomain
import Foundation
import LocalFileSystem
import RemoteFileSystem
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import JynFTPath

@MainActor
@Suite(.serialized) struct DragAndDropTests {
    private static let paneItemType = NSPasteboard.PasteboardType(UTType.paneItem.identifier)

    @MainActor private final class Fixture {
        let folder: URL
        let window: NSWindow
        let macPane = PaneModel(side: .mac, fileSystem: LocalFileSystem())
        let serverPane = PaneModel(side: .server, fileSystem: LocalFileSystem())
        var received: [PaneModel.Side: [[RemotePath]]] = [:]

        init() async throws {
            folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            for name in ["mac", "server"] {
                let nested = folder.appending(path: "\(name)/folder")
                try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
                try Data("nested".utf8).write(to: nested.appending(path: "nested.txt"))
                try Data("content".utf8).write(to: folder.appending(path: "\(name)/report.txt"))
            }
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1000, height: 500), styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            await macPane.open(RemotePath(folder.appending(path: "mac").path(percentEncoded: false)))
            await serverPane.open(RemotePath(folder.appending(path: "server").path(percentEncoded: false)))
            window.contentView = NSHostingView(rootView: HSplitView {
                paneView(macPane).frame(minWidth: 400)
                paneView(serverPane).frame(minWidth: 400)
            })
            window.orderFront(nil)
            for _ in 0..<200 where tables.map(\.numberOfRows) != [2, 2] { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(300))
        }

        func close() {
            window.close()
            try? FileManager.default.removeItem(at: folder)
        }

        func path(_ side: PaneModel.Side, _ name: String) -> RemotePath {
            RemotePath(folder.appending(path: side == .mac ? "mac" : "server").appending(path: name).path(percentEncoded: false))
        }

        func table(_ side: PaneModel.Side) throws -> NSOutlineView {
            try #require(tables.count == 2)
            return tables[side == .mac ? 0 : 1]
        }

        private var tables: [NSOutlineView] {
            (window.contentView.map(outlineViews) ?? [])
                .sorted { $0.convert(NSPoint.zero, to: nil).x < $1.convert(NSPoint.zero, to: nil).x }
        }

        func dragPasteboard(from side: PaneModel.Side, rows: Range<Int> = 0..<2) throws -> (NSPasteboard, [any NSPasteboardWriting]) {
            let table = try table(side)
            let writers = try rows.map { row in
                let item = try #require(table.item(atRow: row))
                return try #require(table.dataSource?.outlineView?(table, pasteboardWriterForItem: item))
            }
            let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
            pasteboard.clearContents()
            #expect(pasteboard.writeObjects(writers))
            return (pasteboard, writers)
        }

        func drop(_ pasteboard: NSPasteboard, on side: PaneModel.Side, overRows: Bool) async throws -> Bool {
            let table = try table(side)
            let row = table.rect(ofRow: 0)
            let position = overRows ? NSPoint(x: 60, y: row.midY) : NSPoint(x: 60, y: table.visibleRect.maxY - 20)
            let point = table.convert(position, to: nil)
            let information = DraggingInformation(window: window, pasteboard: pasteboard, location: point)
            guard let target = window.contentView.flatMap({ destination(in: $0, at: point, for: pasteboard) }) else { return false }
            _ = target.draggingEntered(information)
            guard target.draggingUpdated(information) == .copy else {
                target.draggingExited(information)
                return false
            }
            guard target.prepareForDragOperation(information), target.performDragOperation(information) else { return false }
            target.concludeDragOperation(information)
            for _ in 0..<100 where received[side] == nil { try await Task.sleep(for: .milliseconds(10)) }
            return true
        }

        private func paneView(_ pane: PaneModel) -> some View {
            PaneView(
                pane: pane, title: Text(verbatim: ""), transfer: { _ in },
                receive: { [weak self] in self?.received[pane.side, default: []].append($0) },
                makeFile: { try await copyOnMainActor($0) }, requestAccess: { _ in }
            ) { EmptyView() }
        }

        private func outlineViews(in view: NSView) -> [NSOutlineView] {
            (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap(outlineViews)
        }

        private func destination(in view: NSView, at point: NSPoint, for pasteboard: NSPasteboard) -> NSView? {
            guard !view.isHidden, view.convert(view.bounds, to: nil).contains(point) else { return nil }
            for subview in view.subviews.reversed() {
                if let target = destination(in: subview, at: point, for: pasteboard) { return target }
            }
            let accepted = view.registeredDraggedTypes.compactMap { UTType($0.rawValue) }
            let offered = (pasteboard.types ?? []).compactMap { UTType($0.rawValue) }
            return offered.contains { type in accepted.contains { type.conforms(to: $0) } } ? view : nil
        }
    }

    private func withFixture(_ operation: (Fixture) async throws -> Void) async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        try await operation(fixture)
    }

    @Test(arguments: [true, false])
    func acceptsFilesFromFinder(overRows: Bool) async throws {
        try await withFixture { fixture in
            let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
            pasteboard.clearContents()
            let files = ["report.txt", "folder"].map { fixture.folder.appending(path: "mac").appending(path: $0) }
            pasteboard.writeObjects(files.map { $0 as NSURL })
            let isAccepted = try await fixture.drop(pasteboard, on: .server, overRows: overRows)
            #expect(isAccepted)
            #expect(fixture.received[.server] == [[fixture.path(.mac, "report.txt"), fixture.path(.mac, "folder")]])
            let isAcceptedByWrongPane = try await fixture.drop(pasteboard, on: .mac, overRows: overRows)
            #expect(!isAcceptedByWrongPane)
            #expect(fixture.received[.mac] == nil)
        }
    }

    @Test(arguments: [PaneModel.Side.mac, .server], [true, false])
    func acceptsRowsOnlyFromOtherPane(source: PaneModel.Side, overRows: Bool) async throws {
        try await withFixture { fixture in
            let destination: PaneModel.Side = source == .mac ? .server : .mac
            let (pasteboard, writers) = try fixture.dragPasteboard(from: source)
            try #require(source == .mac || pasteboard.types?.contains(.fileURL) == false)
            let isAccepted = try await fixture.drop(pasteboard, on: destination, overRows: overRows)
            #expect(isAccepted)
            #expect(fixture.received[destination] == [[fixture.path(source, "folder"), fixture.path(source, "report.txt")]])
            let isAcceptedByWrongPane = try await fixture.drop(pasteboard, on: source, overRows: overRows)
            #expect(!isAcceptedByWrongPane)
            #expect(fixture.received[source] == nil)
            withExtendedLifetime(writers) {}
        }
    }

    @Test func offersOriginalMacFilesToFinder() async throws {
        try await withFixture { fixture in
            let (pasteboard, writers) = try fixture.dragPasteboard(from: .mac)
            let files = pasteboard.readObjects(forClasses: [NSURL.self]) as? [NSURL]
            #expect(files?.compactMap(\.path).map(RemotePath.init) == [
                fixture.path(.mac, "folder"), fixture.path(.mac, "report.txt"),
            ])
            #expect(pasteboard.pasteboardItems?.allSatisfy { $0.types.contains(Self.paneItemType) } == true)
            withExtendedLifetime(writers) {}
        }
    }

    @Test func promisesServerFilesToFinderWithoutBlocking() async throws {
        try await withFixture { fixture in
            let (pasteboard, writers) = try fixture.dragPasteboard(from: .server)
            #expect(pasteboard.types?.contains(.fileURL) == false)
            #expect(pasteboard.pasteboardItems?.allSatisfy { $0.types.contains(Self.paneItemType) } == true)
            #expect(pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self]))
            let output = fixture.folder.appending(path: "output")
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
            for writer in writers {
                let provider = try #require(writer as? NSFilePromiseProvider)
                let delegate = try #require(provider.delegate)
                let queue = try #require(delegate.operationQueue?(for: provider))
                #expect(queue !== OperationQueue.main)
                let destination = output.appending(path: delegate.filePromiseProvider(provider, fileNameForType: provider.fileType))
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    delegate.filePromiseProvider(provider, writePromiseTo: destination) { error in
                        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                    }
                }
            }
            #expect(try Data(contentsOf: output.appending(path: "report.txt")) == Data("content".utf8))
            #expect(try Data(contentsOf: output.appending(path: "folder/nested.txt")) == Data("nested".utf8))
            #expect(FileManager.default.fileExists(atPath: fixture.path(.server, "report.txt").rawValue))
        }
    }

    @Test func keepsSortingAndSelectionWorking() async throws {
        try await withFixture { fixture in
            let table = try fixture.table(.server)
            let descriptor = try #require(table.tableColumns.first?.sortDescriptorPrototype)
            let ascending = table.sortDescriptors.first?.ascending ?? true
            table.sortDescriptors = [try #require((ascending == descriptor.ascending ? descriptor.reversedSortDescriptor : descriptor) as? NSSortDescriptor)]
            for _ in 0..<100 where fixture.serverPane.sortOrder.first?.order != .reverse {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(fixture.serverPane.sortOrder.first == ItemComparator(field: .name, order: .reverse))
            try await Task.sleep(for: .milliseconds(200))
            table.selectRowIndexes([1], byExtendingSelection: false)
            for _ in 0..<100 where fixture.serverPane.selection.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(fixture.serverPane.selection == [fixture.path(.server, "report.txt")])
        }
    }

    @Test func keepsDraggingAfterTableChangesAndAllowsOnlyCopying() async throws {
        try await withFixture { fixture in
            for pane in [fixture.macPane, fixture.serverPane] {
                pane.sortOrder = [ItemComparator(field: .name, order: .reverse)]
                pane.selection = [fixture.path(pane.side, "report.txt")]
                await pane.reload()
            }
            try await Task.sleep(for: .milliseconds(500))
            for side in [PaneModel.Side.mac, .server] {
                let table = try fixture.table(side)
                #expect(table.selectedRowIndexes.count == 1)
                #expect(table.canDragRows(with: IndexSet(integer: 0), at: NSPoint(x: 60, y: table.rect(ofRow: 0).midY)))
                for context in [NSDraggingContext.withinApplication, .outsideApplication] {
                    #expect(table.draggingSession(NSDraggingSession(), sourceOperationMaskFor: context) == .copy)
                }
                let names = try fixture.dragPasteboard(from: side).0.pasteboardItems?.compactMap { item in
                    try item.data(forType: Self.paneItemType).map { RemotePath(try JSONDecoder().decode(PaneItemReference.self, from: $0).path).name }
                }
                #expect(names == (side == .mac ? fixture.macPane : fixture.serverPane).visibleItems.map(\.name))
            }
        }
    }
}

@MainActor private func copyOnMainActor(_ path: RemotePath) async throws -> URL {
    try await Task.sleep(for: .milliseconds(50))
    return URL(fileURLWithPath: path.rawValue)
}

@MainActor private final class DraggingInformation: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingSourceOperationMask: NSDragOperation = .copy
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber: Int
    let springLoadingHighlight: NSSpringLoadingHighlight = .none
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    init(window: NSWindow, pasteboard: NSPasteboard, location: NSPoint) {
        draggingDestinationWindow = window
        draggingPasteboard = pasteboard
        draggingLocation = location
        draggingSequenceNumber = Int.random(in: 1..<1_000_000)
    }

    var draggedImageLocation: NSPoint { draggingLocation }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
