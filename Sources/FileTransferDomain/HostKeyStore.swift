import Foundation

public actor HostKeyStore {
    private let file: JSONFile<[String: HostKey]>

    public init(file: URL) {
        self.file = JSONFile(url: file, emptyValue: [:])
    }

    public func trustedKey(host: String, port: Int) throws -> HostKey? {
        try file.read()[address(host: host, port: port)]
    }

    public func trust(_ hostKey: HostKey, host: String, port: Int) throws {
        var hostKeys = try file.read()
        hostKeys[address(host: host, port: port)] = hostKey
        try file.write(hostKeys)
    }

    private func address(host: String, port: Int) -> String {
        "[\(host.lowercased())]:\(port)"
    }
}
