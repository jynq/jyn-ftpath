import FileTransferDomain
import Foundation
import Observation
import RemoteFileSystem

@MainActor
@Observable
final class PaneModel {
    enum Side {
        case mac
        case server
    }

    let side: Side
    var selection: Set<RemotePath> = []
    var errorMessage: LocalizedStringResource?
    var sortOrder = [ItemComparator(field: .name)] {
        didSet { Task { await updateVisibleItems() } }
    }
    var showsHiddenItems = false {
        didSet { Task { await updateVisibleItems() } }
    }
    private(set) var visibleItems: [RemoteItem] = []
    private(set) var path: RemotePath?
    private(set) var isLoading = false

    private let fileSystem: any RemoteFileSystem
    private let service: FileBrowserService
    private let root: RemotePath
    private var listing: FolderListing?
    private var loadIdentifier = UUID()
    private var updateIdentifier = UUID()

    init(side: Side, fileSystem: any RemoteFileSystem, root: RemotePath = .root) {
        self.side = side
        self.fileSystem = fileSystem
        self.root = root.rawValue.count > 1 && root.rawValue.hasSuffix("/") ? RemotePath(String(root.rawValue.dropLast())) : root
        service = FileBrowserService(fileSystem: fileSystem)
    }

    var selectedItems: [RemoteItem] { items(at: selection) }

    var canGoUp: Bool { path != nil && path != root && path != .root }

    func items(at paths: Set<RemotePath>) -> [RemoteItem] {
        visibleItems.filter { paths.contains($0.path) }
    }

    func open(_ newPath: RemotePath) async {
        let identifier = UUID()
        loadIdentifier = identifier
        isLoading = true
        do {
            let loaded = try await service.open(newPath)
            guard loadIdentifier == identifier else { return }
            listing = loaded
            if path != loaded.path { selection = [] }
            path = loaded.path
            await updateVisibleItems()
        } catch {
            guard loadIdentifier == identifier else { return }
            errorMessage = ErrorDescription.message(for: error)
        }
        if loadIdentifier == identifier { isLoading = false }
    }

    func activate(_ item: RemoteItem) async {
        switch item.kind {
        case .directory:
            await open(item.path)
        case .symbolicLink:
            await perform {
                if try await fileSystem.attributes(at: item.path).kind == .directory { await open(item.path) }
            }
        case .file, .other:
            break
        }
    }

    func goUp() async {
        guard canGoUp, let path else { return }
        await open(path.parent)
    }

    func reload() async {
        guard let path else { return }
        await open(path)
    }

    func createFolder(named name: String) async {
        guard let path else { return }
        await performAndReload { selection = [try await service.createFolder(named: name, in: path)] }
    }

    func rename(_ item: RemoteItem, to name: String) async {
        await performAndReload { selection = [try await service.rename(item, to: name)] }
    }

    func delete(_ items: [RemoteItem]) async {
        await performAndReload { try await service.delete(items) }
    }

    func setAccess(_ access: UInt16, for item: RemoteItem) async {
        await performAndReload { try await service.setAccess(access, for: item) }
    }

    private func perform(_ operation: () async throws -> Void) async {
        do {
            try await operation()
        } catch {
            errorMessage = ErrorDescription.message(for: error)
        }
    }

    private func performAndReload(_ operation: () async throws -> Void) async {
        await perform(operation)
        await reload()
    }

    private func updateVisibleItems() async {
        guard let listing else { return }
        let identifier = UUID()
        updateIdentifier = identifier
        let comparator = sortOrder.first ?? ItemComparator(field: .name)
        let includingHidden = showsHiddenItems
        let items = await Task.detached(priority: .userInitiated) {
            listing.visibleItems(sortedBy: comparator, includingHidden: includingHidden)
        }.value
        guard updateIdentifier == identifier else { return }
        visibleItems = items
        selection.formIntersection(items.map(\.path))
    }
}
