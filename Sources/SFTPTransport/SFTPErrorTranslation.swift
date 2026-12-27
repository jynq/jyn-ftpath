import Citadel
import NIOCore
import NIOSSH
import RemoteFileSystem

enum SFTPErrorTranslation {
    static func translate(_ error: Error) -> Error {
        switch error {
        case let status as SFTPMessage.Status: return translate(status)
        case SFTPError.errorStatus(let status): return translate(status)
        case is SFTPError, is ChannelError, is IOError, is NIOSSHError: return RemoteFileError.connectionLost
        default: return error
        }
    }

    private static func translate(_ status: SFTPMessage.Status) -> RemoteFileError {
        switch status.errorCode {
        case .noSuchFile: .notFound
        case .permissionDenied: .permissionDenied
        case .noConnection, .connectionLost: .connectionLost
        case .unsupportedOperation: .unsupportedOperation
        default: .serverFailure(code: status.errorCode.rawValue)
        }
    }
}
