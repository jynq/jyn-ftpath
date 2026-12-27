import SwiftUI

@main
struct JynFTPathApp: App {
    @State private var model = AppModel(environment: .live)

    var body: some Scene {
        Window("app.name", id: "main") {
            RootView(model: model)
        }
        .windowResizability(.contentMinSize)
    }
}
