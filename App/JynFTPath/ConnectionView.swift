import RemoteFileSystem
import SwiftUI
import UniformTypeIdentifiers

struct ConnectionView: View {
    @State private var model = ConnectionModel()
    @State private var isChoosingKey = false

    var body: some View {
        Group {
            if model.isConnected {
                RemoteListView(model: model)
            } else {
                form
            }
        }
        .frame(minWidth: 520, minHeight: 420)
        .fileImporter(isPresented: $isChoosingKey, allowedContentTypes: [.item]) { model.loadPrivateKey(from: $0) }
        .fileDialogBrowserOptions(.includeHiddenFiles)
        .alert(
            "hostKey.title",
            isPresented: Binding(get: { model.unknownHostKey != nil }, set: { if !$0 { model.unknownHostKey = nil } }),
            presenting: model.unknownHostKey
        ) { hostKey in
            Button("hostKey.trust") { Task { await model.trustHostKeyAndConnect(hostKey) } }
            Button("action.cancel", role: .cancel) {}
        } message: { hostKey in
            Text("hostKey.message \(hostKey.fingerprint)")
        }
        .alert(
            "error.title",
            isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }),
            presenting: model.errorMessage
        ) { _ in
            Button("action.close", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private var form: some View {
        Form {
            Section("connection.server") {
                TextField("connection.host", text: $model.host)
                TextField("connection.port", value: $model.port, format: .number.grouping(.never))
                TextField("connection.username", text: $model.username)
            }
            Section("connection.authentication") {
                Picker("connection.method", selection: $model.authenticationMethod) {
                    Text("connection.privateKey").tag(ConnectionModel.AuthenticationMethod.privateKey)
                    Text("connection.password").tag(ConnectionModel.AuthenticationMethod.password)
                }
                switch model.authenticationMethod {
                case .password:
                    SecureField("connection.password", text: $model.password)
                case .privateKey:
                    LabeledContent("connection.privateKey") {
                        if let name = model.privateKeyName { Text(verbatim: name) }
                        Button("connection.chooseKey") { isChoosingKey = true }
                    }
                    SecureField("connection.passphrase", text: $model.passphrase)
                }
            }
            HStack {
                Spacer()
                if model.isConnecting { ProgressView().controlSize(.small) }
                Button("action.connect") { Task { await model.connect() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canConnect)
            }
        }
        .formStyle(.grouped)
    }
}

private struct RemoteListView: View {
    let model: ConnectionModel

    var body: some View {
        Table(model.items) {
            TableColumn("list.name") { item in
                Label { Text(verbatim: item.name) } icon: { Image(systemName: symbol(for: item.kind)) }
            }
            TableColumn("list.size") { item in
                if item.kind == .file, let size = item.size { Text(Int64(clamping: size), format: .byteCount(style: .file)) }
            }
            TableColumn("list.modified") { item in
                if let date = item.modificationDate { Text(date, format: .dateTime) }
            }
        }
        .contextMenu(forSelectionType: RemotePath.self) { _ in } primaryAction: { paths in
            guard let path = paths.first, model.items.contains(where: { $0.path == path && $0.kind != .file }) else { return }
            Task { await model.open(path) }
        }
        .toolbar {
            Button("action.disconnect") { Task { await model.disconnect() } }
        }
    }

    private func symbol(for kind: RemoteItem.Kind) -> String {
        switch kind {
        case .directory: "folder"
        case .symbolicLink: "arrow.up.right"
        case .file, .other: "doc"
        }
    }
}

extension RemoteItem: @retroactive Identifiable {
    public var id: RemotePath { path }
}
