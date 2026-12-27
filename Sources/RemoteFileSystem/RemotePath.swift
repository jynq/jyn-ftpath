public struct RemotePath: Hashable, Sendable, CustomStringConvertible {
    public static let root = RemotePath("/")

    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    public var name: String {
        rawValue.split(separator: "/").last.map(String.init) ?? rawValue
    }

    public var parent: RemotePath {
        let components = rawValue.split(separator: "/").dropLast()
        let prefix = rawValue.hasPrefix("/") ? "/" : ""
        let joined = prefix + components.joined(separator: "/")
        return RemotePath(joined.isEmpty ? "." : joined)
    }

    public func appending(_ component: String) -> RemotePath {
        RemotePath(rawValue.hasSuffix("/") ? rawValue + component : rawValue + "/" + component)
    }
}
