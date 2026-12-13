#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct LiquidSendView: View {
    typealias Draft = LiquidSendDraft.Entry
    @EnvironmentObject private var model: WalletModel
    @Binding var form: LiquidSendDraft
    @State private var review: LiquidReview?
    @State private var selecting = false
    @State private var importing = false
    @State private var pset = ""
    @State private var working = false

    private var assets: [String] {
        let known = [LiquidAsset.bitcoin, LiquidAsset.tether]
        let extras = Set(model.liquidSnapshot.assets.keys).union(form.entries.map(\.asset))
        return known + extras.filter { !known.contains($0) }.sorted()
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach($form.entries) { $draft in recipient($draft) }
                Button { form.entries.append(Draft(asset: model.liquidAsset)) } label: {
                    Label(tr("Add recipient"), systemImage: "plus.circle")
                }.buttonStyle(ActionStyle(filled: false)).disabled(form.entries.count >= 250 || form.entries.first?.max == true)
                Panel {
                    Field("Label", $form.label)
                    Field("Fee rate (sat/vB)", $form.rate, keyboard: .decimalPad)
                    Hint("0.1 – 25 sat/vB · L-BTC")
                    Button { selecting = true } label: {
                        MenuRow(title: "Coin control", icon: "square.stack.3d.up",
                                detail: model.selectedCoins.isEmpty ? tr("Automatic") : "\(model.selectedCoins.count) \(tr("selected"))")
                    }
                }
                Button(tr("Review")) { prepare() }.buttonStyle(ActionStyle()).disabled(
                    form.entries.isEmpty || form.entries.contains { $0.address.trimmed.isEmpty || (!$0.max && $0.amount.isEmpty) }
                )
                if working { ProgressView() }
                Panel("PSET") {
                    HStack {
                        ScanButton(receive: decode)
                        Spacer()
                        Button(tr("Import file")) { importing = true }
                    }
                    Field("Base64", $pset, multiline: true)
                    Button(tr("Review PSET")) { decode(Data(pset.utf8)) }.disabled(pset.isEmpty)
                    if let pending = model.current?.pendingPSET {
                        Button(tr("Resume signing")) { decode(Data(pending.utf8)) }
                        Button(tr("Discard draft"), role: .destructive) { model.updateWallet { $0.pendingPSET = nil } }
                    }
                }
            }.frame(maxWidth: 650).padding(16).frame(maxWidth: .infinity)
        }
        .disabled(working)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: model.preferences.layerUnit) { _, unit in form.use(unit) }
        .onAppear {
            form.use(model.preferences.layerUnit)
            if form.entries.isEmpty {
                form.entries = [Draft(asset: model.liquidAsset)]
                if let payment = model.payment, payment.rail == .liquid { apply(payment, id: form.entries[0].id) }
            }
            if let bytes = model.importedFile { model.importedFile = nil; decode(bytes) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do { decode(try WalletFile.read(result.get(), maximum: TransactionReview.maxBytes * 2)) }
            catch { model.report(error) }
        }
        .navigationDestination(isPresented: $selecting) { CoinsView(selecting: true) }
        .navigationDestination(isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } })) {
            if let review { LiquidReviewView(initial: review, label: form.label) }
        }
    }

    private func unit(_ asset: String) -> AmountUnit {
        LiquidAsset.unit(asset, bitcoinUnit: form.unit)
    }

    private func recipient(_ binding: Binding<Draft>) -> some View {
        let draft = binding.wrappedValue
        let ticker = draft.asset == LiquidAsset.bitcoin && unit(draft.asset) == .sats ? "L-sats" : LiquidAsset.symbol(draft.asset)
        return Panel {
            RecipientHeader(removable: form.entries.count > 1, remove: {
                form.entries.removeAll { $0.id == draft.id }
            }) { data in
                do { apply(try PaymentRequest.parse(String(decoding: data, as: UTF8.self)), id: draft.id) }
                catch { model.report(error) }
            }
            LabeledPicker("Asset", selection: Binding(get: { binding.wrappedValue.asset }, set: {
                binding.wrappedValue.asset = $0
                binding.wrappedValue.amount = ""
                binding.wrappedValue.max = false
            })) {
                ForEach(assets, id: \.self) { key in Text(LiquidAsset.symbol(key)).tag(key) }
            }
            Hint(model.assetAmount(model.liquidSnapshot.assets[draft.asset] ?? 0, asset: draft.asset))
            LiquidPrecisionNote(asset: draft.asset)
            Field("Liquid address", binding.address, multiline: true)
                .onChange(of: draft.address) { _, value in
                    if value.lowercased().hasPrefix("liquid") && value.contains(":") {
                        do { apply(try PaymentRequest.parse(value), id: draft.id) } catch { model.report(error) }
                    }
                }
            HStack(alignment: .bottom) {
                if draft.asset == LiquidAsset.bitcoin {
                    BitcoinAmountField(amount: binding.amount, max: draft.max, unit: form.unit, ticker: ticker)
                        .id(draft.address)
                } else {
                    Field(tr("Amount") + " (\(ticker))", binding.amount, keyboard: .decimalPad).disabled(draft.max)
                }
                if form.entries.count == 1 {
                    Button(tr("Max")) { binding.wrappedValue.max.toggle() }
                        .frame(height: 44).foregroundStyle(draft.max ? Ibis.green : Ibis.amber)
                }
            }
        }
    }

    private func apply(_ payment: PaymentRequest, id: UUID) {
        let asset = payment.assetID ?? LiquidAsset.bitcoin
        let validAsset = assets.contains(asset) || (asset.utf8.count == 64 && Data(hex: asset)?.count == 32)
        guard payment.rail == .liquid, validAsset, let i = form.entries.firstIndex(where: { $0.id == id }) else {
            model.report(WalletError.invalidRequest)
            return
        }
        form.entries[i].asset = asset
        form.entries[i].address = payment.destination
        form.entries[i].amount = payment.amount.map(unit(asset).format) ?? ""
        form.entries[i].max = false
        if let text = payment.label ?? payment.message { form.label = text }
    }

    private func prepare() {
        guard let session = model.liquid, let current = model.current else { model.report(WalletError.locked); return }
        guard let fee = Double(form.rate.replacingOccurrences(of: ",", with: ".")) else { model.report(WalletError.invalidAmount); return }
        let policy = model.preferences.coinPolicy
        let selected = model.selectedCoins
        let unavailable = current.unavailableCoins
        guard !policy.requireSelection || !selected.isEmpty else { model.report(WalletError.coinSelection); return }
        working = true
        Task {
            defer { working = false }
            do {
                let recipients = try form.entries.map { draft -> LiquidRecipient in
                    let amount: UInt64?
                    if draft.max && draft.asset == LiquidAsset.bitcoin { amount = nil }
                    else if draft.max {
                        amount = model.liquidSnapshot.coins.filter {
                            $0.asset == draft.asset && (selected.isEmpty || selected.contains($0.id)) &&
                                !unavailable.contains($0.id) && (!policy.confirmedOnly || $0.confirmed)
                        }.reduce(0) { $0 + $1.amount }
                    } else {
                        let input = draft.amount.replacingOccurrences(of: ",", with: ".")
                        amount = try unit(draft.asset).parse(input, maximum: LiquidAsset.maximum(draft.asset))
                    }
                    return LiquidRecipient(address: draft.address.trimmed, asset: draft.asset, amount: amount)
                }
                let result = try await session.prepare(recipients, rate: fee, selected: selected,
                                                       frozen: unavailable, confirmedOnly: policy.confirmedOnly)
                guard model.liquid === session else { return }
                model.updateWallet { $0.pendingPSET = result.pset }
                review = result
            } catch { if model.liquid === session { model.report(error) } }
        }
    }

    private func decode(_ file: Data) {
        guard let session = model.liquid else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let result = try await session.decode(file)
                if model.liquid === session { review = result }
            } catch { model.report(WalletError.invalidTransaction) }
        }
    }
}
#endif
