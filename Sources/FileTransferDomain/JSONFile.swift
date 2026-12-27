import Foundation

struct JSONFile<Value: Codable> {
    let url: URL
    let emptyValue: Value

    func read() throws -> Value {
        guard FileManager.default.fileExists(atPath: url.path) else { return emptyValue }
        return try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
    }

    func write(_ value: Value) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
