#if os(iOS)
import BitcoinDevKit
import SwiftUI
import UniformTypeIdentifiers

struct SparkRecoveryView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var document: ExportDocument?
    @State private var importing = false
    @State private var imported = ""
    @State private var editing = false
    @State private var discarding = false
    @State private var working = false
    private struct BroadcastReview {
        let row: SparkExitTransaction
        let planID: UUID
        let epoch: UUID
        let server: BitcoinServer
    }

    @State private var broadcast: BroadcastReview?
    @State private var preparing: Task<Void, Never>?
    @State private var notice = ""

    var body: some View {
        Page("Unilateral exit") {
            if !model.status.active { LayerConnectButton() }
            Panel("Recovery data") {
                Hint("Exit Spark funds on-chain without operator cooperation. Pays miner fees from L1 and locks funds behind exit timelocks. Last resort, prefer a normal withdrawal when available.", color: Ibis.amber)
                Hint("Keep this file private and update it after receiving funds. The seed alone may be insufficient for an offline exit.")
                Button(tr("Export exit state")) { model.authorize { export() } }
                    .buttonStyle(ActionStyle(filled: false)).disabled(!model.status.active)
                Button(tr("Import exit state")) { model.authorize { importing = true } }
                    .buttonStyle(ActionStyle(filled: false)).disabled(!model.status.active)
                if !imported.isEmpty { Hint(imported) }
            }
            if let plan = model.current?.sparkExit {
                details(plan)
                if plan.status != .complete {
                    Button(tr("Rebuild exit")) { editing = true }
                        .buttonStyle(ActionStyle(filled: false)).disabled(!model.status.active)
                }
                Button(tr("Discard local plan"), role: .destructive) { discarding = true }
            } else {
                Button(tr("Prepare exit")) { editing = true }.buttonStyle(ActionStyle())
                    .disabled(!model.status.active).accessibilityIdentifier("spark.exit.prepare")
            }
            if working || model.spending { ProgressView() }
        }
        .disabled(working || model.spending)
        .onDisappear { preparing?.cancel() }
        .onChange(of: model.networkID) { broadcast = nil }
        .walletExport($document)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do { restore(try WalletFile.read(result.get(), maximum: SparkWallet.maxExitSize * 2)) }
            catch { model.report(error) }
        }
        .navigationDestination(isPresented: $editing) { SparkExitEditor(existing: model.current?.sparkExit) }
        .alert(tr("Discard local exit plan?"), isPresented: $discarding) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Discard"), role: .destructive) { model.authorize { model.updateWallet { $0.sparkExit = nil } } }
        } message: { Text(tr("Keep a backup first. Transactions already broadcast cannot be cancelled here.")) }
        .alert(tr("Broadcast transaction?"), isPresented: Binding(get: { broadcast != nil }, set: {
            if !$0 { broadcast = nil }
        }), presenting: broadcast) { review in
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Broadcast"), role: .destructive) { model.authorize(spend: true) { publish(review) } }
        } message: { review in
            let settings = review.server.settings
            Text("\(review.row.id)\n\(settings.host):\(settings.port)")
        }
    }

    @ViewBuilder private func details(_ plan: SparkExitPlan) -> some View {
        Panel("Recovery plan") {
            Hint(plan.status.rawValue)
            if plan.status == .complete { Hint("Recovery complete. Verify the final transaction on-chain.") }
            if plan.status == .rebuild { Hint("On-chain state diverged - rebuild the exit to continue. Funds are not lost.", color: Ibis.amber) }
            CopyText(text: plan.destination)
            LabeledContent(tr("Recoverable"), value: model.amount(plan.amount))
            LabeledContent(tr("Fee"), value: model.amount(plan.fee))
            if !plan.failed.isEmpty { Hint("Some leaves were not included. Check the remaining balance.", color: Ibis.amber) }
            Button(tr("Check exit")) { check(plan) }.buttonStyle(ActionStyle()).disabled(!model.status.active)
            Button(tr("Export signed transactions")) {
                model.authorize {
                    do { document = try ExportDocument(JSONEncoder().encode(plan), name: "spark-recovery.json") }
                    catch { model.report(error) }
                }
            }
            if plan.transactions.contains(where: { $0.child != nil }) {
                Hint("Broadcast each pair (tx + CPFP child) together with a package-relay node (e.g. Bitcoin Core submitpackage). Cooperative, fan-out and sweep pay their own fee and go alone. Wait for confirmation between steps; refunds wait out their timelock.")
            }
            if !notice.isEmpty { Hint(notice) }
        }
        ForEach(plan.transactions) { row in
            Panel(row.kind.rawValue) {
                Hint(row.status.rawValue)
                if let height = row.height { LabeledContent(tr("Block height"), value: String(height)) }
                if let blocks = row.csv { LabeledContent(tr("Timelock"), value: "\(blocks) " + tr("blocks")) }
                CopyText(text: row.id)
                DisclosureGroup(tr("Raw transaction")) {
                    CopyText(text: row.hex, sensitive: true)
                    if let child = row.child { Hint("CPFP"); CopyText(text: child, sensitive: true) }
                }
                if plan.status == .valid && row.status == .ready {
                    if model.preferences.bitcoinServer == nil {
                        Hint("Select a Bitcoin Electrum server in the Bitcoin tab first.")
                    } else { Button(tr("Broadcast")) { prepare(row, plan: plan) }.buttonStyle(ActionStyle()) }
                }
            }
        }
    }

    private func export() {
        guard let spark = model.spark else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let data = try await spark.exportExit()
                if model.spark === spark { document = ExportDocument(data, name: "spark-exit-state.hex") }
            } catch { if model.spark === spark { model.report(error) } }
        }
    }

    private func restore(_ bytes: Data) {
        guard let spark = model.spark else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let result = try await spark.importExit(bytes)
                guard model.spark === spark else { return }
                let skipped = UInt64(result.skippedConflictingLeaves) + UInt64(result.skippedForeignLeaves)
                imported = "\(tr("Imported")) · \(result.importedLeaves)   \(tr("Skipped")) · \(skipped)"
                model.syncSpark()
            } catch { if model.spark === spark { model.report(WalletError.invalidFile) } }
        }
    }

    private func check(_ plan: SparkExitPlan) {
        guard let spark = model.spark else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let next = try await spark.checkExit(plan)
                guard model.spark === spark, model.current?.sparkExit?.id == plan.id else { return }
                model.updateWallet { $0.sparkExit = next }
            } catch { if model.spark === spark { model.report(error) } }
        }
    }

    // Resolve server trust first. Accepting a new certificate must never
    // authorize publication of an exit transaction.
    private func prepare(_ row: SparkExitTransaction, plan: SparkExitPlan) {
        let epoch = model.networkID
        working = true
        preparing = Task {
            defer { working = false; preparing = nil }
            do {
                let server = try await model.transferServer(epoch: epoch)
                guard !Task.isCancelled, model.networkID == epoch, model.current?.sparkExit?.id == plan.id else { return }
                broadcast = BroadcastReview(row: row, planID: plan.id, epoch: epoch, server: server)
            } catch { if model.networkID == epoch { model.report(error) } }
        }
    }

    private func publish(_ review: BroadcastReview) {
        let row = review.row
        let server = review.server
        let settings = server.settings
        let usesTor = server.route.proxy != nil
        let epoch = review.epoch
        guard let plan = model.current?.sparkExit, plan.id == review.planID, plan.status == .valid,
              model.preferences.bitcoinServer == settings,
              model.preferences.plan(settings, liquid: false).usesTor(settings) == usesTor else {
            model.report(WalletError.stale)
            return
        }
        model.performSparkAction(epoch: epoch) { spark in
            let checked = try await spark.checkExit(plan)
            guard model.networkID == epoch, checked.status == .valid,
                  checked.transactions.contains(where: {
                      $0.id == row.id && $0.hex == row.hex && $0.child == row.child && $0.status == .ready
                  }) else { throw WalletError.stale }
            _ = try await server.connect()
            defer { Task { await server.disconnect() } }
            for hex in [row.hex, row.child].compactMap({ $0 }) {
                guard model.networkID == epoch, let current = model.current, current.sparkExit?.id == plan.id,
                      model.preferences.bitcoinServer == settings,
                      model.preferences.plan(settings, liquid: false).usesTor(settings) == usesTor,
                      let data = Data(hex: hex) else { throw WalletError.stale }
                let tx = try Transaction(transactionBytes: data)
                let unavailable = current.unavailableCoins(except: .sparkExit(plan.id))
                guard unavailable.isDisjoint(with: tx.input().map(\.previousOutput.identifier)) else {
                    throw WalletError.stale
                }
                let hash = try await server.broadcast(tx)
                if epoch == model.networkID { notice = tr("Broadcast") + " · " + hash }
            }
            if model.networkID == epoch { check(plan) }
        }
    }
}

private struct SparkExitEditor: View {
    @EnvironmentObject private var model: WalletModel
    @Environment(\.dismiss) private var dismiss
    @State private var destination: String
    @State private var rate: String
    @State private var recoverable = false
    @State private var selected = Set<String>()
    @State private var leaves = Set<String>()
    @State private var coins = [Coin]()
    @State private var quote: SparkExitQuote?
    @State private var confirm = false
    @State private var epoch = UUID()
    @State private var working = false

    init(existing: SparkExitPlan?) {
        _destination = State(initialValue: existing?.destination ?? "")
        _rate = State(initialValue: String(existing?.rate ?? 2))
        _selected = State(initialValue: Set(existing?.funding.map(\.id) ?? []))
    }

    var body: some View {
        Page("Prepare exit") {
            Panel("Bitcoin destination") {
                Field("Bitcoin address", $destination, multiline: true)
                ScanButton { destination = String(decoding: $0, as: UTF8.self) }
                Field("Fee rate (sat/vB)", $rate, keyboard: .numberPad)
                Toggle(tr("Recoverable only"), isOn: $recoverable).disabled(!leaves.isEmpty)
            }
            Panel("Bitcoin funding") {
                Hint("Use confirmed native SegWit coins from this wallet. Sync Bitcoin first to refresh the list.")
                ForEach(coins) { coin in
                    Toggle(isOn: binding(coin.id, in: $selected)) {
                        VStack(alignment: .leading) {
                            Text(model.amount(coin.value))
                            Hint(coin.id)
                        }
                    }
                }
            }
            Button(tr("Get quote")) { prepare() }.buttonStyle(ActionStyle())
            if let quote { review(quote) }
            if working || model.spending { ProgressView() }
        }
        .disabled(working || model.spending)
        .task {
            do {
                if let record = model.current { coins = try SparkExitQuote.coins(record) }
            } catch { model.report(error) }
        }
        .onChange(of: model.networkID) { quote = nil; confirm = false }
        .onChange(of: selected) { quote = nil }
        .onChange(of: destination) { quote = nil }
        .onChange(of: rate) { quote = nil }
        .onChange(of: recoverable) { quote = nil }
        .alert(tr("Sign recovery transactions?"), isPresented: $confirm) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Sign"), role: .destructive) {
                if let quote { model.authorize(spend: true) { build(quote) } }
            }
        } message: { if let quote { Text("\(quote.prepared.destination)\n\(tr("Fee")) · \(quote.prepared.totalFeeSats) sats") } }
    }

    private func binding(_ id: String, in selection: Binding<Set<String>>) -> Binding<Bool> {
        Binding(get: { selection.wrappedValue.contains(id) }, set: { value in
            if value { selection.wrappedValue.insert(id) } else { selection.wrappedValue.remove(id) }
        })
    }

    @ViewBuilder private func review(_ plan: SparkExitQuote) -> some View {
        let data = plan.prepared
        Panel("Review exit") {
            CopyText(text: data.destination)
            LabeledContent(tr("Recoverable"), value: model.amount(data.recoverableValueSats, privateDisplay: false))
            LabeledContent(tr("You receive"), value: model.amount(plan.arrival, privateDisplay: false))
            DisclosureGroup {
                fee("Cooperative fee", data.cooperativeFeeSats)
                fee("Refund fees", data.refundFeeSats)
                fee("Sweep fee", data.sweepFeeSats)
                fee("CPFP fees", data.cpfpFeeSats)
                fee("Fan-out fee", data.fanoutFeeSats)
            } label: {
                LabeledContent(tr("Total fee"), value: model.amount(data.totalFeeSats, privateDisplay: false))
            }
            if plan.rule == .none {
                Hint("No L1 funding needed.")
            } else {
                LabeledContent(tr("Funding needed"), value: model.amount(plan.required, privateDisplay: false))
                let count = plan.rule.inputCount
                let minimum = plan.rule == .single ? "" : "≥ "
                LabeledContent(tr("Inputs"), value: "\(plan.funding.count) / \(minimum)\(count)")
                if !plan.fundingReady { Hint("Pick funding UTXO", color: Ibis.amber) }
            }
            if let gap = plan.missingBalance {
                Hint("Some leaves were not included. Check the remaining balance.", color: Ibis.amber)
                LabeledContent(tr("Skipped"), value: model.amount(gap, privateDisplay: false))
            }
            if plan.onChainSteps > 0 {
                LabeledContent(tr("Confirmed"), value: String(plan.onChainSteps))
            }
            if plan.hasUnverifiedSteps { Hint("Status unknown - check again shortly", color: Ibis.amber) }
            if data.leaves.isEmpty { Hint("Nothing worth exiting at this fee rate.", color: Ibis.amber) }
            else if !plan.economic { Hint("Fee leaves nothing to recover - lower fee rate", color: Ibis.amber) }
            ForEach(data.leaves, id: \.leafId) { leaf in
                Toggle(isOn: binding(leaf.leafId, in: $leaves)) {
                    VStack(alignment: .leading) {
                        Text(model.amount(leaf.valueSats))
                        Hint(leaf.method == .cooperative ? "Cooperative" : "Unilateral")
                        Hint(leaf.leafId)
                    }
                }
            }
            if !data.skipped.isEmpty { Hint("\(tr("Skipped")) · \(data.skipped.count)", color: Ibis.amber) }
            Hint("Select specific leaves and request a new quote, or leave all unchecked to use the whole quote.")
            Button(tr("Build and sign")) { confirm = true }
                .buttonStyle(ActionStyle())
                .disabled(!plan.economic || !plan.fundingReady ||
                          (!leaves.isEmpty && leaves != Set(data.leaves.map(\.leafId))))
        }
    }

    @ViewBuilder private func fee(_ name: String, _ amount: UInt64) -> some View {
        if amount > 0 { LabeledContent(tr(name), value: model.amount(amount, privateDisplay: false)) }
    }

    private func prepare() {
        guard let spark = model.spark, let record = model.current else { return }
        guard let fee = UInt64(rate) else { model.report(WalletError.invalidAmount); return }
        working = true
        epoch = model.networkID
        Task {
            defer { working = false }
            do {
                let result = try await spark.quoteExit(destination: destination.trimmed, rate: fee,
                                                        selected: coins.filter { selected.contains($0.id) },
                                                        recoverableOnly: recoverable, leafIDs: leaves.sorted(),
                                                        walletID: record.id)
                if model.spark === spark {
                    leaves.formIntersection(result.prepared.leaves.map(\.leafId))
                    quote = result
                }
            } catch { if model.spark === spark { model.report(error) } }
        }
    }

    private func build(_ quote: SparkExitQuote) {
        guard let current = model.current else { return }
        model.performSparkAction(epoch: epoch) { spark in
            let plan = try await spark.buildExit(quote, record: current)
            guard model.spark === spark, current.id == model.current?.id else { return }
            var next = model.profile
            guard let index = next.wallets.firstIndex(where: { $0.id == current.id }) else { throw WalletError.stale }
            next.wallets[index].sparkExit = plan
            try await model.commit(next)
            dismiss()
        }
    }
}
#endif
