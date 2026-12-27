#if os(macOS)
import FileTransferDomain
import Foundation

public struct BookmarkManager: KeyFileReader {
    public init() {}

    public func createReadOnlyBookmark(for url: URL) throws -> Data {
        try createBookmark(for: url, options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
    }

    public func createFolderBookmark(for url: URL) throws -> Data {
        try createBookmark(for: url, options: .withSecurityScope)
    }

    public func openFolder(bookmark: Data) throws -> SecurityScopedFolder {
        var isStale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale)
        let folder = SecurityScopedFolder(url: url)
        guard try url.checkResourceIsReachable() else { throw CocoaError(.fileNoSuchFile) }
        if isStale { folder.renewedBookmark = try? createFolderBookmark(for: url) }
        return folder
    }

    private func createBookmark(for url: URL, options: URL.BookmarkCreationOptions) throws -> Data {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
        return try url.bookmarkData(options: options)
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

public final class SecurityScopedFolder: @unchecked Sendable {
    public let url: URL
    public fileprivate(set) var renewedBookmark: Data?
    private let isAccessing: Bool

    fileprivate init(url: URL) {
        self.url = url
        isAccessing = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if isAccessing { url.stopAccessingSecurityScopedResource() }
    }
}
#endif
