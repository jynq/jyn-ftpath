import Foundation
import Observation
import RemoteFileSystem
import SFTPTransport
import os

@MainActor
@Observable
final class ConnectionModel {
    enum AuthenticationMethod: Hashable {
        case password
        case privateKey
    }

    var host = ""
    var port = 22
    var username = ""
    var authenticationMethod = AuthenticationMethod.privateKey
    var password = ""
    var passphrase = ""
    private(set) var privateKeyName: String?
    private(set) var isConnecting = false
    private(set) var items: [RemoteItem] = []
    private(set) var currentPath = RemotePath(".")
    private(set) var fileSystem: (any RemoteFileSystem)?
    var errorMessage: LocalizedStringResource?
    var unknownHostKey: SSHHostKey?

    private var privateKeyText: String?
    private var trustedHostKeys: Set<SSHHostKey> = []

    var isConnected: Bool { fileSystem != nil }

    var canConnect: Bool {
        !isConnecting && !host.isEmpty && !username.isEmpty
            && (authenticationMethod == .password || privateKeyText != nil)
    }

    func loadPrivateKey(from result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let isAccessing = url.startAccessingSecurityScopedResource()
            defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
            privateKeyText = try String(contentsOf: url, encoding: .utf8)
            privateKeyName = url.lastPathComponent
        } catch {
            errorMessage = "error.keyUnreadable"
        }
    }

    func connect() async {
        isConnecting = true
        defer { isConnecting = false }
        let endpoint = SFTPEndpoint(host: host, port: port, username: username)
        let trustedHostKeys = trustedHostKeys
        let presentedHostKey = OSAllocatedUnfairLock<SSHHostKey?>(initialState: nil)
        do {
            let connected = try await SFTPFileSystem.connect(to: endpoint, credential: credential()) { hostKey in
                presentedHostKey.withLock { $0 = hostKey }
                return trustedHostKeys.contains(hostKey)
            }
            fileSystem = connected
            await open(currentPath)
        } catch RemoteFileError.hostKeyRejected {
            unknownHostKey = presentedHostKey.withLock { $0 }
        } catch {
            errorMessage = ErrorDescription.message(for: error)
        }
    }

    func trustHostKeyAndConnect(_ hostKey: SSHHostKey) async {
        trustedHostKeys.insert(hostKey)
        await connect()
    }

    func open(_ path: RemotePath) async {
        guard let fileSystem else { return }
        do {
            items = try await fileSystem.list(at: path).sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            currentPath = path
        } catch {
            errorMessage = ErrorDescription.message(for: error)
        }
    }

    func disconnect() async {
        await fileSystem?.disconnect()
        fileSystem = nil
        items = []
        currentPath = RemotePath(".")
    }

    private func credential() throws -> SFTPCredential {
        switch authenticationMethod {
        case .password:
            return .password(password)
        case .privateKey:
            let key = try SSHPrivateKey(openSSH: privateKeyText ?? "", passphrase: passphrase)
            return .privateKey(key)
        }
    }
}
