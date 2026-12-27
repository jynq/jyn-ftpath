import Citadel
import Foundation
import NIOCore
import NIOFoundationCompat

struct OpenRemoteFile: @unchecked Sendable {
    private let file: SFTPFile

    init(_ file: SFTPFile) {
        self.file = file
    }

    func read(at offset: UInt64, length: Int) async throws -> Data {
        var result = Data()
        while result.count < length {
            let buffer = try await file.read(from: offset + UInt64(result.count), length: UInt32(length - result.count))
            guard buffer.readableBytes > 0 else { break }
            result.append(contentsOf: buffer.readableBytesView)
        }
        return result
    }

    func write(_ data: Data, at offset: UInt64) async throws {
        try await file.write(ByteBuffer(data: data), at: offset)
    }

    func close() async throws {
        try await file.close()
    }
}

actor PipelinedReader {
    static let chunkLength = 32_768

    private let open: @Sendable () async throws -> OpenRemoteFile
    private let maximumRequestsInFlight: Int
    private var file: OpenRemoteFile?
    private var offset: UInt64
    private var requests: [Task<Data, Error>] = []
    private var window = 1
    private var isFinished = false

    init(
        offset: UInt64,
        maximumRequestsInFlight: Int,
        open: @escaping @Sendable () async throws -> OpenRemoteFile
    ) {
        self.offset = offset
        self.maximumRequestsInFlight = maximumRequestsInFlight
        self.open = open
    }

    deinit {
        requests.forEach { $0.cancel() }
        if let file { Task { try? await file.close() } }
    }

    func next() async throws -> Data? {
        guard !isFinished else { return nil }
        do {
            let file = try await openedFile()
            while requests.count < window { requests.append(startRequest(on: file)) }
            window = min(window * 2, maximumRequestsInFlight)
            let data = try await requests.removeFirst().value
            if data.count < Self.chunkLength { await finish() }
            return data.isEmpty ? nil : data
        } catch {
            await finish()
            throw SFTPErrorTranslation.translate(error)
        }
    }

    private func openedFile() async throws -> OpenRemoteFile {
        if let file { return file }
        let opened = try await open()
        file = opened
        return opened
    }

    private func startRequest(on file: OpenRemoteFile) -> Task<Data, Error> {
        let requestOffset = offset
        offset += UInt64(Self.chunkLength)
        return Task { try await file.read(at: requestOffset, length: Self.chunkLength) }
    }

    private func finish() async {
        isFinished = true
        for request in requests { _ = await request.result }
        requests = []
        let finishedFile = file
        file = nil
        try? await finishedFile?.close()
    }
}

struct PipelinedWriter {
    static let chunkLength = 32_000

    let file: OpenRemoteFile
    let maximumRequestsInFlight: Int

    func write(_ source: AsyncThrowingStream<Data, Error>, from startOffset: UInt64) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            var offset = startOffset
            var requestsInFlight = 0
            for try await piece in source {
                var remaining = piece[...]
                while !remaining.isEmpty {
                    if requestsInFlight == maximumRequestsInFlight {
                        try await group.next()
                        requestsInFlight -= 1
                    }
                    let chunk = Data(remaining.prefix(Self.chunkLength))
                    let chunkOffset = offset
                    group.addTask { try await file.write(chunk, at: chunkOffset) }
                    requestsInFlight += 1
                    offset += UInt64(chunk.count)
                    remaining = remaining.dropFirst(chunk.count)
                }
            }
            try await group.waitForAll()
        }
    }
}
