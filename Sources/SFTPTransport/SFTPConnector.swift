import FileTransferDomain
import RemoteFileSystem

public struct SFTPConnector: RemoteConnector {
    public init() {}

    public func connect(
        _ request: ConnectionRequest,
        verifyHostKey: @escaping @Sendable (HostKey) -> Bool
    ) async throws -> any RemoteFileSystem {
        let credential: SFTPCredential = switch request.credential {
        case .password(let password): .password(password)
        case .privateKey(let text, let passphrase): .privateKey(try SSHPrivateKey(openSSH: text, passphrase: passphrase))
        }
        return try await SFTPFileSystem.connect(
            to: SFTPEndpoint(host: request.host, port: request.port, username: request.username),
            credential: credential,
            verifyHostKey: verifyHostKey
        )
    }
}
