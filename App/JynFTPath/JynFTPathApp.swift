import SwiftUI

@main
struct JynFTPathApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("app.name", id: "main") {
            RootView(model: delegate.model)
        }
        .windowResizability(.contentMinSize)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel(environment: .live)

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.removeItem(at: TransferModel.draggedFilesFolder)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.transfers?.hasActiveTransfers == true else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "transfers.stopQuestion")
        alert.informativeText = String(localized: "transfers.stopWarning")
        alert.addButton(withTitle: String(localized: "transfers.quit"))
        alert.addButton(withTitle: String(localized: "action.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task {
            await model.disconnect()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
