import Foundation
import RemoteFileSystem

public struct TransferRequest: Hashable, Sendable {
    public enum Direction: Hashable, Sendable {
        case upload
        case download
    }

    public let direction: Direction
    public let source: RemotePath
    public let destination: RemotePath
    public let size: UInt64
    public let replacesExisting: Bool

    public init(
        direction: Direction, source: RemotePath, destination: RemotePath, size: UInt64, replacesExisting: Bool = false
    ) {
        self.direction = direction
        self.source = source
        self.destination = destination
        self.size = size
        self.replacesExisting = replacesExisting
    }
}

public enum TransferFailure: Error, Hashable, Sendable {
    case file(RemoteFileError)
    case nameTaken
    case sourceChanged
    case incomplete
    case noSpace
    case connection
    case unknown
}

public struct Transfer: Hashable, Identifiable, Sendable {
    public enum State: Hashable, Sendable {
        case waiting
        case running
        case reconnecting
        case finished
        case cancelled
        case failed(TransferFailure)

        public var isActive: Bool {
            switch self {
            case .waiting, .running, .reconnecting: true
            case .finished, .cancelled, .failed: false
            }
        }
    }

    public let id: UUID
    public let request: TransferRequest
    public internal(set) var state = State.waiting
    public internal(set) var size: UInt64
    public internal(set) var transferredBytes: UInt64 = 0

    init(request: TransferRequest) {
        id = UUID()
        self.request = request
        size = request.size
    }
}
