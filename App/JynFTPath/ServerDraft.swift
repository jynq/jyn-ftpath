import FileTransferDomain
import Foundation

struct ServerDraft: Equatable {
    enum Method: Hashable {
        case password
        case privateKey
    }

    var id = UUID()
    var name = ""
    var host = ""
    var port = 22
    var username = ""
    var method = Method.privateKey
    var keyFile: KeyFileReference?
    var secret = ""
    var remembersSecret = true

    init() {}

    init(_ server: SavedServer) {
        id = server.id
        name = server.name
        host = server.host
        port = server.port
        username = server.username
        switch server.authentication {
        case .password:
            method = .password
        case .privateKey(let reference):
            method = .privateKey
            keyFile = reference
        }
    }

    var server: SavedServer? {
        let trimmedHost = host.trimmingCharacters(in: .whitespaces)
        let trimmedUsername = username.trimmingCharacters(in: .whitespaces)
        guard !trimmedHost.isEmpty, !trimmedUsername.isEmpty, (1...65_535).contains(port) else { return nil }
        let authentication: SavedServer.Authentication
        switch method {
        case .password:
            authentication = .password
        case .privateKey:
            guard let keyFile else { return nil }
            authentication = .privateKey(keyFile)
        }
        return SavedServer(
            id: id,
            name: name.trimmingCharacters(in: .whitespaces),
            host: trimmedHost,
            port: port,
            username: trimmedUsername,
            authentication: authentication
        )
    }
}
