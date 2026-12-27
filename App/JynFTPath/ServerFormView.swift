import SwiftUI
import UniformTypeIdentifiers

struct ServerFormView: View {
    @Bindable var model: AppModel
    @State private var isChoosingKey = false

    var body: some View {
        Form {
            Section("connection.server") {
                TextField("connection.name", text: $model.draft.name)
                TextField("connection.host", text: $model.draft.host)
                TextField("connection.port", value: $model.draft.port, format: .number.grouping(.never))
                TextField("connection.username", text: $model.draft.username)
            }
            Section {
                Picker("connection.method", selection: $model.draft.method) {
                    Text("connection.privateKey").tag(ServerDraft.Method.privateKey)
                    Text("connection.password").tag(ServerDraft.Method.password)
                }
                if model.draft.method == .privateKey {
                    LabeledContent("connection.privateKey") {
                        if let keyFile = model.draft.keyFile { Text(verbatim: keyFile.fileName) }
                        Button("connection.chooseKey") { isChoosingKey = true }
                    }
                    SecureField("connection.passphrase", text: $model.draft.secret)
                } else {
                    SecureField("connection.password", text: $model.draft.secret)
                }
                Toggle("connection.remember", isOn: $model.draft.remembersSecret)
            } header: {
                Text("connection.authentication")
            } footer: {
                if model.selectedServerIdentifier != nil { Text("connection.savedSecretHint") }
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
        .disabled(model.isConnecting)
        .fileImporter(isPresented: $isChoosingKey, allowedContentTypes: [.item]) { result in
            Task { await model.chooseKeyFile(result) }
        }
        .fileDialogBrowserOptions(.includeHiddenFiles)
    }
}
