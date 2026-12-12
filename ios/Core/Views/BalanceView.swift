#if os(iOS)
import SwiftUI

struct BalanceView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var search = ""
    @State private var selection = HistoryFilter.all
    @State private var from = Date().addingTimeInterval(-30 * 86400)
    @State private var until = Date()
    @State private var limitDates = false
    @State private var showFilters = false
    @State private var detail: Activity?
    @State private var clear = false

    enum HistoryFilter: String, CaseIterable {
        case all = "All", received = "Received", sent = "Sent", pending = "Pending"
    }

    private var filtered: [Activity] {
        let calendar = Calendar.current
        let minDate = calendar.startOfDay(for: from)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: until)) ?? until
        let hidden = model.current?.hiddenIDs(on: model.rail) ?? []
        let query = HistorySearch(search, wallet: model.current, rail: model.rail, locale: model.preferences.locale)
        return model.balance.history.filter { item in
            if hidden.contains(item.id) { return false }
            switch selection {
            case .all: break
            case .pending: if !item.pending { return false }
            case .received: if !item.received { return false }
            case .sent: if !item.sent { return false }
            }
            if limitDates {
                guard let date = item.timestamp, date >= minDate, date < end else { return false }
            }
            return query.matches(item)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                balanceCard
                if model.rail == .bitcoin, !model.isRemoteNode {
                    ForEach(model.payjoins.filter { !$0.dismissed }) { session in
                        Button { model.navigate(.payjoin) } label: {
                            Panel {
                                MenuRow(title: session.sender ? "Payjoin send" : "Payjoin receive",
                                        icon: "arrow.triangle.merge", detail: tr(session.phase.title))
                            }
                        }.buttonStyle(.plain)
                    }
                }
                if model.rail == .bitcoin, model.bitcoin?.silentLedger.enabled == true {
                    Button { model.navigate(.silentPayments) } label: {
                        SilentScanStatus()
                    }.buttonStyle(.plain)
                }
                if model.rail == .liquid { LiquidAssetPicker() }
                if model.rail == .spark { SparkDashboard() }
                if model.rail == .ark { ArkDashboard() }
                if model.rail == .lightning {
                    if model.current?.node?.type != .nwc {
                        NavigationLink { NodeManagement() } label: {
                            Label(tr("Channels and peers"), systemImage: "point.3.connected.trianglepath.dotted")
                        }.buttonStyle(ActionStyle(filled: false)).accessibilityIdentifier("node.channels")
                    }
                } else if [.bitcoin, .liquid].contains(model.rail) {
                    AdaptiveRow { _ in
                        Button { model.navigate(.addresses) } label: { Label(tr("Addresses"), systemImage: "list.bullet") }
                            .accessibilityIdentifier("wallet.addresses")
                        Button { model.navigate(.coins) } label: { Label(tr("UTXOs"), systemImage: "square.stack.3d.up") }
                            .accessibilityIdentifier("wallet.coins")
                    }.buttonStyle(ActionStyle(filled: false))
                }
                if !model.isRemoteNode && (model.rail == .liquid || model.bitcoin != nil) {
                    Button { model.navigate(.swap) } label: {
                        Label(tr("Swap"), systemImage: "arrow.left.arrow.right")
                    }.buttonStyle(ActionStyle(filled: false)).accessibilityIdentifier("wallet.swap")
                }
                HStack {
                    Text(tr("Transactions")).font(Ibis.font(19, .semibold))
                    Spacer()
                    Button { showFilters.toggle() } label: {
                        Image(systemName: showFilters ? "line.3.horizontal.decrease.circle.fill" : "magnifyingglass")
                            .frame(width: 40, height: 40)
                    }.accessibilityLabel(tr("Search"))
                    Menu {
                        ForEach(HistoryFilter.allCases, id: \.self) { item in
                            Button { selection = item } label: {
                                Label(tr(item.rawValue), systemImage: selection == item ? "checkmark" : "circle")
                            }
                        }
                        Divider()
                        Button(tr("Delete transaction history"), role: .destructive) { clear = true }
                        if model.current?.hiddenTransactions.isEmpty == false {
                            Button(tr("Show previously hidden transactions")) { model.updateWallet { $0.hiddenTransactions = [] } }
                        }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 40, height: 40) }
                }
                if showFilters {
                    Panel {
                        Field("Search", $search)
                        Toggle(tr("Date range"), isOn: $limitDates)
                        if limitDates {
                            DatePicker(tr("From"), selection: $from, displayedComponents: .date)
                            DatePicker(tr("To"), selection: $until, displayedComponents: .date)
                        }
                    }
                }
                let results = filtered
                if results.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath").font(.title2).foregroundStyle(Ibis.muted)
                        Hint("No transactions")
                    }.frame(maxWidth: .infinity).padding(.vertical, 40)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(results) { item in
                            Button { detail = item } label: { HistoryRow(item: item) }
                            Divider()
                        }
                    }
                }
            }.frame(maxWidth: 650).padding(16).frame(maxWidth: .infinity)
        }
        .refreshable { model.sync(full: true) }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: showFilters) { if !showFilters { search = ""; limitDates = false } }
        .navigationDestination(item: $detail) { item in ActivityDetail(item: item) }
        .confirmationDialog(tr("Delete transaction history?"), isPresented: $clear, titleVisibility: .visible) {
            Button(tr("Delete"), role: .destructive) {
                let ids = Set(model.balance.history.map(\.id))
                let rail = model.rail
                model.updateWallet { $0.removeFromHistory(ids, rail: rail) }
            }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(tr("This permanently removes the displayed asset’s history and transaction labels on this device. Chain and recovery data are kept to track funds."))
        }
    }

    private var balanceCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            AdaptiveRow(spacing: 8) { stacked in
                Label(model.rail.rawValue, systemImage: model.rail.symbol)
                    .foregroundStyle(model.rail.tint).font(Ibis.font(17, .semibold))
                if !stacked { Spacer() }
                Button { model.navigate(.servers) } label: {
                    HStack(spacing: 6) {
                        if model.status.working { ProgressView().controlSize(.small) }
                        else { Circle().fill(model.status.active ? Ibis.green : Ibis.muted).frame(width: 7, height: 7) }
                        Text(tr(model.status.rawValue)).font(Ibis.font(13, .medium)).foregroundStyle(Ibis.primary)
                    }.padding(.horizontal, 10).padding(.vertical, 4).frame(minHeight: 32).background(Ibis.background.opacity(0.65), in: Capsule())
                }
            }
            Button {
                if model.rail == .bitcoin {
                    model.profile.preferences.unit = model.preferences.unit == .bitcoin ? .sats : .bitcoin
                } else {
                    model.profile.preferences.layerUnit = model.preferences.layerUnit == .bitcoin ? .sats : .bitcoin
                }
                model.save()
            } label: {
                Text(model.sparkToken.map { model.sparkAmount($0.units, token: $0) } ?? model.amount(model.balance.total)).font(Ibis.font(36, .bold))
                    .foregroundStyle(Ibis.primary).monospacedDigit().minimumScaleFactor(0.45).lineLimit(1)
            }.accessibilityIdentifier("balance.total")
            if let fiat = model.fiat(model.balance.total) { Hint("≈ " + fiat) }
            AdaptiveRow { stacked in
                VStack(alignment: .leading, spacing: 5) {
                    Hint(model.rail == .lightning ? "Local balance" : [.spark, .ark].contains(model.rail) ? "Available" : "Confirmed")
                    Text(model.sparkToken.map { model.sparkAmount($0.units, token: $0) } ?? model.amount(model.balance.confirmed))
                }
                .accessibilityElement(children: .combine)
                if !stacked { Spacer() }
                VStack(alignment: stacked ? .leading : .trailing, spacing: 5) {
                    if model.rail == .spark {
                        Hint("Recoverable BTC")
                        Text(model.amount(model.sparkState.recoverable))
                    } else if model.rail == .ark {
                        Hint("Pending")
                        Text(model.amount(model.arkState.pending))
                    } else if model.rail == .lightning {
                        Hint("Remote balance")
                        Text(model.nodeReserve.map { model.amount($0) } ?? "—")
                    } else {
                        Hint("Pending")
                        Text(model.amount(model.balance.total - min(model.balance.confirmed, model.balance.total)))
                    }
                }
                .accessibilityElement(children: .combine)
            }.font(Ibis.font(15, .medium)).monospacedDigit()
            if !model.status.active && !model.status.working {
                Button {
                    if [.spark, .ark].contains(model.rail) { model.navigate(.servers) }
                    else if model.isRemoteNode { model.connectNode() }
                    else if model.rail == .liquid, let server = model.preferences.liquidServer { model.connectLiquid(server) }
                    else if model.rail == .bitcoin, let server = model.preferences.bitcoinServer { model.connect(server) }
                    else { model.navigate(.servers) }
                } label: {
                    Label(tr("Connect"), systemImage: "bolt.horizontal.circle")
                        .font(Ibis.font(15, .semibold)).frame(maxWidth: .infinity, minHeight: 40)
                        .background(Ibis.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
                }
            }
        }
        .padding(18)
        .background(Ibis.card)
        .background(model.rail.tint)
        .overlay {
            LinearGradient(colors: [model.rail.tint.opacity(Ibis.theme == .amoled ? 0.05 : 0.13), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing).allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(Ibis.border, lineWidth: 0.7))
    }
}

struct HistoryRow: View {
    @EnvironmentObject private var model: WalletModel
    let item: Activity

    private var formattedAmount: String {
        if let token = item.token, let units = item.tokenUnits { return model.sparkAmount(units, token: token) }
        if item.rail == .liquid { return model.assetAmount(item.delta.magnitude, asset: item.asset) }
        return model.amount(item.delta.magnitude)
    }

    var body: some View {
        let label = model.current?.labels[item.rail].transactions[item.id]
        let origin = model.current?[history: item.rail].transactionSources[item.id]?.title
        AdaptiveRow(spacing: 8) { stacked in
            Image(systemName: item.failed ? "xmark.circle" : item.pending ? "clock" : item.sent ? "arrow.up.right" : "arrow.down.left")
                .foregroundStyle(item.sent ? Ibis.amber : Ibis.green)
                .frame(width: 38, height: 38).background(Ibis.field, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(label ?? origin.map(tr) ?? item.memo.nonempty ?? tr(item.sent ? "Sent" : "Received"))
                    .font(Ibis.font(15, .medium)).lineLimit(stacked ? 3 : 1)
                if let date = item.timestamp {
                    Text(model.preferences.displayDate(date)).font(Ibis.font(13)).foregroundStyle(Ibis.muted)
                }
            }
            if !stacked { Spacer() }
            VStack(alignment: stacked ? .leading : .trailing, spacing: 4) {
                Text((item.sent ? "−" : "+") + formattedAmount)
                    .font(Ibis.font(15, .semibold)).minimumScaleFactor(0.7).lineLimit(1)
                if let value = model.fiat(for: item) {
                    Text("≈ " + value).font(Ibis.font(13)).foregroundStyle(Ibis.muted).lineLimit(1)
                }
            }
        }.padding(.vertical, 10).foregroundStyle(Ibis.primary).contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
}
#endif
