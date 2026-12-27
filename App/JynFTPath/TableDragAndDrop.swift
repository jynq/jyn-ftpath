import AppKit
import FileTransferDomain
import RemoteFileSystem
import SwiftUI

struct TableDragAndDrop: NSViewRepresentable {
    let pane: PaneModel
    let receive: ([RemotePath]) -> Void
    let makeFile: @Sendable (RemotePath) async throws -> URL

    func makeCoordinator() -> TableDragController { TableDragController() }

    func makeNSView(context: Context) -> TableMarkerView {
        let view = TableMarkerView()
        view.controller = context.coordinator
        return view
    }

    func updateNSView(_ view: TableMarkerView, context: Context) {
        context.coordinator.configuration = self
        view.attachAfterUpdate()
    }
}

final class TableMarkerView: NSView {
    weak var controller: TableDragController?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachAfterUpdate()
    }

    override func layout() {
        super.layout()
        attachAfterUpdate()
    }

    func attachAfterUpdate() {
        Task { [weak self] in
            guard let self, let table = findTable() else { return }
            controller?.attach(to: table)
        }
    }

    private func findTable() -> NSOutlineView? {
        guard window != nil else { return nil }
        let area = convert(bounds, to: nil)
        let center = NSPoint(x: area.midX, y: area.midY)
        for ancestor in sequence(first: self as NSView, next: \.superview) {
            if let table = Self.table(in: ancestor, at: center) { return table }
        }
        return nil
    }

    private static func table(in view: NSView, at point: NSPoint) -> NSOutlineView? {
        guard view.convert(view.bounds, to: nil).contains(point) else { return nil }
        return view as? NSOutlineView ?? view.subviews.lazy.compactMap { table(in: $0, at: point) }.first
    }
}

@MainActor
final class TableDragController: NSObject, NSOutlineViewDataSource {
    var configuration: TableDragAndDrop?
    nonisolated(unsafe) private weak var tableDataSource: (any NSOutlineViewDataSource)?

    private var incomingDirection: TransferRequest.Direction { configuration?.pane.side == .server ? .upload : .download }

    func attach(to table: NSOutlineView) {
        if table.dataSource !== self {
            tableDataSource = table.dataSource
            table.dataSource = self
        }
        table.registerForDraggedTypes([.paneItem, .fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
    }

    override nonisolated func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || tableDataSource?.responds(to: selector) == true
    }

    override nonisolated func forwardingTarget(for selector: Selector!) -> Any? { tableDataSource }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let configuration else { return nil }
        let row = outlineView.row(forItem: item)
        let items = configuration.pane.visibleItems
        guard items.indices.contains(row) else { return nil }
        let isOnServer = configuration.pane.side == .server
        let reference = PaneItemReference(isOnServer: isOnServer, path: items[row].path.rawValue)
        guard isOnServer else { return LocalItemWriter(reference: reference) }
        return ServerItemWriter(
            reference: reference, isFolder: items[row].kind == .directory, makeFile: configuration.makeFile
        )
    }

    func outlineView(
        _ outlineView: NSOutlineView, validateDrop information: any NSDraggingInfo,
        proposedItem item: Any?, proposedChildIndex index: Int
    ) -> NSDragOperation {
        guard information.draggingSourceOperationMask.contains(.copy),
              !information.draggingPasteboard.paths(for: incomingDirection).isEmpty else { return [] }
        outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .copy
    }

    func outlineView(
        _ outlineView: NSOutlineView, acceptDrop information: any NSDraggingInfo, item: Any?, childIndex index: Int
    ) -> Bool {
        let paths = information.draggingPasteboard.paths(for: incomingDirection)
        guard !paths.isEmpty else { return false }
        configuration?.receive(paths)
        return true
    }
}
