import FileTransferDomain
import SwiftUI

struct TransferListView: View {
    let model: TransferModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            List(model.visibleTransfers) { TransferRow(model: model, transfer: $0) }
        }
    }

    private var header: some View {
        HStack {
            Text("transfers.title").font(.headline)
            Text("transfers.finishedCount \(model.summary.finishedCount) \(model.summary.fileCount)")
                .foregroundStyle(.secondary)
            if model.preparationCount > 0 { ProgressView().controlSize(.small) }
            if model.hasActiveTransfers {
                ProgressView(value: model.summary.fraction).frame(maxWidth: 200)
            }
            if model.skippedItemCount > 0 {
                Label("transfers.skipped \(model.skippedItemCount)", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .help("transfers.skippedHint")
            }
            Spacer()
            if model.hasActiveTransfers {
                Button("transfers.cancelAll") { Task { await model.cancelAll() } }
            }
            Button("transfers.clear") { Task { await model.clear() } }
                .disabled(model.summary.inactiveCount == 0 && model.skippedItemCount == 0)
        }
        .controlSize(.small)
        .lineLimit(1)
        .padding(8)
    }
}

private struct TransferRow: View {
    let model: TransferModel
    let transfer: Transfer

    var body: some View {
        HStack {
            Image(systemName: transfer.request.direction == .upload ? "arrow.up.circle" : "arrow.down.circle")
                .accessibilityLabel(transfer.request.direction == .upload ? "transfers.upload" : "transfers.download")
            Text(verbatim: transfer.request.destination.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(Text(verbatim: transfer.request.destination.rawValue))
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            status.foregroundStyle(.secondary).frame(minWidth: 220, alignment: .trailing)
            action.labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 20)
        }
    }

    @ViewBuilder
    private var status: some View {
        switch transfer.state {
        case .waiting:
            Text("transfers.waiting")
        case .running:
            ProgressView(value: fraction).frame(width: 90)
            Text(verbatim: "\(formatted(transfer.transferredBytes)) / \(formatted(transfer.size))").monospacedDigit()
        case .reconnecting:
            Label("transfers.reconnecting", systemImage: "wifi.exclamationmark")
        case .finished:
            Label("transfers.finished", systemImage: "checkmark")
        case .cancelled:
            Text("transfers.cancelled")
        case .failed(let failure):
            Label {
                Text(ErrorDescription.message(for: failure))
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var action: some View {
        switch transfer.state {
        case .waiting, .running, .reconnecting:
            Button("action.cancel", systemImage: "xmark.circle") { Task { await model.cancel(transfer) } }
        case .failed, .cancelled:
            Button("transfers.retry", systemImage: "arrow.clockwise.circle") { Task { await model.retry(transfer) } }
        case .finished:
            EmptyView()
        }
    }

    private var fraction: Double {
        transfer.size == 0 ? 1 : min(1, Double(transfer.transferredBytes) / Double(transfer.size))
    }

    private func formatted(_ byteCount: UInt64) -> String {
        Int64(clamping: byteCount).formatted(.byteCount(style: .file))
    }
}
