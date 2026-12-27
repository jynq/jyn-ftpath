import FileTransferDomain
import SwiftUI

struct HostKeyView: View {
    let model: AppModel
    let question: HostKeyQuestion

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let trusted = question.trusted {
                Label("hostKey.changedTitle", systemImage: "exclamationmark.shield").font(.headline)
                Text("hostKey.changedMessage")
                fingerprint("hostKey.trusted", trusted)
            } else {
                Label("hostKey.title", systemImage: "questionmark.circle").font(.headline)
                Text("hostKey.message")
            }
            fingerprint("hostKey.presented", question.presented)
            HStack {
                Spacer()
                Button("action.cancel", role: .cancel) { model.hostKeyQuestion = nil }
                    .keyboardShortcut(.cancelAction)
                if question.trusted == nil {
                    Button("hostKey.trust") { Task { await model.trust(question) } }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("hostKey.replace", role: .destructive) { Task { await model.trust(question) } }
                }
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func fingerprint(_ title: LocalizedStringKey, _ hostKey: HostKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: hostKey.fingerprint).font(.body.monospaced()).textSelection(.enabled)
        }
    }
}
