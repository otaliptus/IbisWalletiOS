#if os(iOS)
import SwiftUI

struct CoinsView: View {
    @EnvironmentObject private var model: WalletModel
    @Environment(\.dismiss) private var dismiss
    var selecting = false
    var excludeSilent = false

    var body: some View {
        let control = model.coinControl(excludeSilent: excludeSilent)
        let canSelect = model.rail == .liquid || model.bitcoin != nil
        Page("UTXOs") {
            CoinControlPanel(control: control, rail: model.rail, selected: $model.selectedCoins,
                             editable: true, canSelect: canSelect)
            if canSelect && (selecting || !control.rows.isEmpty) {
                Button(tr(selecting ? "Confirm" : "Send")) {
                    if selecting { dismiss() } else { model.home(.send) }
                }.buttonStyle(ActionStyle()).disabled(!selecting && model.selectedCoins.isEmpty)
            }
        }
    }
}

/// Bitcoin, Liquid, SideSwap and layer deposits share the same picker. Embedded
/// pickers edit only the selection, never labels or wallet freeze settings.
struct CoinControlPanel: View {
    @EnvironmentObject private var model: WalletModel
    let control: CoinControl
    let rail: PaymentRail
    @Binding var selected: Set<String>
    var editable = false
    var canSelect = true

    @State private var query = ""
    @State private var pendingDust = Set<String>()

    var body: some View {
        let labels = model.current?.labels[rail]
        let search = CoinSearch(query, labels: labels, translate: tr)
        let results = control.rows.filter { search.matches($0) }
        let allowed = control.selectable
        VStack(alignment: .leading, spacing: 12) {
            if !control.rows.isEmpty { Field("Search", $query) }
            if canSelect && !control.rows.isEmpty {
                selectionControls(results, allowed: allowed)
            }
            if results.isEmpty { Hint("No UTXOs") }
            LazyVStack(spacing: 12) {
                ForEach(results) { row in
                    Panel {
                        HStack {
                            if canSelect {
                                Button {
                                    if selected.contains(row.id) { selected.remove(row.id) }
                                    else { select([row]) }
                                } label: {
                                    Label(amount(row.amount, asset: row.asset),
                                          systemImage: selected.contains(row.id) ? "checkmark.square.fill" : "square")
                                }
                                .accessibilityIdentifier("coin.select." + row.id)
                                .disabled(!row.selectable && !selected.contains(row.id))
                            } else {
                                Text(amount(row.amount, asset: row.asset))
                            }
                            Spacer()
                            if editable { freezeButton(row) }
                        }
                        if let label = labels?.addresses[row.address], !label.isEmpty {
                            Text(verbatim: label).font(Ibis.font(15, .medium))
                        }
                        status(row)
                        if editable {
                            CopyText(text: row.address)
                            DisclosureGroup(row.shortOutpoint) {
                                CopyText(text: row.id)
                                LabelEditor(reference: row.address, transaction: false)
                            }
                        } else {
                            Hint(row.shortOutpoint)
                            CopyText(text: row.address)
                        }
                    }
                }
            }
        }
        .onChange(of: allowed, initial: true) { _, available in
            if !selected.isSubset(of: available) { selected.formIntersection(available) }
        }
        .confirmationDialog(tr("Suspected dust"), isPresented: Binding(get: { !pendingDust.isEmpty }, set: {
            if !$0 { pendingDust = [] }
        })) {
            Button(tr("Select"), role: .destructive) {
                selected.formUnion(pendingDust.intersection(control.selectable))
                pendingDust = []
            }
        } message: { Text(tr("Spending this output can link your addresses.")) }
    }

    @ViewBuilder private func selectionControls(_ results: [CoinControl.Row], allowed: Set<String>) -> some View {
        HStack {
            Button(tr("Select all")) { select(results) }
                .disabled(!results.contains { $0.selectable && !selected.contains($0.id) })
            Spacer()
            Button(tr("Clear selection")) { selected = [] }.disabled(selected.isEmpty)
        }
        if !selected.isEmpty {
            let totals = control.totals(selected)
            LabeledContent(tr("Selected"), value: String(selected.intersection(allowed).count))
            ForEach(totals.keys.sorted(), id: \.self) { asset in
                Text(amount(totals[asset] ?? 0, asset: asset == "BTC" ? nil : asset))
                    .font(Ibis.font(17, .semibold)).foregroundStyle(Ibis.amber)
                    .accessibilityIdentifier("coin.total.\(asset)")
            }
        }
    }

    private func select(_ rows: [CoinControl.Row]) {
        let added = rows.filter { $0.selectable && !selected.contains($0.id) }
        if added.contains(where: \.dust) { pendingDust = Set(added.map(\.id)) }
        else { selected.formUnion(added.map(\.id)) }
    }

    private func amount(_ units: UInt64, asset: String?) -> String {
        if let asset { return model.assetAmount(units, asset: asset) }
        if model.preferences.hidden { return "••••••" }
        let unit = model.preferences.unit
        return unit.format(units) + " " + unit.rawValue
    }

    private func freezeButton(_ row: CoinControl.Row) -> some View {
        Button {
            selected.remove(row.id)
            model.updateWallet {
                if row.frozen { $0.frozen.remove(row.id) } else { $0.frozen.insert(row.id) }
            }
        } label: {
            Label(tr(row.frozen ? "Unfreeze" : "Freeze"), systemImage: "snowflake")
                .font(Ibis.font(14))
        }.disabled(row.reserved)
    }

    @ViewBuilder private func status(_ row: CoinControl.Row) -> some View {
        HStack {
            Hint(row.confirmed ? "Confirmed" : "Pending")
            if row.frozen { Hint("Frozen") }
            if let index = row.index { Hint(tr(row.change ? "Change" : "Receive") + " · #\(index)") }
            else if row.change { Hint("Change") }
        }
        if row.silent {
            Label(row.silentLabel ?? tr("Silent payment"), systemImage: "waveform.slash")
                .foregroundStyle(Ibis.amber)
        }
        if row.reserved {
            Hint(row.payjoin ? "Reserved for Payjoin" : "Reserved for transfer", color: Ibis.amber)
        }
        if row.dust { Hint("Suspected dust", color: Ibis.amber) }
    }
}
#endif
