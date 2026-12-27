import Foundation
import RemoteFileSystem
import SFTPTransport

struct ToolFailure: Error {
    let arguments: [String]
}

func spawn(_ arguments: [String], output: URL? = nil) throws -> pid_t {
    #if canImport(Darwin)
    var actions: posix_spawn_file_actions_t?
    #else
    var actions = posix_spawn_file_actions_t()
    #endif
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, output?.path ?? "/dev/null", O_WRONLY | O_CREAT | O_TRUNC, 0o600)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    var argumentPointers = arguments.map { strdup($0) } + [nil]
    defer { argumentPointers.forEach { free($0) } }
    var processIdentifier: pid_t = 0
    guard posix_spawnp(&processIdentifier, arguments[0], &actions, nil, &argumentPointers, environ) == 0 else {
        throw ToolFailure(arguments: arguments)
    }
    return processIdentifier
}

@discardableResult
func runTool(_ arguments: [String]) async throws -> String {
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: output) }
    let processIdentifier = try spawn(arguments, output: output)
    let status = await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            var status: Int32 = 0
            waitpid(processIdentifier, &status, 0)
            continuation.resume(returning: status)
        }
    }
    guard status == 0 else { throw ToolFailure(arguments: arguments) }
    return try String(contentsOf: output, encoding: .utf8)
}

struct GeneratedKey {
    let privateKeyText: String
    let publicKeyText: String

    init(type: String, bits: Int? = nil, passphrase: String = "", cipher: String? = nil) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("key")
        var arguments = ["ssh-keygen", "-q", "-t", type, "-N", passphrase, "-C", "test key", "-f", file.path]
        if let bits { arguments += ["-b", String(bits)] }
        if let cipher { arguments += ["-Z", cipher] }
        try await runTool(arguments)
        privateKeyText = try String(contentsOf: file, encoding: .utf8)
        let publicKeyLine = try String(contentsOf: file.appendingPathExtension("pub"), encoding: .utf8)
        publicKeyText = publicKeyLine.split(separator: " ").prefix(2).joined(separator: " ")
    }
}

final class OpenSSHTestServer: Sendable {
    let port: Int
    let directory: URL
    let remoteDirectory: RemotePath
    let hostKeyFingerprint: String
    private let processIdentifier: pid_t

    var endpoint: SFTPEndpoint {
        SFTPEndpoint(host: "127.0.0.1", port: port, username: NSUserName())
    }

    init(authorizedKeys: [String], port: Int = .random(in: 20_000..<60_000)) async throws {
        self.port = port
        directory = URL(fileURLWithPath: "/tmp/sftp-test-\(UUID().uuidString)")
        let files = directory.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        remoteDirectory = RemotePath(files.path)

        let hostKey = directory.appendingPathComponent("host_key")
        try await runTool(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", hostKey.path])
        let fingerprintLine = try await runTool(["ssh-keygen", "-l", "-f", hostKey.path])
        hostKeyFingerprint = String(fingerprintLine.split(separator: " ")[1])

        let authorizedKeysFile = directory.appendingPathComponent("authorized_keys")
        try (authorizedKeys.joined(separator: "\n") + "\n").write(to: authorizedKeysFile, atomically: true, encoding: .utf8)
        let configuration = directory.appendingPathComponent("sshd_config")
        try """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(hostKey.path)
        PidFile none
        AuthorizedKeysFile \(authorizedKeysFile.path)
        PasswordAuthentication yes
        PermitRootLogin yes
        StrictModes no
        Subsystem sftp internal-sftp
        """.write(to: configuration, atomically: true, encoding: .utf8)

        processIdentifier = try spawn([
            "/bin/sh", "-c", "ulimit -n 128; exec /usr/sbin/sshd -D -f \"$0\" -E \"$1\"",
            configuration.path, directory.appendingPathComponent("log").path,
        ])

        for _ in 0..<50 {
            if (try? await runTool(["ssh-keyscan", "-T", "1", "-p", String(port), "127.0.0.1"]))?.isEmpty == false { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ToolFailure(arguments: ["sshd"])
    }

    func stop() {
        kill(processIdentifier, SIGTERM)
        waitpid(processIdentifier, nil, 0)
        try? FileManager.default.removeItem(at: directory)
    }

    func signalSessions(_ signal: String) async throws {
        for session in try await children(of: String(processIdentifier)) {
            for process in try await children(of: session) + [session] {
                try await runTool(["/bin/sh", "-c", "kill -\(signal) \(process) || true"])
            }
        }
    }

    private func children(of process: String) async throws -> [String] {
        let output = try await runTool(["/bin/sh", "-c", "pgrep -P \(process) || true"])
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    func localFile(_ name: String) -> URL {
        URL(fileURLWithPath: remoteDirectory.appending(name).rawValue)
    }

    static func withConnection(
        _ operation: (SFTPFileSystem, OpenSSHTestServer) async throws -> Void
    ) async throws {
        let key = try await GeneratedKey(type: "ed25519")
        let server = try await OpenSSHTestServer(authorizedKeys: [key.publicKeyText])
        defer { server.stop() }
        let fileSystem = try await SFTPFileSystem.connect(
            to: server.endpoint,
            credential: .privateKey(SSHPrivateKey(openSSH: key.privateKeyText)),
            verifyHostKey: { _ in true }
        )
        do {
            try await operation(fileSystem, server)
            await fileSystem.disconnect()
        } catch {
            await fileSystem.disconnect()
            throw error
        }
    }
}
