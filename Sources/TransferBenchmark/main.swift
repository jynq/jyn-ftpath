import Crypto
import Foundation
import RemoteFileSystem
import SFTPTransport

struct BenchmarkConfiguration {
    let endpoint: SFTPEndpoint
    let credential: SFTPCredential
    let fingerprint: String
    let path: RemotePath
    let megabytes: Int
    let maximumRequestsInFlight: Int

    init?(environment: [String: String]) throws {
        guard
            let host = environment["SFTP_HOST"],
            let username = environment["SFTP_USER"],
            let fingerprint = environment["SFTP_FINGERPRINT"],
            let path = environment["SFTP_PATH"]
        else { return nil }
        endpoint = SFTPEndpoint(host: host, port: Int(environment["SFTP_PORT"] ?? "") ?? 22, username: username)
        if let keyPath = environment["SFTP_KEY"] {
            let text = try String(contentsOfFile: keyPath, encoding: .utf8)
            credential = .privateKey(try SSHPrivateKey(openSSH: text, passphrase: environment["SFTP_PASSPHRASE"]))
        } else {
            credential = .password(environment["SFTP_PASSWORD"] ?? "")
        }
        self.fingerprint = fingerprint
        self.path = RemotePath(path)
        megabytes = Int(environment["SFTP_MEGABYTES"] ?? "") ?? 64
        maximumRequestsInFlight = Int(environment["SFTP_REQUESTS"] ?? "") ?? 64
    }
}

actor GeneratedContent {
    private let block: Data
    private var remainingBlocks: Int
    private var hash = SHA256()

    init(megabytes: Int) {
        var generator = SystemRandomNumberGenerator()
        let words = (0..<131_072).map { _ in generator.next() }
        block = words.withUnsafeBytes { Data($0) }
        remainingBlocks = megabytes
    }

    func next() -> Data? {
        guard remainingBlocks > 0 else { return nil }
        remainingBlocks -= 1
        var piece = block
        withUnsafeBytes(of: remainingBlocks) { piece.replaceSubrange(0..<$0.count, with: $0) }
        hash.update(data: piece)
        return piece
    }

    func digest() -> Data { Data(hash.finalize()) }
}

func measureSpeed(megabytes: Int, _ operation: () async throws -> Void) async throws -> Double {
    let start = Date()
    try await operation()
    return Double(megabytes) / Date().timeIntervalSince(start)
}

guard let configuration = try BenchmarkConfiguration(environment: ProcessInfo.processInfo.environment) else {
    exit(EX_USAGE)
}

let fileSystem = try await SFTPFileSystem.connect(
    to: configuration.endpoint,
    credential: configuration.credential,
    maximumRequestsInFlight: configuration.maximumRequestsInFlight,
    verifyHostKey: { $0.fingerprint == configuration.fingerprint }
)
let content = GeneratedContent(megabytes: configuration.megabytes)
let uploadSpeed = try await measureSpeed(megabytes: configuration.megabytes) {
    try await fileSystem.write(
        to: configuration.path, offset: 0, source: AsyncThrowingStream { await content.next() }
    )
}
var downloadHash = SHA256()
let downloadSpeed = try await measureSpeed(megabytes: configuration.megabytes) {
    for try await piece in fileSystem.read(from: configuration.path, offset: 0) { downloadHash.update(data: piece) }
}
let isIdentical = await content.digest() == Data(downloadHash.finalize())
try await fileSystem.remove(at: configuration.path)
await fileSystem.disconnect()

print(String(
    format: "megabytes=%d requests=%d upload=%.1f download=%.1f identical=%@",
    configuration.megabytes, configuration.maximumRequestsInFlight, uploadSpeed, downloadSpeed, String(isIdentical)
))
exit(isIdentical ? EXIT_SUCCESS : EXIT_FAILURE)
