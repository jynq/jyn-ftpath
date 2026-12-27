import RemoteFileSystem
import SwiftUI

struct RemoteListView: View {
    let model: AppModel

    var body: some View {
        Table(model.items) {
            TableColumn("list.name") { item in
                Label { Text(verbatim: item.name) } icon: { Image(systemName: symbol(for: item.kind)) }
            }
            TableColumn("list.size") { item in
                if item.kind == .file, let size = item.size {
                    Text(Int64(clamping: size), format: .byteCount(style: .file))
                }
            }
            TableColumn("list.modified") { item in
                if let date = item.modificationDate { Text(date, format: .dateTime) }
            }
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
