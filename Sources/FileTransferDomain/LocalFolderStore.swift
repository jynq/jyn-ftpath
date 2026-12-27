import Foundation

public actor LocalFolderStore {
    private let file: JSONFile<Data?>

    public init(file: URL) {
        self.file = JSONFile(url: file, emptyValue: nil)
    }

    public func bookmark() throws -> Data? {
        try file.read()
    }

    public func save(bookmark: Data) throws {
        try file.write(bookmark)
    }
}
