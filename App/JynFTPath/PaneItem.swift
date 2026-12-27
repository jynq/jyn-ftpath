import AppKit
import FileTransferDomain
import RemoteFileSystem
import UniformTypeIdentifiers

extension UTType {
    static let paneItem = UTType(exportedAs: "pl.com.jyn.ftpath.pane-item")
}

extension NSPasteboard.PasteboardType {
    static let paneItem = NSPasteboard.PasteboardType(UTType.paneItem.identifier)
}

struct PaneItemReference: Codable, Hashable, Sendable {
    let isOnServer: Bool
    let path: String
}

final class LocalItemWriter: NSObject, NSPasteboardWriting {
    private let reference: PaneItemReference
    private let url: NSURL

    init(reference: PaneItemReference) {
        self.reference = reference
        url = NSURL(fileURLWithPath: reference.path)
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.paneItem] + url.writableTypes(for: pasteboard)
    }

    func writingOptions(
        forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard
    ) -> NSPasteboard.WritingOptions {
        type == .paneItem ? [] : url.writingOptions(forType: type, pasteboard: pasteboard)
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .paneItem ? try? JSONEncoder().encode(reference) : url.pasteboardPropertyList(forType: type)
    }
}

final class ServerItemWriter: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    private static let queue = OperationQueue()

    private var reference: PaneItemReference?
    private var makeFile: (@Sendable (RemotePath) async throws -> URL)?

    convenience init(
        reference: PaneItemReference, isFolder: Bool, makeFile: @escaping @Sendable (RemotePath) async throws -> URL
    ) {
        self.init()
        self.reference = reference
        self.makeFile = makeFile
        fileType = (isFolder ? UTType.folder : .data).identifier
        delegate = self
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.paneItem] + super.writableTypes(for: pasteboard)
    }

    override func writingOptions(
        forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard
    ) -> NSPasteboard.WritingOptions {
        type == .paneItem ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .paneItem ? try? JSONEncoder().encode(reference) : super.pasteboardPropertyList(forType: type)
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        reference.map { RemotePath($0.path).name } ?? ""
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

    func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
        completionHandler: @escaping @Sendable ((any Error)?) -> Void
    ) {
        guard let reference, let makeFile else { return completionHandler(CocoaError(.fileReadUnknown)) }
        Task.detached {
            do {
                try FileManager.default.copyItem(at: await makeFile(RemotePath(reference.path)), to: url)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }
}

extension NSPasteboard {
    func paths(for direction: TransferRequest.Direction) -> [RemotePath] {
        let references = (pasteboardItems ?? []).compactMap { item in
            item.data(forType: .paneItem).flatMap { try? JSONDecoder().decode(PaneItemReference.self, from: $0) }
        }
        guard references.isEmpty else {
            return references.filter { $0.isOnServer == (direction == .download) }.map { RemotePath($0.path) }
        }
        guard direction == .upload else { return [] }
        let urls = readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return (urls ?? []).map { RemotePath(($0.standardizedFileURL as NSURL).path ?? $0.path) }
    }
}
