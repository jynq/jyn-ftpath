import RemoteFileSystem
import SwiftUI

struct PathBar: View {
    let path: RemotePath
    let open: (RemotePath) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(path.hierarchy, id: \.self) { folder in
                    if folder != .root {
                        Image(systemName: "chevron.forward")
                            .imageScale(.small)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    Button { open(folder) } label: { Text(verbatim: folder.name) }
                        .buttonStyle(.plain)
                        .foregroundStyle(folder == path ? .primary : .secondary)
                        .help(Text(verbatim: folder.rawValue))
                }
            }
        }
        .scrollIndicators(.never)
        .defaultScrollAnchor(.trailing)
        .fixedSize(horizontal: false, vertical: true)
        .id(path)
    }
}
