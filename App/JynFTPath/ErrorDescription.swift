import FileTransferDomain
import Foundation
import PlatformSecurity
import RemoteFileSystem
import SFTPTransport

enum ErrorDescription {
    static func message(for error: Error) -> LocalizedStringResource {
        switch error {
        case let error as RemoteFileError: message(for: error)
        case let error as SSHPrivateKeyError: message(for: error)
        case let error as ConnectionError: message(for: error)
        case FileBrowserError.invalidName: "error.invalidName"
        case FileBrowserError.nameTaken: "error.nameTaken"
        case let failure as TransferFailure: message(for: failure)
        case is KeychainError: "error.keychain"
        case is DecodingError: "error.storeDamaged"
        default: "error.unknown"
        }
    }

    static func message(for failure: TransferFailure) -> LocalizedStringResource {
        switch failure {
        case .file(let error): message(for: error)
        case .nameTaken: "error.nameTaken"
        case .sourceChanged: "error.sourceChanged"
        case .incomplete: "error.incomplete"
        case .noSpace: "error.noSpace"
        case .connection: "error.connectionLost"
        case .unknown: "error.unknown"
        }
    }

    private static func message(for error: ConnectionError) -> LocalizedStringResource {
        switch error {
        case .passwordRequired: "error.passwordRequired"
        case .unknownHostKey, .changedHostKey: "error.hostKeyRejected"
        case .keyFileUnavailable: "error.keyUnreadable"
        }
    }

    private static func message(for error: RemoteFileError) -> LocalizedStringResource {
        switch error {
        case .notFound: "error.notFound"
        case .permissionDenied: "error.permissionDenied"
        case .authenticationFailed: "error.authenticationFailed"
        case .hostKeyRejected: "error.hostKeyRejected"
        case .connectionFailed: "error.connectionFailed"
        case .connectionLost: "error.connectionLost"
        case .unsupportedOperation: "error.unsupportedOperation"
        case .serverFailure: "error.serverFailure"
        }
    }

    private static func message(for error: SSHPrivateKeyError) -> LocalizedStringResource {
        switch error {
        case .invalidFormat: "error.keyInvalid"
        case .passphraseRequired: "error.passphraseRequired"
        case .wrongPassphrase: "error.wrongPassphrase"
        case .unsupportedCipher, .unsupportedKeyType: "error.keyUnsupported"
        }
    }
}
