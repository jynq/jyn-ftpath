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
}
