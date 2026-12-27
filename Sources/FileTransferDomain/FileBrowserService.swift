import Foundation
import RemoteFileSystem

public enum FileBrowserError: Error, Hashable, Sendable {
    case invalidName
    case nameTaken
}

public struct ItemComparator: SortComparator, Hashable, Sendable {
    public enum Field: Hashable, Sendable {
        case name
        case size
        case modificationDate
        case permissions
    }

    public let field: Field
    public var order: SortOrder

    public init(field: Field, order: SortOrder = .forward) {
        self.field = field
        self.order = order
    }

    public func compare(_ first: RemoteItem, _ second: RemoteItem) -> ComparisonResult {
        let result = compareField(first, second)
        switch (result, order) {
        case (.orderedSame, _): return first.name.localizedStandardCompare(second.name)
        case (_, .forward): return result
        case (.orderedAscending, .reverse): return .orderedDescending
        case (.orderedDescending, .reverse): return .orderedAscending
        }
    }

    private func compareField(_ first: RemoteItem, _ second: RemoteItem) -> ComparisonResult {
        switch field {
        case .name: first.name.localizedStandardCompare(second.name)
        case .size: compareValues(first.size ?? 0, second.size ?? 0)
        case .modificationDate: compareValues(first.modificationDate ?? .distantPast, second.modificationDate ?? .distantPast)
        case .permissions: compareValues(first.permissions?.rawValue ?? 0, second.permissions?.rawValue ?? 0)
        }
    }

    private func compareValues<Value: Comparable>(_ first: Value, _ second: Value) -> ComparisonResult {
        first < second ? .orderedAscending : first > second ? .orderedDescending : .orderedSame
    }
}

public struct FolderListing: Hashable, Sendable {
    public let path: RemotePath
    public let items: [RemoteItem]

    public func visibleItems(sortedBy comparator: ItemComparator, includingHidden: Bool) -> [RemoteItem] {
        let visible = includingHidden ? items : items.filter { !$0.name.hasPrefix(".") }
        let folders = visible.filter { $0.kind == .directory }.sorted(using: comparator)
        let others = visible.filter { $0.kind != .directory }.sorted(using: comparator)
        return folders + others
    }
}

public struct FileBrowserService: Sendable {
    private let fileSystem: any RemoteFileSystem

    public init(fileSystem: any RemoteFileSystem) {
        self.fileSystem = fileSystem
    }

    public func open(_ path: RemotePath) async throws -> FolderListing {
        let canonicalPath = try await fileSystem.canonicalPath(of: path)
        return FolderListing(path: canonicalPath, items: try await fileSystem.list(at: canonicalPath))
    }

    public func createFolder(named name: String, in folder: RemotePath) async throws -> RemotePath {
        let path = folder.appending(try validated(name))
        try await ensureNameIsFree(path)
        try await fileSystem.createDirectory(at: path)
        return path
    }

    public func rename(_ item: RemoteItem, to name: String) async throws -> RemotePath {
        let path = item.path.parent.appending(try validated(name))
        guard path != item.path else { return path }
        let changesOnlyLetterCase = path.rawValue.lowercased() == item.path.rawValue.lowercased()
        if !changesOnlyLetterCase { try await ensureNameIsFree(path) }
        try await fileSystem.move(from: item.path, to: path)
        return path
    }

    public func delete(_ items: [RemoteItem]) async throws {
        for item in items { try await fileSystem.removeTree(at: item) }
    }

    public func setAccess(_ access: UInt16, for item: RemoteItem) async throws {
        let specialBits = (item.permissions?.rawValue ?? 0) & 0o7000
        try await fileSystem.setPermissions(
            FilePermissions(rawValue: specialBits | access & 0o777), at: item.path
        )
    }

    private func validated(_ name: String) throws -> String {
        let isBlank = name.allSatisfy(\.isWhitespace)
        guard !isBlank, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw FileBrowserError.invalidName
        }
        return name
    }

    private func ensureNameIsFree(_ path: RemotePath) async throws {
        do {
            _ = try await fileSystem.attributes(at: path)
        } catch RemoteFileError.notFound {
            return
        }
        throw FileBrowserError.nameTaken
    }
}
