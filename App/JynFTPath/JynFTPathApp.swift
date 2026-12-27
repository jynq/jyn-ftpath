import SwiftUI

@main
struct JynFTPathApp: App {
    var body: some Scene {
        Window("app.name", id: "connection") {
            ConnectionView()
        }
        .windowResizability(.contentMinSize)
    }
}
