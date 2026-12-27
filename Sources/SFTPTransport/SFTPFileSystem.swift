import Citadel
import FileTransferDomain
import Foundation
import RemoteFileSystem

public final class SFTPFileSystem: RemoteFileSystem {
    private let connection: SFTPConnection
    private let directoryListingChannels: DirectoryListingChannels
    private let maximumRequestsInFlight: Int

    private var client: SFTPClient { connection.sftpClient }

    private init(connection: SFTPConnection, maximumRequestsInFlight: Int) {
        self.connection = connection
        directoryListingChannels = DirectoryListingChannels(connection: connection)
        self.maximumRequestsInFlight = maximumRequestsInFlight
    }

    public static func connect(
        to endpoint: SFTPEndpoint,
        credential: SFTPCredential,
        maximumRequestsInFlight: Int = 64,
        verifyHostKey: @escaping @Sendable (HostKey) -> Bool
    ) async throws -> SFTPFileSystem {
        let connection = try await SFTPConnection.open(to: endpoint, credential: credential, verifyHostKey: verifyHostKey)
        return SFTPFileSystem(connection: connection, maximumRequestsInFlight: max(1, maximumRequestsInFlight))
    }

    public func canonicalPath(of path: RemotePath) async throws -> RemotePath {
        try await perform { RemotePath(try await client.getRealPath(atPath: path.rawValue)) }
    }

    public func list(at path: RemotePath) async throws -> [RemoteItem] {
        try await perform {
            try await directoryListingChannels.list(atPath: path.rawValue)
                .filter { $0.filename != "." && $0.filename != ".." }
                .map { RemoteItem(path: path.appending($0.filename), attributes: $0.attributes) }
        }
    }

    public func attributes(at path: RemotePath) async throws -> RemoteItem {
        try await perform {
            RemoteItem(path: path, attributes: try await client.getAttributes(at: path.rawValue))
        }
    }

    public func read(from path: RemotePath, offset: UInt64) -> AsyncThrowingStream<Data, Error> {
        let reader = PipelinedReader(offset: offset, maximumRequestsInFlight: maximumRequestsInFlight) { [client] in
            OpenRemoteFile(try await client.openFile(filePath: path.rawValue, flags: .read))
        }
        return AsyncThrowingStream { try await reader.next() }
    }

    public func write(to path: RemotePath, offset: UInt64, source: AsyncThrowingStream<Data, Error>) async throws {
        try await perform {
            let flags: SFTPOpenFileFlags = offset == 0 ? [.write, .create, .truncate] : [.write, .create]
            let file = OpenRemoteFile(try await client.openFile(filePath: path.rawValue, flags: flags))
            do {
                try await PipelinedWriter(file: file, maximumRequestsInFlight: maximumRequestsInFlight)
                    .write(source, from: offset)
            } catch {
                try? await file.close()
                throw error
            }
            try await file.close()
        }
    }

    public func createDirectory(at path: RemotePath) async throws {
        try await perform { try await client.createDirectory(atPath: path.rawValue) }
    }

    public func move(from source: RemotePath, to destination: RemotePath) async throws {
        try await perform { try await client.rename(at: source.rawValue, to: destination.rawValue) }
    }

    public func remove(at path: RemotePath) async throws {
        try await perform {
            do {
                try await client.remove(at: path.rawValue)
            } catch {
                guard try await attributes(at: path).kind == .directory else { throw error }
                try await client.rmdir(at: path.rawValue)
            }
        }
    }

    public func setPermissions(_ permissions: FilePermissions, at path: RemotePath) async throws {
        try await perform {
            var attributes = SFTPFileAttributes()
            attributes.permissions = UInt32(permissions.rawValue)
            try await client.setAttributes(at: path.rawValue, to: attributes)
        }
    }

    public func disconnect() async {
        await directoryListingChannels.close()
        await connection.close()
    }

    private func perform<Result>(_ operation: () async throws -> Result) async throws -> Result {
        do {
            return try await operation()
        } catch {
            throw SFTPErrorTranslation.translate(error)
        }
    }
}

private extension RemoteItem {
    init(path: RemotePath, attributes: SFTPFileAttributes) {
        self.init(
            path: path,
            kind: Kind(mode: attributes.permissions),
            size: attributes.size,
            permissions: attributes.permissions.map { FilePermissions(rawValue: UInt16(truncatingIfNeeded: $0)) },
            modificationDate: attributes.accessModificationTime?.modificationTime
        )
    }
}

private extension RemoteItem.Kind {
    init(mode: UInt32?) {
        switch (mode ?? 0) & 0o170000 {
        case 0o100000: self = .file
        case 0o040000: self = .directory
        case 0o120000: self = .symbolicLink
        default: self = .other
        }
    }
}
