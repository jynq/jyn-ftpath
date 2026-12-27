import Foundation

public struct SavedServer: Codable, Hashable, Identifiable, Sendable {
    public enum Authentication: Codable, Hashable, Sendable {
        case password
        case privateKey(KeyFileReference)
    }

    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var username: String
    public var authentication: Authentication

    public init(
        id: UUID = UUID(),
        name: String = "",
        host: String,
        port: Int = 22,
        username: String,
        authentication: Authentication
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.authentication = authentication
    }

    public var displayName: String { name.isEmpty ? host : name }
}

public struct KeyFileReference: Codable, Hashable, Sendable {
    public var fileName: String
    public var bookmark: Data

    public init(fileName: String, bookmark: Data) {
        self.fileName = fileName
        self.bookmark = bookmark
    }
}
