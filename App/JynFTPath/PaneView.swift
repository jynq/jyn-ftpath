import FileTransferDomain
import RemoteFileSystem
import SwiftUI

struct PaneView<Accessory: View>: View {
    private enum NamePrompt {
        case newFolder
        case rename(RemoteItem)
    }

    @Bindable var pane: PaneModel
    let title: Text
    let transfer: ([RemotePath]) -> Void
    let receive: ([RemotePath]) -> Void
    let makeFile: @Sendable (RemotePath) async throws -> URL
    let requestAccess: (RemotePath) -> Void
    @ViewBuilder let accessory: Accessory
    @State private var namePrompt: NamePrompt?
    @State private var typedName = ""
    @State private var itemsToDelete: [RemoteItem] = []
    @State private var isDropTarget = false
    @State private var itemWithPermissions: RemoteItem?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            table
                .dropDestination(for: DroppedItem.self) { items, _ in
                    let paths = items.compactMap { $0.path(for: incomingDirection) }
                    receive(paths)
                    return !paths.isEmpty
                } isTargeted: { isDropTarget = $0 }
                .overlay {
                    if isDropTarget { Rectangle().strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false) }
                }
            Divider()
            footer
        }
        .alert(namePromptTitle, isPresented: isPresented($namePrompt)) {
            TextField("list.name", text: $typedName)
            Button("action.save") { submitName() }
            Button("action.cancel", role: .cancel) {}
        }
        .confirmationDialog(
            pane.side == .mac
                ? Text("browser.trashQuestion \(itemsToDelete.count)")
                : Text("browser.deleteQuestion \(itemsToDelete.count)"),
            isPresented: Binding(get: { !itemsToDelete.isEmpty }, set: { if !$0 { itemsToDelete = [] } })
        ) {
            Button(pane.side == .mac ? "browser.trash" : "browser.delete", role: .destructive) {
                let items = itemsToDelete
                Task { await pane.delete(items) }
            }
            Button("action.cancel", role: .cancel) {}
        } message: {
            if pane.side == .server { Text("browser.deleteWarning") }
        }
        .sheet(item: $itemWithPermissions) { item in
            PermissionsView(item: item) { access in Task { await pane.setAccess(access, for: item) } }
        }
        .alert("error.title", isPresented: isPresented($pane.errorMessage), presenting: pane.errorMessage) { _ in
            Button("action.close", role: .cancel) {}
        } message: {
            Text($0)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            toolbar
            if let path = pane.path { PathBar(path: path, open: navigate) }
        }
        .padding(8)
    }

    private var toolbar: some View {
        HStack {
            title.font(.headline).lineLimit(1)
            Spacer()
            if pane.isLoading { ProgressView().controlSize(.small) }
            Group {
                Button(transferTitle, systemImage: transferSymbol) { transfer(pane.selectedItems.map(\.path)) }
                    .disabled(pane.selection.isEmpty)
                Button("browser.goToStart", systemImage: "house") { pane.startPath.map(navigate) }
                    .disabled(pane.path == pane.startPath)
                Button("browser.goUp", systemImage: "arrow.up") { pane.parentPath.map(navigate) }
                    .disabled(pane.parentPath == nil)
                Button("browser.reload", systemImage: "arrow.clockwise") { Task { await pane.reload() } }
                Button("browser.newFolder", systemImage: "folder.badge.plus") { ask(.newFolder, name: "") }
                Toggle("browser.showHidden", systemImage: "eye", isOn: $pane.showsHiddenItems).toggleStyle(.button)
                accessory
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
    }

    private func navigate(to path: RemotePath) {
        if pane.isAccessible(path) {
            Task { await pane.open(path) }
        } else {
            requestAccess(path)
        }
    }

    private var table: some View {
        Table(of: RemoteItem.self, selection: $pane.selection, sortOrder: $pane.sortOrder) {
            TableColumn("list.name", sortUsing: ItemComparator(field: .name)) { item in
                Label { Text(verbatim: item.name) } icon: { Image(systemName: symbol(for: item.kind)) }
            }
            .width(min: 140, ideal: 220)
            TableColumn("list.size", sortUsing: ItemComparator(field: .size)) { item in
                if item.kind == .file, let size = item.size {
                    Text(Int64(clamping: size), format: .byteCount(style: .file))
                }
            }
            .width(min: 60, ideal: 80)
            TableColumn("list.modified", sortUsing: ItemComparator(field: .modificationDate)) { item in
                if let date = item.modificationDate {
                    Text(date, format: .dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())
                }
            }
            .width(min: 90, ideal: 130)
            TableColumn("list.permissions", sortUsing: ItemComparator(field: .permissions)) { item in
                if let permissions = item.permissions {
                    Text(verbatim: String(permissions.rawValue, radix: 8)).monospaced()
                }
            }
            .width(min: 50, ideal: 60)
        } rows: {
            ForEach(pane.visibleItems) { item in TableRow(item).draggable(paneItem(for: item)) }
        }
        .contextMenu(forSelectionType: RemotePath.self) { paths in
            contextMenu(for: pane.items(at: paths))
        } primaryAction: { paths in
            guard let item = pane.items(at: paths).first else { return }
            Task { await pane.activate(item) }
        }
        .onDeleteCommand { itemsToDelete = pane.selectedItems }
    }

    @ViewBuilder
    private func contextMenu(for items: [RemoteItem]) -> some View {
        if items.isEmpty {
            Button("browser.newFolder") { ask(.newFolder, name: "") }
        }
        if items.count == 1, let item = items.first {
            if item.kind != .file { Button("browser.open") { Task { await pane.activate(item) } } }
            Button("browser.rename") { ask(.rename(item), name: item.name) }
            if item.kind != .symbolicLink { Button("browser.permissions") { itemWithPermissions = item } }
        }
        if !items.isEmpty {
            Button(transferTitle) { transfer(items.map(\.path)) }
            Divider()
            Button(pane.side == .mac ? "browser.trash" : "browser.delete", role: .destructive) { itemsToDelete = items }
        }
    }

    private var footer: some View {
        HStack {
            Text("browser.itemCount \(pane.visibleItems.count)")
            Spacer()
            if !pane.selection.isEmpty { Text("browser.selectedCount \(pane.selection.count)") }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var incomingDirection: TransferRequest.Direction { pane.side == .server ? .upload : .download }

    private var transferTitle: LocalizedStringKey { pane.side == .mac ? "transfers.upload" : "transfers.download" }

    private var transferSymbol: String { pane.side == .mac ? "arrow.up.circle" : "arrow.down.circle" }

    private func paneItem(for item: RemoteItem) -> PaneItem {
        let path = item.path
        let makeFile = makeFile
        return PaneItem(
            reference: PaneItemReference(isOnServer: pane.side == .server, path: path.rawValue),
            isFolder: item.kind == .directory
        ) { try await makeFile(path) }
    }

    private var namePromptTitle: LocalizedStringKey {
        if case .rename = namePrompt { "browser.rename" } else { "browser.newFolder" }
    }

    private func ask(_ prompt: NamePrompt, name: String) {
        typedName = name
        namePrompt = prompt
    }

    private func submitName() {
        let name = typedName
        switch namePrompt {
        case .newFolder: Task { await pane.createFolder(named: name) }
        case .rename(let item): Task { await pane.rename(item, to: name) }
        case nil: break
        }
    }

    private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func symbol(for kind: RemoteItem.Kind) -> String {
        switch kind {
        case .directory: "folder"
        case .symbolicLink: "arrow.up.right"
        case .file, .other: "doc"
        }
    }
}
