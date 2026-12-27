import CoreTransferable
import FileTransferDomain
import Foundation
import RemoteFileSystem
import UniformTypeIdentifiers

extension UTType {
    static let paneItem = UTType(exportedAs: "pl.com.jyn.ftpath.pane-item")
}

struct PaneItemReference: Codable, Hashable, Sendable {
    let isOnServer: Bool
    let path: String
}

struct PaneItem: Transferable {
    let reference: PaneItemReference
    let isFolder: Bool
    let makeFile: @Sendable () async throws -> URL

    private var name: String { RemotePath(reference.path).name }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .paneItem) { try JSONEncoder().encode($0.reference) }
        FileRepresentation(exportedContentType: .data) { item in
            SentTransferredFile(try await item.makeFile(), allowAccessingOriginalFile: !item.reference.isOnServer)
        }
        .suggestedFileName { $0.name }
        .exportingCondition { !$0.isFolder }
        FileRepresentation(exportedContentType: .folder) { item in
            SentTransferredFile(try await item.makeFile(), allowAccessingOriginalFile: !item.reference.isOnServer)
        }
        .suggestedFileName { $0.name }
        .exportingCondition { $0.isFolder }
    }
}

enum DroppedItem: Transferable {
    case paneItem(PaneItemReference)
    case file(URL)

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .paneItem) {
            .paneItem(try JSONDecoder().decode(PaneItemReference.self, from: $0))
        }
        ProxyRepresentation(importing: { (url: URL) in DroppedItem.file(url) })
    }

    func path(for direction: TransferRequest.Direction) -> RemotePath? {
        switch self {
        case .paneItem(let reference):
            reference.isOnServer == (direction == .download) ? RemotePath(reference.path) : nil
        case .file(let url):
            direction == .upload && url.isFileURL ? RemotePath(url.standardizedFileURL.path(percentEncoded: false)) : nil
        }
    }
}
