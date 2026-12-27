import Foundation
import RemoteFileSystem

public actor TransferQueue {
    public struct Settings: Sendable {
        public var maximumConcurrentTransfers = 3
        public var reconnectDelays: [Duration] = [1, 2, 5, 10, 20, 30].map { .seconds($0) }
        public var stallTimeout = Duration.seconds(30)

        public init() {}
    }

    private struct Connection {
        let identifier = UUID()
        let fileSystem: any RemoteFileSystem
    }

    private struct SourceVersion: Equatable {
        let size: UInt64
        let modificationDate: Date?
    }

    private final class Entry {
        var transfer: Transfer
        var task: Task<Void, Never>?
        var target: RemotePath?
        var sourceVersion: SourceVersion?
        var isDataComplete = false
        var highestOffset: UInt64 = 0
        var lastActivity = ContinuousClock.now
        var idleLimitFactor = 1

        init(request: TransferRequest) {
            transfer = Transfer(request: request)
        }

        var partPath: RemotePath? { target?.parent.appending(".jyn-ftpath-\(transfer.id.uuidString.lowercased()).part") }
        var backupPath: RemotePath? { target?.parent.appending(".jyn-ftpath-\(transfer.id.uuidString.lowercased()).old") }
    }

    // A server may store the last writes in a different order, so the end of a partial file is sent again.
    private static let resumeOverlap: UInt64 = 4 * 1024 * 1024
    private static let updateInterval = Duration.milliseconds(100)
    private static let shutDownLimit = Duration.seconds(5)

    private let localFileSystem: any RemoteFileSystem
    private let settings: Settings
    private let openServerConnection: @Sendable () async throws -> any RemoteFileSystem
    private var entries: [Entry] = []
    private var entriesByIdentifier: [UUID: Entry] = [:]
    private var waitingEntries: [Entry] = []
    private var runningCount = 0
    private var connection: Connection?
    private var openingTask: Task<Connection, Error>?
    private var isShutDown = false
    private var observers: [UUID: AsyncStream<[Transfer]>.Continuation] = [:]
    private var inactivityWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastUpdate = ContinuousClock.now
    private var isUpdateScheduled = false

    public init(
        localFileSystem: any RemoteFileSystem,
        settings: Settings = Settings(),
        openServerConnection: @escaping @Sendable () async throws -> any RemoteFileSystem
    ) {
        self.localFileSystem = localFileSystem
        self.settings = settings
        self.openServerConnection = openServerConnection
    }

    public func updates() -> AsyncStream<[Transfer]> {
        let identifier = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: [Transfer].self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(identifier) }
        }
        continuation.yield(transfers())
        observers[identifier] = continuation
        return stream
    }

    public func transfers() -> [Transfer] { entries.map(\.transfer) }

    @discardableResult
    public func add(_ requests: [TransferRequest]) -> [UUID] {
        guard !isShutDown else { return [] }
        let added = requests.map(Entry.init)
        entries += added
        waitingEntries += added
        for entry in added { entriesByIdentifier[entry.transfer.id] = entry }
        startWaitingTransfers()
        publish()
        return added.map(\.transfer.id)
    }

    public func cancel(_ identifier: UUID) {
        guard let entry = entry(identifier), entry.transfer.state.isActive else { return }
        entry.task?.cancel()
        waitingEntries.removeAll { $0 === entry }
        setState(.cancelled, of: entry)
    }

    public func retry(_ identifier: UUID) {
        guard !isShutDown, let entry = entry(identifier) else { return }
        switch entry.transfer.state {
        case .failed, .cancelled: break
        case .waiting, .running, .reconnecting, .finished: return
        }
        waitingEntries.append(entry)
        setState(.waiting, of: entry)
        startWaitingTransfers()
    }

    public func removeInactive() async {
        let removed = entries.filter { !$0.transfer.state.isActive }
        entries.removeAll { !$0.transfer.state.isActive }
        for entry in removed { entriesByIdentifier[entry.transfer.id] = nil }
        publish()
        for entry in removed {
            if case .failed = entry.transfer.state { await removeTemporaryFiles(of: entry) }
        }
    }

    public func waitUntilInactive(_ identifier: UUID) async -> Transfer.State? {
        guard let entry = entry(identifier) else { return nil }
        while entry.transfer.state.isActive {
            await withCheckedContinuation { inactivityWaiters.append($0) }
        }
        await entry.task?.value
        return entry.transfer.state
    }

    public func shutDown() async {
        guard !isShutDown else { return }
        isShutDown = true
        let tasks = entries.compactMap(\.task)
        for entry in entries { cancel(entry.transfer.id) }
        let limit = Task {
            try await Task.sleep(for: Self.shutDownLimit)
            await closeConnection()
        }
        for task in tasks { await task.value }
        limit.cancel()
        await closeConnection()
        sendUpdate()
        for observer in observers.values { observer.finish() }
    }

    private func entry(_ identifier: UUID) -> Entry? {
        entriesByIdentifier[identifier]
    }

    private func removeObserver(_ identifier: UUID) {
        observers[identifier] = nil
    }

    private func setState(_ state: Transfer.State, of entry: Entry) {
        entry.transfer.state = state
        publish()
        guard !state.isActive else { return }
        let waiters = inactivityWaiters
        inactivityWaiters = []
        waiters.forEach { $0.resume() }
    }

    private func publish() {
        guard !isUpdateScheduled else { return }
        let nextUpdate = lastUpdate + Self.updateInterval
        guard nextUpdate > .now else { return sendUpdate() }
        isUpdateScheduled = true
        Task {
            try? await Task.sleep(until: nextUpdate, clock: .continuous)
            isUpdateScheduled = false
            sendUpdate()
        }
    }

    private func sendUpdate() {
        lastUpdate = .now
        let transfers = transfers()
        for observer in observers.values { observer.yield(transfers) }
    }

    private func startWaitingTransfers() {
        while !isShutDown, runningCount < settings.maximumConcurrentTransfers,
              let index = waitingEntries.firstIndex(where: { $0.task == nil }) {
            let entry = waitingEntries.remove(at: index)
            runningCount += 1
            setState(.running, of: entry)
            entry.task = Task { await run(entry) }
        }
    }

    private func run(_ entry: Entry) async {
        let outcome = await outcome(of: entry)
        if Task.isCancelled {
            await Task { await removeTemporaryFiles(of: entry) }.value
        } else {
            setState(outcome, of: entry)
        }
        entry.task = nil
        runningCount -= 1
        startWaitingTransfers()
    }

    private func outcome(of entry: Entry) async -> Transfer.State {
        var failedAttempts = 0
        var bestOffset = entry.highestOffset
        while true {
            do {
                try await attempt(entry)
                return .finished
            } catch {
                guard !Task.isCancelled else { return .cancelled }
                guard isConnectionProblem(error) else { return .failed(failure(for: error)) }
                if entry.highestOffset > bestOffset {
                    bestOffset = entry.highestOffset
                    failedAttempts = 0
                }
                guard failedAttempts < settings.reconnectDelays.count else { return .failed(.connection) }
                setState(.reconnecting, of: entry)
                try? await Task.sleep(for: settings.reconnectDelays[failedAttempts])
                guard !Task.isCancelled else { return .cancelled }
                failedAttempts += 1
            }
        }
    }

    private func attempt(_ entry: Entry) async throws {
        let connection = try await openedConnection()
        try Task.checkCancellation()
        if entry.transfer.state != .running { setState(.running, of: entry) }
        recordActivity(of: entry)
        let monitor = Task { await closeWhenStalled(connection, entry: entry) }
        defer { monitor.cancel() }
        do {
            let isUpload = entry.transfer.request.direction == .upload
            let source = isUpload ? localFileSystem : connection.fileSystem
            let destination = isUpload ? connection.fileSystem : localFileSystem
            if !entry.isDataComplete { try await copy(entry, from: source, to: destination) }
            recordActivity(of: entry)
            try await publishFile(of: entry, in: destination)
            entry.transfer.transferredBytes = entry.transfer.size
        } catch {
            if isConnectionProblem(error) { await close(connection) }
            throw error
        }
    }

    private func copy(
        _ entry: Entry, from source: any RemoteFileSystem, to destination: any RemoteFileSystem
    ) async throws {
        let request = entry.transfer.request
        let version = try await version(of: request.source, in: source)
        if let existing = try await attributes(of: request.destination, in: destination) {
            guard request.replacesExisting, existing.kind == .file else { throw TransferFailure.nameTaken }
            entry.target = try await destination.canonicalPath(of: request.destination)
        } else {
            entry.target = request.destination
        }
        guard let partPath = entry.partPath else { throw TransferFailure.unknown }
        let isSameSource = entry.sourceVersion == version
        entry.sourceVersion = version
        entry.transfer.size = version.size
        if !isSameSource { entry.highestOffset = 0 }
        let partSize = isSameSource ? try await attributes(of: partPath, in: destination)?.size ?? 0 : 0
        let reusableSize = min(partSize, version.size)
        let offset = reusableSize > Self.resumeOverlap ? reusableSize - Self.resumeOverlap : 0
        entry.transfer.transferredBytes = offset
        publish()

        recordActivity(of: entry)
        let identifier = entry.transfer.id
        let stream = source.read(from: request.source, offset: offset).observed { [weak self] piece in
            await self?.recordProgress(of: identifier, byteCount: piece?.count)
        }
        try await destination.write(to: partPath, offset: offset, source: stream)
        try Task.checkCancellation()
        recordActivity(of: entry)
        guard try await self.version(of: request.source, in: source) == version else { throw TransferFailure.sourceChanged }
        guard try await destination.attributes(at: partPath).size == version.size else { throw TransferFailure.incomplete }
        try Task.checkCancellation()
        entry.isDataComplete = true
    }

    private func publishFile(of entry: Entry, in fileSystem: any RemoteFileSystem) async throws {
        guard let target = entry.target, let partPath = entry.partPath, let backupPath = entry.backupPath else {
            throw TransferFailure.unknown
        }
        let existing = try await attributes(of: target, in: fileSystem)
        guard try await attributes(of: partPath, in: fileSystem) != nil else {
            guard existing?.size == entry.transfer.size else { throw TransferFailure.incomplete }
            if entry.transfer.request.replacesExisting { try? await fileSystem.remove(at: backupPath) }
            return
        }
        if let existing {
            guard entry.transfer.request.replacesExisting, existing.kind == .file else { throw TransferFailure.nameTaken }
            if let permissions = existing.permissions { try await fileSystem.setPermissions(permissions, at: partPath) }
            try await fileSystem.move(from: target, to: backupPath)
        }
        do {
            try await fileSystem.move(from: partPath, to: target)
        } catch {
            if existing != nil, !isConnectionProblem(error) { try? await fileSystem.move(from: backupPath, to: target) }
            throw error
        }
        if entry.transfer.request.replacesExisting { try? await fileSystem.remove(at: backupPath) }
    }

    private func removeTemporaryFiles(of entry: Entry) async {
        guard let target = entry.target, let partPath = entry.partPath, let backupPath = entry.backupPath else { return }
        let fileSystem: any RemoteFileSystem
        switch entry.transfer.request.direction {
        case .download:
            fileSystem = localFileSystem
        case .upload:
            guard let current = isShutDown ? connection : try? await openedConnection() else { return }
            fileSystem = current.fileSystem
        }
        if entry.transfer.request.replacesExisting {
            do {
                if try await attributes(of: target, in: fileSystem) == nil {
                    try await fileSystem.move(from: backupPath, to: target)
                } else {
                    try await fileSystem.remove(at: backupPath)
                }
            } catch {}
        }
        try? await fileSystem.remove(at: partPath)
        entry.sourceVersion = nil
        entry.isDataComplete = false
        entry.highestOffset = 0
        entry.transfer.transferredBytes = 0
    }

    private func version(of path: RemotePath, in fileSystem: any RemoteFileSystem) async throws -> SourceVersion {
        let item = try await fileSystem.attributes(at: path)
        guard item.kind == .file, let size = item.size else { throw RemoteFileError.unsupportedOperation }
        return SourceVersion(size: size, modificationDate: item.modificationDate)
    }

    private func attributes(of path: RemotePath, in fileSystem: any RemoteFileSystem) async throws -> RemoteItem? {
        do {
            return try await fileSystem.attributes(at: path)
        } catch RemoteFileError.notFound {
            return nil
        }
    }

    private func recordActivity(of entry: Entry) {
        entry.lastActivity = .now
        entry.idleLimitFactor = 1
    }

    private func recordProgress(of identifier: UUID, byteCount: Int?) {
        guard let entry = entry(identifier) else { return }
        recordActivity(of: entry)
        guard let byteCount else {
            // The last pieces of an upload are still on their way, and nothing reports them until all arrive.
            if entry.transfer.request.direction == .upload { entry.idleLimitFactor = 4 }
            return
        }
        entry.transfer.transferredBytes += UInt64(byteCount)
        entry.highestOffset = max(entry.highestOffset, entry.transfer.transferredBytes)
        publish()
    }

    private func closeWhenStalled(_ connection: Connection, entry: Entry) async {
        while !Task.isCancelled {
            let deadline = entry.lastActivity + settings.stallTimeout * entry.idleLimitFactor
            if deadline <= .now { return await close(connection) }
            try? await Task.sleep(until: deadline, clock: .continuous)
        }
    }

    private func openedConnection() async throws -> Connection {
        if let connection { return connection }
        guard !isShutDown else { throw CancellationError() }
        if let openingTask { return try await openingTask.value }
        let task = Task {
            defer { openingTask = nil }
            let opened = Connection(fileSystem: try await openServerConnection())
            guard !isShutDown else {
                await opened.fileSystem.disconnect()
                throw CancellationError()
            }
            connection = opened
            return opened
        }
        openingTask = task
        return try await task.value
    }

    private func close(_ closedConnection: Connection) async {
        if connection?.identifier == closedConnection.identifier { connection = nil }
        await closedConnection.fileSystem.disconnect()
    }

    private func closeConnection() async {
        if let connection { await close(connection) }
    }

    private func isConnectionProblem(_ error: Error) -> Bool {
        switch error as? RemoteFileError {
        case .connectionLost, .connectionFailed: true
        default: false
        }
    }

    private func failure(for error: Error) -> TransferFailure {
        switch error {
        case let failure as TransferFailure: failure
        case let error as RemoteFileError: .file(error)
        case is ConnectionError: .connection
        case let error as CocoaError where error.code == .fileWriteOutOfSpace: .noSpace
        case let error as POSIXError where error.code == .ENOSPC: .noSpace
        default: .unknown
        }
    }
}
