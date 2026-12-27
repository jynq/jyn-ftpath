import FileTransferDomain
import Foundation
import PlatformSecurity
import SFTPTransport

struct AppEnvironment: Sendable {
    let connectionService: ConnectionService
    let serverStore: ServerStore
    let bookmarkManager: BookmarkManager

    init(directory: URL, keychainService: String) {
        #if DEBUG
        let storage = KeychainService.Storage.loginKeychain
        #else
        let storage = KeychainService.Storage.dataProtection
        #endif
        bookmarkManager = BookmarkManager()
        serverStore = ServerStore(file: directory.appending(path: "servers.json"))
        connectionService = ConnectionService(
            connector: SFTPConnector(),
            secretStore: KeychainService(service: keychainService, storage: storage),
            keyFileReader: bookmarkManager,
            serverStore: serverStore,
            hostKeyStore: HostKeyStore(file: directory.appending(path: "trusted-host-keys.json"))
        )
    }

    static let live = AppEnvironment(
        directory: .applicationSupportDirectory.appending(path: "Connections"),
        keychainService: "pl.com.jyn.ftpath"
    )
}
