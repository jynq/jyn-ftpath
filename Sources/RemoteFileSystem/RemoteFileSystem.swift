import Foundation

public protocol RemoteFileSystem: Sendable {
    func canonicalPath(of path: RemotePath) async throws -> RemotePath
    func list(at path: RemotePath) async throws -> [RemoteItem]
    func attributes(at path: RemotePath) async throws -> RemoteItem
    func read(from path: RemotePath, offset: UInt64) -> AsyncThrowingStream<Data, Error>
    func write(to path: RemotePath, offset: UInt64, source: AsyncThrowingStream<Data, Error>) async throws
    func createDirectory(at path: RemotePath) async throws
    func move(from source: RemotePath, to destination: RemotePath) async throws
    func remove(at path: RemotePath) async throws
    func removeTree(at item: RemoteItem) async throws
    func setPermissions(_ permissions: FilePermissions, at path: RemotePath) async throws
    func disconnect() async
}

public extension RemoteFileSystem {
    func removeTree(at item: RemoteItem) async throws {
        if item.kind == .directory {
            for child in try await list(at: item.path) { try await removeTree(at: child) }
        }
        try await remove(at: item.path)
    }
}

public enum RemoteFileError: Error, Hashable, Sendable {
    case notFound
    case permissionDenied
    case authenticationFailed
    case hostKeyRejected
    case connectionFailed
    case connectionLost
    case unsupportedOperation
    case serverFailure(code: UInt32)
}
