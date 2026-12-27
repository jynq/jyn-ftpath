import Citadel
import Crypto
import FileTransferDomain
import Foundation
import Logging
import NIOConcurrencyHelpers
import NIOCore
@preconcurrency import NIOSSH
import RemoteFileSystem

public struct SFTPEndpoint: Hashable, Sendable {
    public let host: String
    public let port: Int
    public let username: String

    public init(host: String, port: Int = 22, username: String) {
        self.host = host
        self.port = port
        self.username = username
    }
}

public enum SFTPCredential: Sendable {
    case password(String)
    case privateKey(SSHPrivateKey)
}

struct SFTPConnection: @unchecked Sendable {
    // NIOSSH uses the maximum packet size as the receive window, which limits the download speed.
    private static let receiveWindowLength = 4 * 1024 * 1024

    let sshClient: SSHClient
    let sftpClient: SFTPClient

    static func open(
        to endpoint: SFTPEndpoint,
        credential: SFTPCredential,
        verifyHostKey: @escaping @Sendable (HostKey) -> Bool
    ) async throws -> SFTPConnection {
        let isHostKeyRejected = NIOLockedValueBox(false)
        var settings = SSHClientSettings(
            host: endpoint.host,
            port: endpoint.port,
            authenticationMethod: { credential.authenticationMethod(username: endpoint.username) },
            hostKeyValidator: .custom(HostKeyVerification(verify: verifyHostKey, isRejected: isHostKeyRejected))
        )
        settings.protocolOptions = [.maximumPacketSize(receiveWindowLength)]
        settings.connectTimeout = .seconds(15)
        do {
            let sshClient = try await SSHClient.connect(to: settings)
            do {
                return SFTPConnection(sshClient: sshClient, sftpClient: try await openChannel(on: sshClient))
            } catch {
                try? await sshClient.close()
                throw error
            }
        } catch {
            if isHostKeyRejected.withLockedValue({ $0 }) { throw RemoteFileError.hostKeyRejected }
            throw error is SSHClientError ? RemoteFileError.authenticationFailed : RemoteFileError.connectionFailed
        }
    }

    func openChannel() async throws -> SFTPClient {
        try await Self.openChannel(on: sshClient)
    }

    private static func openChannel(on sshClient: SSHClient) async throws -> SFTPClient {
        try await sshClient.openSFTP(logger: Logger(label: "sftp") { _ in SwiftLogNoOpLogHandler() })
    }

    // Closing an SFTP channel waits for the server, so the connection is closed first.
    func close() async {
        try? await sshClient.close()
        try? await sftpClient.close()
    }
}

private struct HostKeyVerification: NIOSSHClientServerAuthenticationDelegate, Sendable {
    let verify: @Sendable (HostKey) -> Bool
    let isRejected: NIOLockedValueBox<Bool>

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        if verify(HostKey(hostKey)) {
            validationCompletePromise.succeed(())
        } else {
            isRejected.withLockedValue { $0 = true }
            validationCompletePromise.fail(RemoteFileError.hostKeyRejected)
        }
    }
}

private extension SFTPCredential {
    func authenticationMethod(username: String) -> SSHAuthenticationMethod {
        switch self {
        case .password(let password): .passwordBased(username: username, password: password)
        case .privateKey(let key): .custom(PrivateKeyAuthentication(username: username, key: key))
        }
    }
}

private struct PrivateKeyAuthentication: NIOSSHClientUserAuthenticationDelegate, Sendable {
    let username: String
    let key: SSHPrivateKey

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard availableMethods.contains(.publicKey) else {
            nextChallengePromise.fail(SSHClientError.unsupportedPrivateKeyAuthentication)
            return
        }
        nextChallengePromise.succeed(
            .init(username: username, serviceName: "", offer: .privateKey(.init(privateKey: key.authenticationKey)))
        )
    }
}

private extension HostKey {
    init(_ publicKey: NIOSSHPublicKey) {
        let text = String(openSSHPublicKey: publicKey)
        let encodedKey = text.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let digest = SHA256.hash(data: Data(base64Encoded: encodedKey) ?? Data())
        let fingerprint = Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
        self.init(openSSHPublicKey: text, fingerprint: "SHA256:" + fingerprint)
    }
}
