#if os(iOS)
import SwiftUI

struct AddressRows<Row: View>: View {
    let group: WalletAddressGroup
    let entries: [AddressEntry]
    let labels: [String: String]
    let loading: Bool
    @ViewBuilder var row: (AddressEntry) -> Row
    @State private var browser = AddressBrowser()

    var body: some View {
        let visible = browser.results(entries, labels: labels)
        Field("Search", $browser.query)
        if loading { ProgressView() }
        LazyVStack(spacing: 10) {
            ForEach(visible) { entry in row(entry) }
            if !loading, browser.query.trimmed.isEmpty, entries.count > visible.count {
                let remaining = entries.count - visible.count
                let title = group == .used ? tr("Show all") + " (\(remaining))" : tr("Show more")
                Button(title) { browser.expand(group) }
                    .accessibilityIdentifier("addresses.expand")
                    .buttonStyle(ActionStyle(filled: false))
            }
        }
        if !loading, visible.isEmpty { Hint("No addresses") }
    }
}

struct AddressesView: View {
    private struct Request: Equatable {
        var group: WalletAddressGroup
        var silentRevision: UUID?
        var wallet: UUID?
        var height: UInt32
        var transactions: Int
        var balance: UInt64
    }

    @EnvironmentObject private var model: WalletModel
    @State private var group = WalletAddressGroup.receive
    @State private var selected: AddressEntry?
    @State private var entries = [AddressEntry]()
    @State private var loading = false

    private var request: Request {
        Request(group: group, silentRevision: model.bitcoin?.silentRevision, wallet: model.current?.id, height: model.balance.height,
                transactions: model.balance.history.count, balance: model.balance.total)
    }

    var body: some View {
        Page("Addresses") {
            if let engine = model.bitcoin {
                Picker(tr("Keychain"), selection: $group) {
                    Text(tr("Receive")).tag(WalletAddressGroup.receive)
                    if engine.descriptors.change != nil { Text(tr("Change")).tag(WalletAddressGroup.change) }
                    Text(tr("Used")).tag(WalletAddressGroup.used)
                }
                .pickerStyle(.segmented)
                .onChange(of: group) { entries = [] }
                AddressRows(group: group, entries: entries, labels: model.current?.labels[.bitcoin].addresses ?? [:],
                            loading: loading) { row($0) }.id(group)
            } else if !model.receiveAddress.isEmpty {
                CopyText(text: model.receiveAddress)
                ExplorerLink(reference: model.receiveAddress, rail: .bitcoin, address: true)
            }
        }
        .task(id: request) { await load(request) }
        .sheet(item: $selected) { entry in details(entry) }
    }

    private func row(_ entry: AddressEntry) -> some View {
        Button { selected = entry } label: {
            Panel {
                HStack {
                    if entry.silent { Hint("Silent payment", color: Ibis.amber) }
                    else {
                        Text("#\(entry.index)").foregroundStyle(Ibis.amber)
                        Hint(entry.change ? "Change" : "Receive")
                    }
                    Spacer()
                    Text(model.amount(entry.balance)).font(Ibis.font(14, .medium))
                }
                if let label = model.current?.labels[.bitcoin].addresses[entry.address] { Hint(label) }
                VerbatimText(value: entry.address).frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(Ibis.primary)
        }
        .accessibilityIdentifier("address.\(entry.change ? "change" : "receive").\(entry.index)")
    }

    private func details(_ entry: AddressEntry) -> some View {
        NavigationStack {
            Page("Address") {
                QRCodeView(content: entry.address)
                CopyText(text: entry.address)
                LabeledContent(tr("Balance"), value: model.amount(entry.balance))
                LabeledContent(tr("Transactions"), value: String(entry.transactionCount))
                ExplorerLink(reference: entry.address, rail: .bitcoin, address: true)
                LabelEditor(reference: entry.address, transaction: false)
                if !entry.change && !entry.used {
                    Button(tr("Receive")) {
                        model.changeAddress(entry.index)
                        selected = nil
                        model.home(.receive)
                    }.buttonStyle(ActionStyle())
                }
            }.toolbar { Button(tr("Close")) { selected = nil } }
        }
    }

    private func load(_ query: Request) async {
        guard let engine = model.bitcoin else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let rows = try await engine.addressPage(group: query.group)
            guard !Task.isCancelled, request == query, model.bitcoin === engine else { return }
            entries = rows
        } catch { if !Task.isCancelled, model.bitcoin === engine { model.report(error) } }
    }
}
#endif
