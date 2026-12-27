import FileTransferDomain
import Foundation
import Observation
import RemoteFileSystem

struct HostKeyQuestion: Identifiable {
    let server: SavedServer
    let presented: HostKey
    let trusted: HostKey?

    var id: String { presented.fingerprint }
}

@MainActor
@Observable
final class AppModel {
    var draft = ServerDraft()
    var errorMessage: LocalizedStringResource?
    var hostKeyQuestion: HostKeyQuestion?
    private(set) var servers: [SavedServer] = []
    private(set) var isConnecting = false
    private(set) var connectedServer: SavedServer?
    private(set) var items: [RemoteItem] = []

    private let environment: AppEnvironment
    private var fileSystem: (any RemoteFileSystem)?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    var canConnect: Bool { !isConnecting && draft.server != nil }

    var selectedServerIdentifier: UUID? {
        get { servers.contains { $0.id == draft.id } ? draft.id : nil }
        set {
            guard newValue != selectedServerIdentifier else { return }
            draft = servers.first { $0.id == newValue }.map(ServerDraft.init) ?? ServerDraft()
        }
    }

    func loadServers() async {
        await reportingErrors { servers = try await environment.serverStore.servers() }
    }

    func chooseKeyFile(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            draft.keyFile = KeyFileReference(
                fileName: url.lastPathComponent,
                bookmark: try environment.bookmarkManager.createReadOnlyBookmark(for: url)
            )
        } catch {
            errorMessage = "error.keyUnreadable"
        }
    }

    func connect() async {
        guard canConnect, let server = draft.server else { return }
        isConnecting = true
        defer { isConnecting = false }
        do {
            fileSystem = try await environment.connectionService.connect(
                to: server, secret: draft.secret, remembersSecret: draft.remembersSecret
            )
            draft.secret = ""
            connectedServer = server
            await loadServers()
            await open(RemotePath("."))
        } catch ConnectionError.unknownHostKey(let presented) {
            hostKeyQuestion = HostKeyQuestion(server: server, presented: presented, trusted: nil)
        } catch ConnectionError.changedHostKey(let trusted, let presented) {
            hostKeyQuestion = HostKeyQuestion(server: server, presented: presented, trusted: trusted)
        } catch {
            errorMessage = ErrorDescription.message(for: error)
        }
    }

    func trust(_ question: HostKeyQuestion) async {
        hostKeyQuestion = nil
        await reportingErrors {
            try await environment.connectionService.trust(question.presented, for: question.server)
            await connect()
        }
    }

    func forget(_ server: SavedServer) async {
        await reportingErrors {
            try await environment.connectionService.forget(server)
            servers = try await environment.serverStore.servers()
            if draft.id == server.id { draft = ServerDraft() }
        }
    }

    func open(_ path: RemotePath) async {
        guard let fileSystem else { return }
        await reportingErrors {
            items = try await fileSystem.list(at: path).sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    func disconnect() async {
        await fileSystem?.disconnect()
        fileSystem = nil
        connectedServer = nil
        items = []
    }

    private func reportingErrors(_ operation: () async throws -> Void) async {
        do {
            try await operation()
        } catch {
            errorMessage = ErrorDescription.message(for: error)
        }
    }
}
