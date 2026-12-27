import Foundation
import RemoteFileSystem

public struct LocalFileSystem: RemoteFileSystem {
    private static let pieceLength = 1 << 20

    public init() {}

    public func canonicalPath(of path: RemotePath) async throws -> RemotePath {
        RemotePath(URL(fileURLWithPath: path.rawValue).standardizedFileURL.path)
    }

    public func list(at path: RemotePath) async throws -> [RemoteItem] {
        try translatingErrors {
            try FileManager.default.contentsOfDirectory(atPath: path.rawValue).compactMap { name in
                let itemPath = path.appending(name)
                var status = stat()
                guard lstat(itemPath.rawValue, &status) == 0 else { return nil }
                return RemoteItem(path: itemPath, status: status)
            }
        }
    }

    public func attributes(at path: RemotePath) async throws -> RemoteItem {
        try translatingErrors {
            var status = stat()
            guard stat(path.rawValue, &status) == 0 else { throw systemError() }
            return RemoteItem(path: path, status: status)
        }
    }

    public func read(from path: RemotePath, offset: UInt64) -> AsyncThrowingStream<Data, Error> {
        let reader = LocalFileReader(path: path, offset: offset, pieceLength: Self.pieceLength)
        return AsyncThrowingStream { try await reader.next() }
    }

    public func write(to path: RemotePath, offset: UInt64, source: AsyncThrowingStream<Data, Error>) async throws {
        let file = try translatingErrors {
            let flags = O_WRONLY | O_CREAT | O_CLOEXEC | (offset == 0 ? O_TRUNC : 0)
            let descriptor = open(path.rawValue, flags, 0o644)
            guard descriptor >= 0 else { throw systemError() }
            return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        }
        try translatingErrors { try file.seek(toOffset: offset) }
        for try await piece in source { try translatingErrors { try file.write(contentsOf: piece) } }
        try translatingErrors { try file.close() }
    }

    public func createDirectory(at path: RemotePath) async throws {
        try translatingErrors {
            try FileManager.default.createDirectory(atPath: path.rawValue, withIntermediateDirectories: false)
        }
    }

    public func move(from source: RemotePath, to destination: RemotePath) async throws {
        try translatingErrors {
            try FileManager.default.moveItem(atPath: source.rawValue, toPath: destination.rawValue)
        }
    }

    public func remove(at path: RemotePath) async throws {
        try translatingErrors {
            var status = stat()
            guard lstat(path.rawValue, &status) == 0 else { throw systemError() }
            let isDirectory = RemoteItem(path: path, status: status).kind == .directory
            guard (isDirectory ? rmdir(path.rawValue) : unlink(path.rawValue)) == 0 else { throw systemError() }
        }
    }

    #if os(macOS)
    public func removeTree(at item: RemoteItem) async throws {
        try translatingErrors {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: item.path.rawValue), resultingItemURL: nil)
        }
    }
    #endif

    public func setPermissions(_ permissions: FilePermissions, at path: RemotePath) async throws {
        try translatingErrors {
            guard chmod(path.rawValue, mode_t(permissions.rawValue)) == 0 else { throw systemError() }
        }
    }

    public func disconnect() async {}
}

private actor LocalFileReader {
    private let path: RemotePath
    private let offset: UInt64
    private let pieceLength: Int
    private var file: FileHandle?

    init(path: RemotePath, offset: UInt64, pieceLength: Int) {
        self.path = path
        self.offset = offset
        self.pieceLength = pieceLength
    }

    func next() throws -> Data? {
        try translatingErrors {
            let file = try openedFile()
            guard let piece = try file.read(upToCount: pieceLength), !piece.isEmpty else { return nil }
            return piece
        }
    }

    private func openedFile() throws -> FileHandle {
        if let file { return file }
        let opened = try FileHandle(forReadingFrom: URL(fileURLWithPath: path.rawValue))
        try opened.seek(toOffset: offset)
        file = opened
        return opened
    }
}

private func systemError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}

private func translatingErrors<Result>(_ operation: () throws -> Result) throws -> Result {
    do {
        return try operation()
    } catch let error as POSIXError {
        switch error.code {
        case .ENOENT, .ENOTDIR: throw RemoteFileError.notFound
        case .EACCES, .EPERM, .EROFS: throw RemoteFileError.permissionDenied
        default: throw error
        }
    } catch let error as CocoaError {
        switch error.code {
        case .fileNoSuchFile, .fileReadNoSuchFile: throw RemoteFileError.notFound
        case .fileReadNoPermission, .fileWriteNoPermission, .fileWriteVolumeReadOnly: throw RemoteFileError.permissionDenied
        default: throw error
        }
    }
}

private extension RemoteItem {
    init(path: RemotePath, status: stat) {
        #if canImport(Darwin)
        let modification = status.st_mtimespec
        #else
        let modification = status.st_mtim
        #endif
        let kind: Kind = switch mode_t(status.st_mode) & S_IFMT {
        case S_IFREG: .file
        case S_IFDIR: .directory
        case S_IFLNK: .symbolicLink
        default: .other
        }
        self.init(
            path: path,
            kind: kind,
            size: UInt64(status.st_size),
            permissions: FilePermissions(rawValue: UInt16(truncatingIfNeeded: status.st_mode)),
            modificationDate: Date(
                timeIntervalSince1970: TimeInterval(modification.tv_sec) + TimeInterval(modification.tv_nsec) / 1e9
            )
        )
    }
}
