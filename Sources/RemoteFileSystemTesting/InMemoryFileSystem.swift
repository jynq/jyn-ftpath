import Foundation
import RemoteFileSystem

public actor InMemoryFileSystem: RemoteFileSystem {
    private enum Node {
        case directory
        case file(Data)
    }

    private var nodes: [RemotePath: Node] = [.root: .directory]
    private var permissions: [RemotePath: FilePermissions] = [:]
    private var isConnected = true

    public init() {}

    public func canonicalPath(of path: RemotePath) throws -> RemotePath {
        let canonicalPath = path == RemotePath(".") ? .root : path
        _ = try node(at: canonicalPath)
        return canonicalPath
    }

    public func list(at path: RemotePath) throws -> [RemoteItem] {
        guard case .directory = try node(at: path) else { throw RemoteFileError.serverFailure(code: 4) }
        return try nodes.keys.filter { $0 != .root && $0.parent == path }.map(attributes(at:))
    }

    public func attributes(at path: RemotePath) throws -> RemoteItem {
        let node = try node(at: path)
        let size: UInt64? = if case .file(let data) = node { UInt64(data.count) } else { nil }
        return RemoteItem(
            path: path,
            kind: size == nil ? .directory : .file,
            size: size,
            permissions: permissions[path],
            modificationDate: nil
        )
    }

    public nonisolated func read(from path: RemotePath, offset: UInt64) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    continuation.yield(try await content(at: path).dropFirst(Int(offset)))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    public func write(to path: RemotePath, offset: UInt64, source: AsyncThrowingStream<Data, Error>) async throws {
        _ = try node(at: path.parent)
        var data = offset == 0 ? Data() : try content(at: path).prefix(Int(offset))
        nodes[path] = .file(Data(data))
        for try await piece in source {
            guard isConnected else { throw RemoteFileError.connectionLost }
            data.append(piece)
            nodes[path] = .file(Data(data))
        }
    }

    public func createDirectory(at path: RemotePath) throws {
        _ = try node(at: path.parent)
        guard nodes[path] == nil else { throw RemoteFileError.serverFailure(code: 4) }
        nodes[path] = .directory
    }

    public func move(from source: RemotePath, to destination: RemotePath) throws {
        _ = try node(at: source)
        _ = try node(at: destination.parent)
        guard nodes[destination] == nil else { throw RemoteFileError.serverFailure(code: 4) }
        for path in nodes.keys where path == source || path.rawValue.hasPrefix(source.rawValue + "/") {
            let moved = RemotePath(destination.rawValue + path.rawValue.dropFirst(source.rawValue.count))
            nodes[moved] = nodes.removeValue(forKey: path)
            permissions[moved] = permissions.removeValue(forKey: path)
        }
    }

    public func remove(at path: RemotePath) throws {
        if case .directory = try node(at: path), try !list(at: path).isEmpty {
            throw RemoteFileError.serverFailure(code: 4)
        }
        nodes[path] = nil
        permissions[path] = nil
    }

    public func setPermissions(_ newPermissions: FilePermissions, at path: RemotePath) throws {
        _ = try node(at: path)
        permissions[path] = newPermissions
    }

    public func disconnect() {
        isConnected = false
    }

    private func node(at path: RemotePath) throws -> Node {
        guard isConnected else { throw RemoteFileError.connectionLost }
        guard let node = nodes[path] else { throw RemoteFileError.notFound }
        return node
    }

    private func content(at path: RemotePath) throws -> Data {
        guard case .file(let data) = try node(at: path) else { throw RemoteFileError.serverFailure(code: 4) }
        return data
    }
}
