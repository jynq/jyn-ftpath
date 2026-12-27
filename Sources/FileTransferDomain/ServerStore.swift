import Foundation

public actor ServerStore {
    private let file: JSONFile<[SavedServer]>

    public init(file: URL) {
        self.file = JSONFile(url: file, emptyValue: [])
    }

    public func servers() throws -> [SavedServer] {
        try file.read()
    }

    public func save(_ server: SavedServer) throws {
        var servers = try file.read()
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        try file.write(servers)
    }

    public func remove(_ identifier: UUID) throws {
        try file.write(file.read().filter { $0.id != identifier })
    }
}
