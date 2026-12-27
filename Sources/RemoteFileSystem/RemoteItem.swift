import Foundation

public struct FilePermissions: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue & 0o7777
    }
}

public struct RemoteItem: Hashable, Identifiable, Sendable {
    public enum Kind: Hashable, Sendable {
        case file
        case directory
        case symbolicLink
        case other
    }

    public let path: RemotePath
    public let kind: Kind
    public let size: UInt64?
    public let permissions: FilePermissions?
    public let modificationDate: Date?

    public var id: RemotePath { path }
    public var name: String { path.name }

    public init(
        path: RemotePath,
        kind: Kind,
        size: UInt64?,
        permissions: FilePermissions?,
        modificationDate: Date?
    ) {
        self.path = path
        self.kind = kind
        self.size = size
        self.permissions = permissions
        self.modificationDate = modificationDate
    }
}
