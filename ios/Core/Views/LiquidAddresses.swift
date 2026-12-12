#if os(iOS)
import SwiftUI

struct LiquidAddresses: View {
    private struct Request: Equatable {
        let group: WalletAddressGroup
        let revealed: UInt32
        let asset: String
        let snapshot: UUID
    }

    @EnvironmentObject private var model: WalletModel
    @State private var records = [AddressEntry]()
    @State private var group = WalletAddressGroup.receive
    @State private var loading = false

    private var request: Request {
        Request(group: group, revealed: model.current?.liquidScanThrough ?? 0,
                asset: model.liquidAsset, snapshot: model.liquidSnapshot.id)
    }

    var body: some View {
        Page("Addresses") {
            Picker(tr("Keychain"), selection: $group) {
                ForEach(WalletAddressGroup.allCases, id: \.self) { option in
                    Text(tr(option.rawValue)).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: group) { records = [] }
            AddressRows(group: group, entries: records, labels: model.current?.labels[.liquid].addresses ?? [:],
                        loading: loading) { entry($0) }.id(group)
        }
        .task(id: request) { await load(request) }
    }

    private func entry(_ row: AddressEntry) -> some View {
        Panel {
            HStack {
                Text("#\(row.index)").foregroundStyle(PaymentRail.liquid.tint)
                if group == .used { Hint(row.change ? "Change" : "Receive") }
                if let label = model.current?.labels[.liquid].addresses[row.address] { Hint(label) }
                Spacer()
                if group == .receive {
                    Button(tr("Receive")) {
                        model.liquidAddress(row.index)
                        model.home(.receive)
                    }
                    .disabled(model.status.working)
                }
            }
            if row.used {
                LabeledContent(tr("Transactions"), value: String(row.transactionCount))
                LabeledContent(tr("Balance"), value: model.assetAmount(row.balance, asset: model.liquidAsset))
            }
            CopyText(text: row.address)
            ExplorerLink(reference: row.address, rail: .liquid, address: true)
            DisclosureGroup(tr("Details")) {
                QRCodeView(content: row.address)
                LabelEditor(reference: row.address, transaction: false)
            }
        }
    }

    private func load(_ query: Request) async {
        guard let wallet = model.liquid else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let entries = try await wallet.addresses(group: query.group, asset: query.asset, revealed: query.revealed)
            guard !Task.isCancelled, request == query, wallet === model.liquid else { return }
            records = entries
        } catch {
            if !Task.isCancelled, wallet === model.liquid { model.report(error) }
        }
    }
}
#endif
