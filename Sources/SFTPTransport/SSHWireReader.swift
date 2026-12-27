import Foundation

struct SSHWireReader {
    private var remaining: Data

    init(_ data: Data) {
        remaining = data
    }

    var rest: Data { remaining }

    mutating func bytes(count: Int) throws -> Data {
        guard count >= 0, remaining.count >= count else { throw SSHPrivateKeyError.invalidFormat }
        defer { remaining = remaining.dropFirst(count) }
        return Data(remaining.prefix(count))
    }

    mutating func integer() throws -> UInt32 {
        try bytes(count: 4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    mutating func data() throws -> Data {
        try bytes(count: Int(integer()))
    }

    mutating func string() throws -> String {
        guard let text = String(data: try data(), encoding: .utf8) else { throw SSHPrivateKeyError.invalidFormat }
        return text
    }

    mutating func unsignedInteger() throws -> Data {
        Data(try data().drop { $0 == 0 })
    }
}

extension Data {
    mutating func appendSSHString(_ value: Data) {
        Swift.withUnsafeBytes(of: UInt32(value.count).bigEndian) { append(contentsOf: $0) }
        append(value)
    }

    mutating func appendSSHUnsignedInteger(_ magnitude: Data) {
        let needsPadding = (magnitude.first ?? 0) >= 0x80
        appendSSHString(needsPadding ? Data([0]) + magnitude : magnitude)
    }

    func leftPadded(to length: Int) throws -> Data {
        guard count <= length else { throw SSHPrivateKeyError.invalidFormat }
        return Data(count: length - count) + self
    }
}
