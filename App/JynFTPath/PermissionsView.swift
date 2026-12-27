import RemoteFileSystem
import SwiftUI

struct PermissionsView: View {
    private static let groups: [(title: LocalizedStringKey, shift: UInt16)] = [
        ("permissions.owner", 6), ("permissions.group", 3), ("permissions.others", 0),
    ]
    private static let rights: [(title: LocalizedStringKey, bit: UInt16)] = [
        ("permissions.read", 4), ("permissions.write", 2), ("permissions.execute", 1),
    ]

    let item: RemoteItem
    let save: (UInt16) -> Void
    @State private var access: UInt16
    @Environment(\.dismiss) private var dismiss

    init(item: RemoteItem, save: @escaping (UInt16) -> Void) {
        self.item = item
        self.save = save
        _access = State(initialValue: (item.permissions?.rawValue ?? 0) & 0o777)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: item.name).font(.headline).lineLimit(1)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                ForEach(Self.groups, id: \.shift) { group in
                    GridRow {
                        Text(group.title)
                        ForEach(Self.rights, id: \.bit) { right in
                            Toggle(right.title, isOn: isAllowed(right.bit << group.shift))
                        }
                    }
                }
            }
            HStack {
                Text(verbatim: String(format: "%03o", access)).monospaced().foregroundStyle(.secondary)
                Spacer()
                Button("action.cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("action.save") {
                    save(access)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 420)
    }

    private func isAllowed(_ bit: UInt16) -> Binding<Bool> {
        Binding(get: { access & bit != 0 }, set: { access = $0 ? access | bit : access & ~bit })
    }
}
