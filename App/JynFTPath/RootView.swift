import FileTransferDomain
import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if let server = model.connectedServer, let serverPane = model.serverPane, let transfers = model.transfers {
                BrowserView(model: model, transfers: transfers, serverPane: serverPane, serverName: server.displayName)
                    .navigationTitle(Text(verbatim: server.displayName))
            } else {
                NavigationSplitView {
                    ServerListView(model: model)
                } detail: {
                    ServerFormView(model: model)
                }
                .navigationTitle("app.name")
            }
        }
        .frame(minWidth: 820, minHeight: 480)
        .task { await model.loadServers() }
        .sheet(item: $model.hostKeyQuestion) { HostKeyView(model: model, question: $0) }
        .alert(
            "error.title",
            isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }),
            presenting: model.errorMessage
        ) { _ in
            Button("action.close", role: .cancel) {}
        } message: {
            Text($0)
        }
    }
}

private struct ServerListView: View {
    @Bindable var model: AppModel

    var body: some View {
        List(model.servers, selection: $model.selectedServerIdentifier) { server in
            VStack(alignment: .leading) {
                Text(verbatim: server.displayName)
                Text(verbatim: "\(server.username)@\(server.host)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contextMenu {
                Button("servers.remove", role: .destructive) { Task { await model.forget(server) } }
            }
        }
        .overlay {
            if model.servers.isEmpty { ContentUnavailableView("servers.empty", systemImage: "server.rack") }
        }
        .toolbar {
            Button("servers.new", systemImage: "plus") { model.selectedServerIdentifier = nil }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 220)
    }
}
