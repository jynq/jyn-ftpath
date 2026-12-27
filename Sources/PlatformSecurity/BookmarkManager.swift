#if os(macOS)
import FileTransferDomain
import Foundation

public struct BookmarkManager: KeyFileReader {
    public init() {}

    public func createReadOnlyBookmark(for url: URL) throws -> Data {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
        return try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
    }

    public func withAccess<Result>(
        to bookmark: Data, _ operation: (URL) throws -> Result
    ) throws -> (result: Result, renewedBookmark: Data?) {
        var isStale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale)
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
        let result = try operation(url)
        return (result, isStale ? try? createReadOnlyBookmark(for: url) : nil)
    }

    public func readKeyFile(bookmark: Data) throws -> KeyFileContent {
        let access = try withAccess(to: bookmark) { try String(contentsOf: $0, encoding: .utf8) }
        return KeyFileContent(text: access.result, renewedBookmark: access.renewedBookmark)
    }
}
#endif
