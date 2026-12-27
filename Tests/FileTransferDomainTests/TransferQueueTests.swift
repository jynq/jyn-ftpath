import FileTransferDomain
import Foundation
import RemoteFileSystem
import RemoteFileSystemTesting
import Testing

func pieces(_ data: Data, pieceLength: Int = 1_000) -> AsyncThrowingStream<Data, Error> {
    AsyncThrowingStream { continuation in
        for start in stride(from: 0, to: data.count, by: pieceLength) {
            continuation.yield(data.subdata(in: start..<min(start + pieceLength, data.count)))
        }
        continuation.finish()
    }
}

func content(of path: RemotePath, in fileSystem: any RemoteFileSystem) async throws -> Data {
    var data = Data()
    for try await piece in fileSystem.read(from: path, offset: 0) { data.append(piece) }
    return data
}

private actor ServerControl {
    private(set) var openedConnections = 0
    private(set) var writeOffsets: [UInt64] = []
    private(set) var highestConcurrency = 0
    private var concurrency = 0
    private var remainingFailures: Int
    private let bytesBeforeFailure: Int
    private let failsToOpen: Bool
    private let lostMoveResponse: Int?
    private var startedMoves = 0
    private(set) var isPaused: Bool

    init(
        failures: Int = 0, bytesBeforeFailure: Int = 0, failsToOpen: Bool = false, isPaused: Bool = false,
        lostMoveResponse: Int? = nil
    ) {
        self.lostMoveResponse = lostMoveResponse
        remainingFailures = failures
        self.bytesBeforeFailure = bytesBeforeFailure
        self.failsToOpen = failsToOpen
        self.isPaused = isPaused
    }

    func open() throws {
        openedConnections += 1
        if failsToOpen { throw RemoteFileError.connectionFailed }
    }

    func beginWrite(at offset: UInt64) -> Int? {
        writeOffsets.append(offset)
        concurrency += 1
        highestConcurrency = max(highestConcurrency, concurrency)
        guard remainingFailures > 0 else { return nil }
        remainingFailures -= 1
        return bytesBeforeFailure
    }

    func losesResponseToMove() -> Bool {
        startedMoves += 1
        return startedMoves == lostMoveResponse
    }

    func endWrite() { concurrency -= 1 }
    func resume() { isPaused = false }
}

private actor ByteCounter {
    private var total = 0

    func add(_ count: Int) -> Int {
        total += count
        return total
    }
}

private struct ControlledServer: RemoteFileSystem {
    let storage: InMemoryFileSystem
    let control: ServerControl
    private let connection = Connection()

    private actor Connection {
        private(set) var isOpen = true
        func close() { isOpen = false }
    }

    init(storage: InMemoryFileSystem, control: ServerControl) {
        self.storage = storage
        self.control = control
    }

    func write(to path: RemotePath, offset: UInt64, source: AsyncThrowingStream<Data, Error>) async throws {
        let failureLimit = await control.beginWrite(at: offset)
        do {
            let written = ByteCounter()
            let control = control
            let connection = connection
            try await storage.write(to: path, offset: offset, source: source.observed { piece in
                while await control.isPaused {
                    guard await connection.isOpen else { throw RemoteFileError.connectionLost }
                    try await Task.sleep(for: .milliseconds(2))
                }
                let total = await written.add(piece?.count ?? 0)
                if let failureLimit, total > failureLimit { throw RemoteFileError.connectionLost }
            })
        } catch {
            await control.endWrite()
            throw error
        }
        await control.endWrite()
    }

    func canonicalPath(of path: RemotePath) async throws -> RemotePath { try await storage.canonicalPath(of: path) }
    func list(at path: RemotePath) async throws -> [RemoteItem] { try await storage.list(at: path) }
    func attributes(at path: RemotePath) async throws -> RemoteItem { try await storage.attributes(at: path) }
    func read(from path: RemotePath, offset: UInt64) -> AsyncThrowingStream<Data, Error> { storage.read(from: path, offset: offset) }
    func createDirectory(at path: RemotePath) async throws { try await storage.createDirectory(at: path) }
    func move(from source: RemotePath, to destination: RemotePath) async throws {
        try await storage.move(from: source, to: destination)
        if await control.losesResponseToMove() { throw RemoteFileError.connectionLost }
    }
    func remove(at path: RemotePath) async throws { try await storage.remove(at: path) }
    func setPermissions(_ permissions: FilePermissions, at path: RemotePath) async throws { try await storage.setPermissions(permissions, at: path) }
    func disconnect() async { await connection.close() }
}

@Suite struct TransferQueueTests {
    private let local = InMemoryFileSystem()
    private let server = InMemoryFileSystem()

    private func queue(_ control: ServerControl, change: (inout TransferQueue.Settings) -> Void = { _ in }) -> TransferQueue {
        var settings = TransferQueue.Settings()
        settings.reconnectDelays = [.milliseconds(1), .milliseconds(1)]
        change(&settings)
        let server = server
        return TransferQueue(localFileSystem: local, settings: settings) {
            try await control.open()
            return ControlledServer(storage: server, control: control)
        }
    }

    private func upload(
        _ name: String, size: Int, replacesExisting: Bool = false
    ) async throws -> (request: TransferRequest, data: Data) {
        let data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 / 3 + name.count) })
        let path = RemotePath("/" + name)
        try await local.write(to: path, offset: 0, source: pieces(data))
        let request = TransferRequest(
            direction: .upload, source: path, destination: path, size: UInt64(size), replacesExisting: replacesExisting
        )
        return (request, data)
    }

    @Test(arguments: [0, 1, 50_000]) func uploadsFileAndLeavesNoTemporaryFile(size: Int) async throws {
        let (request, data) = try await upload("file", size: size)
        let queue = queue(ServerControl())
        let identifier = await queue.add([request])[0]
        #expect(await queue.waitUntilInactive(identifier) == .finished)
        #expect(try await content(of: request.destination, in: server) == data)
        #expect(try await server.list(at: .root).map(\.name) == ["file"])
        #expect(await queue.transfers().first?.transferredBytes == UInt64(size))
    }

    @Test func downloadsFile() async throws {
        try await server.write(to: RemotePath("/file"), offset: 0, source: pieces(Data("text".utf8)))
        let queue = queue(ServerControl())
        let identifier = await queue.add([
            TransferRequest(direction: .download, source: RemotePath("/file"), destination: RemotePath("/copy"), size: 4),
        ])[0]
        #expect(await queue.waitUntilInactive(identifier) == .finished)
        #expect(try await content(of: RemotePath("/copy"), in: local) == Data("text".utf8))
    }

    @Test func runsAtMostThreeTransfersAtOnce() async throws {
        let control = ServerControl(isPaused: true)
        let queue = queue(control)
        var requests: [TransferRequest] = []
        for index in 0..<8 { requests.append(try await upload("file\(index)", size: 10).request) }
        let identifiers = await queue.add(requests)
        while await control.highestConcurrency < 3 { try await Task.sleep(for: .milliseconds(1)) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await queue.transfers().filter { $0.state == .waiting }.count == 5)
        await control.resume()
        for identifier in identifiers { #expect(await queue.waitUntilInactive(identifier) == .finished) }
        #expect(await control.highestConcurrency == 3)
        #expect(await control.openedConnections == 1)
    }

    @Test func resumesInsteadOfStartingAgain() async throws {
        let size = 10_000_000
        let (request, data) = try await upload("file", size: size)
        let control = ServerControl(failures: 1, bytesBeforeFailure: 8_000_000)
        let queue = queue(control)
        let identifier = await queue.add([request])[0]
        #expect(await queue.waitUntilInactive(identifier) == .finished)
        #expect(try await content(of: request.destination, in: server) == data)
        let offsets = await control.writeOffsets
        #expect(offsets.count == 2)
        #expect(offsets[1] > 0 && offsets[1] < 8_000_000)
        #expect(await control.openedConnections == 2)
    }

    @Test func startsAgainWhenSourceChangedDuringBreak() async throws {
        let (request, _) = try await upload("file", size: 10_000_000)
        let control = ServerControl(failures: 1, bytesBeforeFailure: 8_000_000)
        let queue = queue(control) { $0.reconnectDelays = [] }
        let identifier = await queue.add([request])[0]
        #expect(await queue.waitUntilInactive(identifier) == .failed(.connection))
        let (_, changed) = try await upload("file", size: 9_000_000)
        await queue.retry(identifier)
        #expect(await queue.waitUntilInactive(identifier) == .finished)
        #expect(await control.writeOffsets == [0, 0])
        #expect(try await content(of: request.destination, in: server) == changed)
    }

    @Test func stopsReconnectingAfterLastDelay() async throws {
        let (request, _) = try await upload("file", size: 10)
        let control = ServerControl(failsToOpen: true)
        let queue = queue(control)
        let identifier = await queue.add([request])[0]
        #expect(await queue.waitUntilInactive(identifier) == .failed(.connection))
        #expect(await control.openedConnections == 3)
    }

    @Test func reconnectsWhenServerStopsResponding() async throws {
        let (request, data) = try await upload("file", size: 10)
        let control = ServerControl(isPaused: true)
        let queue = queue(control) { $0.stallTimeout = .milliseconds(40) }
        let identifier = await queue.add([request])[0]
        while await control.openedConnections < 2 { try await Task.sleep(for: .milliseconds(1)) }
        await control.resume()
        #expect(await queue.waitUntilInactive(identifier) == .finished)
        #expect(try await content(of: request.destination, in: server) == data)
    }

    @Test func cancelRemovesPartOfFile() async throws {
        let (request, _) = try await upload("file", size: 50_000)
        let (waitingRequest, _) = try await upload("other", size: 10)
        let control = ServerControl(isPaused: true)
        let queue = queue(control) { $0.maximumConcurrentTransfers = 1 }
        let identifiers = await queue.add([request, waitingRequest])
        while try await server.list(at: .root).isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        await queue.cancel(identifiers[1])
        await queue.cancel(identifiers[0])
        await control.resume()
        #expect(await queue.waitUntilInactive(identifiers[0]) == .cancelled)
        #expect(await queue.waitUntilInactive(identifiers[1]) == .cancelled)
        #expect(try await server.list(at: .root).isEmpty)
    }

    @Test func neverReplacesFileWithoutPermission() async throws {
        try await server.write(to: RemotePath("/file"), offset: 0, source: pieces(Data("old".utf8)))
        let (request, _) = try await upload("file", size: 10)
        let queue = queue(ServerControl())
        let identifier = await queue.add([request])[0]
        #expect(await queue.waitUntilInactive(identifier) == .failed(.nameTaken))
        #expect(try await content(of: RemotePath("/file"), in: server) == Data("old".utf8))
        await queue.removeInactive()
        #expect(await queue.transfers().isEmpty)
        #expect(try await server.list(at: .root).map(\.name) == ["file"])
    }

    @Test func replacesFileAndKeepsItsPermissions() async throws {
        try await server.write(to: RemotePath("/file"), offset: 0, source: pieces(Data("old".utf8)))
        try await server.setPermissions(FilePermissions(rawValue: 0o755), at: RemotePath("/file"))
        let (request, data) = try await upload("file", size: 10, replacesExisting: true)
        let queue = queue(ServerControl())
        let identifier = await queue.add([request])[0]
        #expect(await queue.waitUntilInactive(identifier) == .finished)
        #expect(try await content(of: RemotePath("/file"), in: server) == data)
        #expect(try await server.list(at: .root).map(\.permissions) == [FilePermissions(rawValue: 0o755)])
    }

    @Test(arguments: [1, 2]) func replacesFileWhenConnectionBreaksBetweenRenames(lostMoveResponse: Int) async throws {
        try await server.write(to: RemotePath("/file"), offset: 0, source: pieces(Data("old".utf8)))
        let (request, data) = try await upload("file", size: 10, replacesExisting: true)
        let queue = queue(ServerControl(lostMoveResponse: lostMoveResponse))
        let identifier = await queue.add([request])[0]
        #expect(await queue.waitUntilInactive(identifier) == .finished)
        #expect(try await content(of: RemotePath("/file"), in: server) == data)
        #expect(try await server.list(at: .root).map(\.name) == ["file"])
    }

    @Test func givesOldFileBackWhenReplacingFails() async throws {
        try await server.write(to: RemotePath("/file"), offset: 0, source: pieces(Data("old".utf8)))
        let (request, _) = try await upload("file", size: 10, replacesExisting: true)
        let queue = queue(ServerControl(lostMoveResponse: 1)) { $0.reconnectDelays = [] }
        let identifier = await queue.add([request])[0]
        #expect(await queue.waitUntilInactive(identifier) == .failed(.connection))
        await queue.removeInactive()
        #expect(try await content(of: RemotePath("/file"), in: server) == Data("old".utf8))
        #expect(try await server.list(at: .root).map(\.name) == ["file"])
    }

    @Test func handlesTenThousandSmallFiles() async throws {
        try await local.write(to: RemotePath("/small"), offset: 0, source: pieces(Data("small".utf8)))
        let requests = (0..<10_000).map { index in
            TransferRequest(
                direction: .upload, source: RemotePath("/small"), destination: RemotePath("/copy\(index)"), size: 5
            )
        }
        let queue = queue(ServerControl())
        let started = ContinuousClock.now
        for identifier in await queue.add(requests) { #expect(await queue.waitUntilInactive(identifier) == .finished) }
        #expect(started.duration(to: .now) < .seconds(30))
    }

    @Test func publishesProgressUntilEnd() async throws {
        let (request, _) = try await upload("file", size: 50_000)
        let queue = queue(ServerControl())
        let updates = await queue.updates()
        await queue.add([request])
        for await transfers in updates where transfers.first?.state == .finished {
            #expect(transfers.first?.transferredBytes == 50_000)
            break
        }
    }

    @Test func shutDownCancelsEverything() async throws {
        let (request, _) = try await upload("file", size: 50_000)
        let control = ServerControl(isPaused: true)
        let queue = queue(control)
        let identifier = await queue.add([request])[0]
        while try await server.list(at: .root).isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        await queue.shutDown()
        #expect(await queue.waitUntilInactive(identifier) == .cancelled)
        #expect(try await server.list(at: .root).isEmpty)
    }
}

@Suite struct TransferPlannerTests {
    private let local = InMemoryFileSystem()
    private let server = InMemoryFileSystem()
    private var planner: TransferPlanner { TransferPlanner(direction: .upload, source: local, destination: server) }

    private func addFile(_ path: String, to fileSystem: InMemoryFileSystem) async throws {
        try await fileSystem.write(to: RemotePath(path), offset: 0, source: pieces(Data(path.utf8)))
    }

    @Test func plansFolderWithNestedFiles() async throws {
        try await local.createDirectory(at: RemotePath("/site"))
        try await local.createDirectory(at: RemotePath("/site/images"))
        try await addFile("/site/index.html", to: local)
        try await addFile("/site/images/logo.png", to: local)
        try await server.createDirectory(at: RemotePath("/www"))
        let plan = try await planner.plan([RemotePath("/site")], into: RemotePath("/www"))
        #expect(plan.newFolders == [RemotePath("/www/site"), RemotePath("/www/site/images")])
        #expect(Set(plan.requests.map(\.destination))
            == [RemotePath("/www/site/index.html"), RemotePath("/www/site/images/logo.png")])
        #expect(plan.conflicts.isEmpty)
        let requests = try await planner.prepare(plan, resolvingConflictsWith: .skip)
        #expect(requests.count == 2)
        #expect(try await server.attributes(at: RemotePath("/www/site/images")).kind == .directory)
    }

    @Test func findsConflictsInExistingFolders() async throws {
        for fileSystem in [local, server] {
            try await fileSystem.createDirectory(at: RemotePath("/site"))
            try await addFile("/site/index.html", to: fileSystem)
        }
        try await addFile("/site/new.html", to: local)
        try await addFile("/site/index 2.html", to: server)
        let plan = try await planner.plan([RemotePath("/site")], into: .root)
        #expect(plan.newFolders.isEmpty)
        #expect(plan.requests.map(\.destination) == [RemotePath("/site/new.html")])
        #expect(plan.conflicts.map(\.destination) == [RemotePath("/site/index.html")])
        #expect(try await planner.prepare(plan, resolvingConflictsWith: .skip).count == 1)
        let replacing = try await planner.prepare(plan, resolvingConflictsWith: .replace)
        #expect(replacing.first { $0.destination.name == "index.html" }?.replacesExisting == true)
        let keeping = try await planner.prepare(plan, resolvingConflictsWith: .keepBoth)
        #expect(Set(keeping.map(\.destination.name)) == ["new.html", "index 3.html"])
    }

    @Test func refusesToReplaceFolderWithFile() async throws {
        try await addFile("/name", to: local)
        try await server.createDirectory(at: RemotePath("/name"))
        await #expect(throws: FileBrowserError.nameTaken) { try await planner.plan([RemotePath("/name")], into: .root) }
    }
}
