import FileTransferDomain
import Foundation
import LocalFileSystem
import Observation
import PlatformSecurity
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
    private(set) var serverPane: PaneModel?
    private(set) var localPane: PaneModel?

    private let environment: AppEnvironment
    private var fileSystem: (any RemoteFileSystem)?
    private var localFolder: SecurityScopedFolder?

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
            let connected = try await environment.connectionService.connect(
                to: server, secret: draft.secret, remembersSecret: draft.remembersSecret
            )
            draft.secret = ""
            let pane = PaneModel(side: .server, fileSystem: connected)
            fileSystem = connected
            serverPane = pane
            connectedServer = server
            await loadServers()
            await pane.open(RemotePath("."))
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

    func restoreLocalFolder() async {
        guard localPane == nil, let bookmark = try? await environment.localFolderStore.bookmark() else { return }
        await openLocalFolder(bookmark: bookmark)
    }

    func chooseLocalFolder(_ result: Result<URL, Error>) async {
        do {
            let bookmark = try environment.bookmarkManager.createFolderBookmark(for: result.get())
            try await environment.localFolderStore.save(bookmark: bookmark)
            await openLocalFolder(bookmark: bookmark)
        } catch {
            errorMessage = "error.folderUnavailable"
        }
    }

    private func openLocalFolder(bookmark: Data) async {
        do {
            let folder = try environment.bookmarkManager.openFolder(bookmark: bookmark)
            if let renewedBookmark = folder.renewedBookmark {
                try await environment.localFolderStore.save(bookmark: renewedBookmark)
            }
            let root = RemotePath(folder.url.path(percentEncoded: false))
            let pane = PaneModel(side: .mac, fileSystem: LocalFileSystem(), root: root)
            localFolder = folder
            localPane = pane
            await pane.open(root)
        } catch {
            localPane = nil
            localFolder = nil
            errorMessage = "error.folderUnavailable"
        }
    }

    func disconnect() async {
        await fileSystem?.disconnect()
        fileSystem = nil
        connectedServer = nil
        serverPane = nil
    }

    private func reportingErrors(_ operation: () async throws -> Void) async {
        do {
            try await operation()
        } catch {
            errorMessage = ErrorDescription.message(for: error)
        }
    }
}
