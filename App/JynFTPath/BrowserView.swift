import FileTransferDomain
import RemoteFileSystem
import SwiftUI

struct BrowserView: View {
    let model: AppModel
    @Bindable var transfers: TransferModel
    let serverPane: PaneModel
    let serverName: String
    @State private var isChoosingFolder = false
    @State private var suggestedFolder: RemotePath?
    @State private var isConfirmingDisconnect = false

    var body: some View {
        VSplitView {
            panes.frame(maxWidth: .infinity, minHeight: 260, maxHeight: .infinity).layoutPriority(1)
            if !transfers.isEmpty { TransferListView(model: transfers).frame(minHeight: 110, idealHeight: 180) }
        }
        .toolbar {
            Button("action.disconnect", systemImage: "eject") {
                if transfers.hasActiveTransfers { isConfirmingDisconnect = true } else { disconnect() }
            }
        }
        .confirmationDialog("transfers.stopQuestion", isPresented: $isConfirmingDisconnect) {
            Button("action.disconnect", role: .destructive) { disconnect() }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("transfers.stopWarning")
        }
        .confirmationDialog(
            "transfers.conflictQuestion \(transfers.conflictQuestion?.plan.conflicts.count ?? 0)",
            isPresented: isPresented($transfers.conflictQuestion),
            presenting: transfers.conflictQuestion
        ) { question in
            Button("transfers.replace", role: .destructive) { resolve(question, .replace) }
            Button("transfers.keepBoth") { resolve(question, .keepBoth) }
            Button("transfers.skip") { resolve(question, .skip) }
            Button("action.cancel", role: .cancel) {}
        } message: { question in
            Text(verbatim: question.plan.conflicts.prefix(5).map(\.destination.name).formatted(.list(type: .and, width: .narrow)))
        }
        .alert(
            "error.title", isPresented: isPresented($transfers.errorMessage), presenting: transfers.errorMessage
        ) { _ in
            Button("action.close", role: .cancel) {}
        } message: {
            Text($0)
        }
        .task { await model.restoreLocalFolder() }
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            Task { await model.chooseLocalFolder(result) }
        }
        .fileDialogDefaultDirectory(suggestedFolder.map { URL(fileURLWithPath: $0.rawValue) })
        .fileDialogMessage(Text("browser.folderAccessHint"))
    }

    private var panes: some View {
        HSplitView {
            Group {
                if let localPane = model.localPane {
                    PaneView(
                        pane: localPane,
                        title: Text("browser.mac"),
                        transfer: { start($0, .upload) },
                        receive: { start($0, .download) },
                        makeFile: { URL(fileURLWithPath: $0.rawValue) },
                        requestAccess: chooseFolder
                    ) {
                        Button("browser.changeFolder", systemImage: "folder.badge.gearshape") { chooseFolder(near: localPane.path) }
                    }
                } else {
                    ContentUnavailableView {
                        Label("browser.noFolder", systemImage: "folder")
                    } description: {
                        Text("browser.noFolderHint")
                    } actions: {
                        Button("browser.chooseFolder") { chooseFolder(near: nil) }
                    }
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            PaneView(
                pane: serverPane,
                title: Text(verbatim: serverName),
                transfer: { start($0, .download) },
                receive: { start($0, .upload) },
                makeFile: { [transfers] in try await transfers.makeLocalCopy(of: $0) },
                requestAccess: { _ in }
            ) { EmptyView() }
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func chooseFolder(near path: RemotePath?) {
        suggestedFolder = path
        isChoosingFolder = true
    }

    private func start(_ paths: [RemotePath], _ direction: TransferRequest.Direction) {
        Task { await model.transfer(paths, direction: direction) }
    }

    private func resolve(_ question: TransferModel.ConflictQuestion, _ resolution: ConflictResolution) {
        Task { await transfers.resolve(question, with: resolution) }
    }

    private func disconnect() {
        Task { await model.disconnect() }
    }

    private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}
