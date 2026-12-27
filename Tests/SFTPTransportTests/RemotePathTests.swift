import RemoteFileSystem
import Testing

@Suite struct RemotePathTests {
    @Test func appendsComponentWithSingleSeparator() {
        #expect(RemotePath.root.appending("var").rawValue == "/var")
        #expect(RemotePath("/var").appending("www").rawValue == "/var/www")
    }

    @Test func findsNameAndParent() {
        #expect(RemotePath("/var/www/").name == "www")
        #expect(RemotePath("/var/www").parent == RemotePath("/var"))
        #expect(RemotePath("/var").parent == .root)
        #expect(RemotePath.root.parent == .root)
        #expect(RemotePath("folder").parent == RemotePath("."))
    }

    @Test func listsEveryFolderOnTheWay() {
        #expect(RemotePath("/var/www/").hierarchy == [.root, RemotePath("/var"), RemotePath("/var/www")])
        #expect(RemotePath.root.hierarchy == [.root])
    }

    @Test func recognizesPathsInsideFolder() {
        #expect(RemotePath("/var/www").isInside(RemotePath("/var")))
        #expect(RemotePath("/var").isInside(RemotePath("/var")))
        #expect(RemotePath("/var").isInside(.root))
        #expect(!RemotePath("/variable").isInside(RemotePath("/var")))
        #expect(!RemotePath("/").isInside(RemotePath("/var")))
    }
}
