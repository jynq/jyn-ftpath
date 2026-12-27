import FileTransferDomain
import Foundation
import Observation
import RemoteFileSystem

@MainActor
@Observable
final class TransferModel {
    struct ConflictQuestion {
        let direction: TransferRequest.Direction
        let plan: TransferPlan
    }

    struct Summary: Equatable {
        var fileCount = 0
        var finishedCount = 0
        var activeCount = 0
        var inactiveCount = 0
        var size: UInt64 = 0
        var transferredBytes: UInt64 = 0

        var fraction: Double { size == 0 ? 1 : min(1, Double(transferredBytes) / Double(size)) }
    }

    static let draggedFilesFolder = FileManager.default.temporaryDirectory.appending(path: "DraggedFiles")
    private static let maximumVisibleTransfers = 200
    private static let reloadInterval = Duration.seconds(2)

    var conflictQuestion: ConflictQuestion?
    var errorMessage: LocalizedStringResource?
    private(set) var visibleTransfers: [Transfer] = []
    private(set) var summary = Summary()
    private(set) var skippedItemCount = 0
    private(set) var preparationCount = 0

    private let localFileSystem: any RemoteFileSystem
    private let serverFileSystem: any RemoteFileSystem
    private let queue: TransferQueue
    private let folderDidChange: (TransferRequest.Direction) -> Void
    private var activity: (any NSObjectProtocol)?
    private var finishedCounts: [TransferRequest.Direction: Int] = [:]
    private var lastReloads: [TransferRequest.Direction: ContinuousClock.Instant] = [:]

    init(
        localFileSystem: any RemoteFileSystem,
        serverFileSystem: any RemoteFileSystem,
        openServerConnection: @escaping @Sendable () async throws -> any RemoteFileSystem,
        folderDidChange: @escaping (TransferRequest.Direction) -> Void
    ) {
        self.localFileSystem = localFileSystem
        self.serverFileSystem = serverFileSystem
        self.folderDidChange = folderDidChange
        queue = TransferQueue(localFileSystem: localFileSystem, openServerConnection: openServerConnection)
        let queue = queue
        Task { [weak self] in
            for await transfers in await queue.updates() { self?.show(transfers) }
        }
    }

    var hasActiveTransfers: Bool { summary.activeCount > 0 }
    var isEmpty: Bool { visibleTransfers.isEmpty && skippedItemCount == 0 && preparationCount == 0 }

    func transfer(_ paths: [RemotePath], direction: TransferRequest.Direction, into folder: RemotePath) async {
        guard !paths.isEmpty else { return }
        await reportingErrors {
            let plan = try await planner(for: direction).plan(paths, into: folder)
            if plan.conflicts.isEmpty {
                try await start(plan, direction: direction, resolution: .skip)
            } else {
                conflictQuestion = ConflictQuestion(direction: direction, plan: plan)
            }
        }
    }

    func resolve(_ question: ConflictQuestion, with resolution: ConflictResolution) async {
        conflictQuestion = nil
        await reportingErrors { try await start(question.plan, direction: question.direction, resolution: resolution) }
    }

    func makeLocalCopy(of path: RemotePath) async throws -> URL {
        let folder = Self.draggedFilesFolder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let planner = planner(for: .download)
        let plan = try await planner.plan([path], into: RemotePath(folder.path(percentEncoded: false)))
        skippedItemCount += plan.skippedItemCount
        let identifiers = await queue.add(try await planner.prepare(plan, resolvingConflictsWith: .skip))
        for identifier in identifiers {
            guard await queue.waitUntilInactive(identifier) == .finished else { throw CocoaError(.fileReadUnknown) }
        }
        return folder.appending(path: path.name)
    }

    func cancel(_ transfer: Transfer) async { await queue.cancel(transfer.id) }

    func retry(_ transfer: Transfer) async { await queue.retry(transfer.id) }

    func cancelAll() async {
        for transfer in await queue.transfers() where transfer.state.isActive { await queue.cancel(transfer.id) }
    }

    func clear() async {
        skippedItemCount = 0
        await queue.removeInactive()
    }

    func close() async {
        await queue.shutDown()
        endActivity()
        try? FileManager.default.removeItem(at: Self.draggedFilesFolder)
    }

    private func planner(for direction: TransferRequest.Direction) -> TransferPlanner {
        switch direction {
        case .upload: TransferPlanner(direction: direction, source: localFileSystem, destination: serverFileSystem)
        case .download: TransferPlanner(direction: direction, source: serverFileSystem, destination: localFileSystem)
        }
    }

    private func start(
        _ plan: TransferPlan, direction: TransferRequest.Direction, resolution: ConflictResolution
    ) async throws {
        let requests = try await planner(for: direction).prepare(plan, resolvingConflictsWith: resolution)
        skippedItemCount += plan.skippedItemCount
        await queue.add(requests)
        if !plan.newFolders.isEmpty { folderDidChange(direction) }
    }

    private func reportingErrors(_ operation: () async throws -> Void) async {
        preparationCount += 1
        defer { preparationCount -= 1 }
        do {
            try await operation()
        } catch {
            errorMessage = ErrorDescription.message(for: error)
        }
    }

    private func show(_ transfers: [Transfer]) {
        var summary = Summary()
        var finished: [TransferRequest.Direction: Int] = [:]
        var groups: [[Transfer]] = [[], [], [], []]
        for transfer in transfers {
            if transfer.state != .cancelled {
                summary.fileCount += 1
                summary.size += transfer.size
                summary.transferredBytes += transfer.transferredBytes
            }
            if transfer.state.isActive { summary.activeCount += 1 } else { summary.inactiveCount += 1 }
            let group = switch transfer.state {
            case .running, .reconnecting: 0
            case .failed: 1
            case .waiting: 2
            case .finished, .cancelled: 3
            }
            if groups[group].count < Self.maximumVisibleTransfers { groups[group].append(transfer) }
            if transfer.state == .finished {
                summary.finishedCount += 1
                finished[transfer.request.direction, default: 0] += 1
            }
        }
        self.summary = summary
        visibleTransfers = Array(groups.joined().prefix(Self.maximumVisibleTransfers))
        updateActivity()
        reloadFolders(finished: finished)
    }

    private func reloadFolders(finished: [TransferRequest.Direction: Int]) {
        for direction in [TransferRequest.Direction.upload, .download] {
            let count = finished[direction] ?? 0
            let shownCount = finishedCounts[direction] ?? 0
            guard count > shownCount else {
                finishedCounts[direction] = count
                continue
            }
            let isRecent = lastReloads[direction].map { $0.duration(to: .now) < Self.reloadInterval } ?? false
            guard !hasActiveTransfers || !isRecent else { continue }
            finishedCounts[direction] = count
            lastReloads[direction] = .now
            folderDidChange(direction)
        }
    }

    private func updateActivity() {
        if hasActiveTransfers, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "File transfer")
        } else if !hasActiveTransfers {
            endActivity()
        }
    }

    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}
