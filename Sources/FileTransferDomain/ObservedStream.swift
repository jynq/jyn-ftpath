import Foundation

private final class PieceSource: @unchecked Sendable {
    private var iterator: AsyncThrowingStream<Data, Error>.Iterator
    private let pieceLength: Int
    private var remainder = Data()

    init(_ stream: AsyncThrowingStream<Data, Error>, pieceLength: Int) {
        iterator = stream.makeAsyncIterator()
        self.pieceLength = pieceLength
    }

    func next() async throws -> Data? {
        while remainder.isEmpty {
            guard let piece = try await iterator.next() else { return nil }
            remainder = piece
        }
        let piece = remainder.prefix(pieceLength)
        remainder = remainder.dropFirst(pieceLength)
        return Data(piece)
    }
}

extension AsyncThrowingStream where Element == Data, Failure == Error {
    package func observed(
        pieceLength: Int = 32_000, onPiece: @escaping @Sendable (Data?) async throws -> Void
    ) -> AsyncThrowingStream<Data, Error> {
        let source = PieceSource(self, pieceLength: pieceLength)
        return AsyncThrowingStream {
            let piece = try await source.next()
            try await onPiece(piece)
            return piece
        }
    }
}
