import SwiftUI

struct BrowserView: View {
    let model: AppModel
    let serverPane: PaneModel
    let serverName: String
    @State private var isChoosingFolder = false

    var body: some View {
        HSplitView {
            Group {
                if let localPane = model.localPane {
                    PaneView(pane: localPane, title: Text("browser.mac")) {
                        Button("browser.changeFolder", systemImage: "folder.badge.gearshape") { isChoosingFolder = true }
                    }
                } else {
                    ContentUnavailableView {
                        Label("browser.noFolder", systemImage: "folder")
                    } description: {
                        Text("browser.noFolderHint")
                    } actions: {
                        Button("browser.chooseFolder") { isChoosingFolder = true }
                    }
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            PaneView(pane: serverPane, title: Text(verbatim: serverName)) { EmptyView() }
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            Button("action.disconnect", systemImage: "eject") { Task { await model.disconnect() } }
        }
        .task { await model.restoreLocalFolder() }
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            Task { await model.chooseLocalFolder(result) }
        }
    }
}
