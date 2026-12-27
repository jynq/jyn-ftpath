import Foundation
import RemoteFileSystem

public enum ConflictResolution: Hashable, Sendable {
    case replace
    case keepBoth
    case skip
}

public struct TransferPlan: Hashable, Sendable {
    public internal(set) var newFolders: [RemotePath] = []
    public internal(set) var requests: [TransferRequest] = []
    public internal(set) var conflicts: [TransferRequest] = []
    public internal(set) var skippedItemCount = 0
}

public struct TransferPlanner: Sendable {
    private let direction: TransferRequest.Direction
    private let source: any RemoteFileSystem
    private let destination: any RemoteFileSystem

    public init(
        direction: TransferRequest.Direction, source: any RemoteFileSystem, destination: any RemoteFileSystem
    ) {
        self.direction = direction
        self.source = source
        self.destination = destination
    }

    public func plan(_ paths: [RemotePath], into folder: RemotePath) async throws -> TransferPlan {
        var plan = TransferPlan()
        var items: [RemoteItem] = []
        for path in paths { items.append(try await source.attributes(at: path)) }
        guard Set(items.map { key(for: $0.name) }).count == items.count else { throw FileBrowserError.nameTaken }
        try await add(items, into: folder, isNewFolder: false, to: &plan)
        return plan
    }

    public func prepare(
        _ plan: TransferPlan, resolvingConflictsWith resolution: ConflictResolution
    ) async throws -> [TransferRequest] {
        for folder in plan.newFolders {
            do {
                try await destination.createDirectory(at: folder)
            } catch {
                guard try await attributes(of: folder)?.kind == .directory else { throw error }
            }
        }
        switch resolution {
        case .skip:
            return plan.requests
        case .replace:
            return plan.requests + plan.conflicts.map { $0.redirected(to: $0.destination, replacesExisting: true) }
        case .keepBoth:
            var requests = plan.requests
            var takenPaths = Set(requests.map(\.destination))
            for conflict in plan.conflicts {
                let path = try await freePath(near: conflict.destination, takenPaths: takenPaths)
                takenPaths.insert(path)
                requests.append(conflict.redirected(to: path, replacesExisting: false))
            }
            return requests
        }
    }

    private func add(
        _ items: [RemoteItem], into folder: RemotePath, isNewFolder: Bool, to plan: inout TransferPlan
    ) async throws {
        try Task.checkCancellation()
        let existingItems = isNewFolder ? [] : try await destination.list(at: folder)
        let existing = Dictionary(existingItems.map { (key(for: $0.name), $0) }) { first, _ in first }
        for item in items {
            guard item.name != "..", item.name != "." else {
                plan.skippedItemCount += 1
                continue
            }
            let path = folder.appending(item.name)
            let existingItem = existing[key(for: item.name)]
            switch item.kind {
            case .directory:
                if let existingItem {
                    guard try await isFolder(existingItem) else { throw FileBrowserError.nameTaken }
                } else {
                    plan.newFolders.append(path)
                }
                try await add(
                    try await source.list(at: item.path), into: path, isNewFolder: existingItem == nil, to: &plan
                )
            case .file:
                let request = TransferRequest(
                    direction: direction, source: item.path, destination: path, size: item.size ?? 0
                )
                if let existingItem {
                    guard try await !isFolder(existingItem) else { throw FileBrowserError.nameTaken }
                    plan.conflicts.append(request)
                } else {
                    plan.requests.append(request)
                }
            case .symbolicLink, .other:
                plan.skippedItemCount += 1
            }
        }
    }

    // The Mac usually ignores letter case in file names.
    private func key(for name: String) -> String {
        direction == .download ? name.lowercased() : name
    }

    private func isFolder(_ item: RemoteItem) async throws -> Bool {
        guard item.kind == .symbolicLink else { return item.kind == .directory }
        return try await attributes(of: item.path)?.kind == .directory
    }

    private func attributes(of path: RemotePath) async throws -> RemoteItem? {
        do {
            return try await destination.attributes(at: path)
        } catch RemoteFileError.notFound {
            return nil
        }
    }

    private func freePath(near path: RemotePath, takenPaths: Set<RemotePath>) async throws -> RemotePath {
        let name = path.name as NSString
        let suffix = name.pathExtension.isEmpty ? "" : "." + name.pathExtension
        var number = 2
        while true {
            let candidate = path.parent.appending("\(name.deletingPathExtension) \(number)\(suffix)")
            if !takenPaths.contains(candidate), try await attributes(of: candidate) == nil { return candidate }
            number += 1
        }
    }
}

private extension TransferRequest {
    func redirected(to path: RemotePath, replacesExisting: Bool) -> TransferRequest {
        TransferRequest(
            direction: direction, source: source, destination: path, size: size, replacesExisting: replacesExisting
        )
    }
}
