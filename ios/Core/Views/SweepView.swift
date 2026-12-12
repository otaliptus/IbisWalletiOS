#if os(iOS)
import BitcoinDevKit
import SwiftUI

struct SweepView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var key = ""
    @State private var destination = ""
    @State private var feeRate = ""
    @State private var status = ""
    @State private var results = [Sweep]()
    @State private var sent = [String: String]()
    @State private var scanning = false
    @State private var confirming = false
    @State private var connection: UUID?

    var body: some View {
        Page("Sweep Private Key") {
            if results.isEmpty { form.disabled(scanning) }
            else { summary }
            if !status.isEmpty { Hint(status) }
            if scanning || model.spending { ProgressView() }
        }
        .onAppear {
            if feeRate.isEmpty, let rate = model.fees?.medium { feeRate = String(rate) }
            if destination.isEmpty { destination = model.receiveAddress }
        }
        .onChange(of: model.networkID) { _, _ in
            if !model.spending && !scanning { results = []; connection = nil }
        }
        .confirmationDialog(tr("Broadcast the reviewed sweep transactions?"), isPresented: $confirming,
                            titleVisibility: .visible) {
            Button(tr("Sweep"), role: .destructive) { model.authorize(spend: true) { send() } }
        }
    }

    @ViewBuilder private var form: some View {
        Panel {
            Field("Private key (WIF)", $key, secret: true)
            ScanButton { key = String(data: $0, encoding: .utf8) ?? "" }
            Hint("The key stays in memory during the sweep. The selected server will see the addresses being checked.")
        }
        Panel("Destination") {
            Field("Bitcoin address", $destination, multiline: true)
            HStack {
                if !model.receiveAddress.isEmpty {
                    Button(tr("My address")) { destination = model.receiveAddress }
                }
                Spacer()
                ScanButton { bytes in
                    guard let text = String(data: bytes, encoding: .utf8),
                          let request = try? PaymentRequest.parse(text), request.rail == .bitcoin else {
                        model.report(WalletError.invalidAddress)
                        return
                    }
                    destination = request.destination
                }
            }
            FeeSelector(value: $feeRate)
        }
        if model.status == .online {
            Button(tr("Check balance")) { scan() }.buttonStyle(ActionStyle())
                .disabled(scanning || key.isEmpty || destination.isEmpty || feeRate.isEmpty)
        } else {
            Button(tr("Connect")) { model.navigate(.servers) }.buttonStyle(ActionStyle())
        }
    }

    @ViewBuilder private var summary: some View {
        Panel("Destination") { CopyText(text: destination) }
        ForEach(results) { result in
            Panel(result.type.title) {
                CopyText(text: result.address)
                LabeledContent(tr("Amount"), value: model.amount(result.amount, privateDisplay: false))
                LabeledContent(tr("Fee"), value: model.amount(result.fee, privateDisplay: false))
                if let id = sent[result.id] {
                    Hint("Broadcast", color: Ibis.green)
                    CopyText(text: id)
                }
            }
        }
        if sent.count < results.count {
            Button(tr("Sweep")) { confirming = true }.buttonStyle(ActionStyle())
                .disabled(model.spending || connection != model.networkID)
        }
        Button(tr(sent.isEmpty ? "Back" : "Done")) {
            if !sent.isEmpty { model.sync(); model.home() }
            status = ""
            results = []
            sent = [:]
        }.buttonStyle(ActionStyle(filled: false)).disabled(model.spending)
    }

    private func scan() {
        guard let server = model.server, let rate = Double(feeRate.replacingOccurrences(of: ",", with: ".")) else {
            model.report(WalletError.invalidAmount)
            return
        }
        let epoch = model.networkID
        let target = destination.trimmed
        let wif = key.trimmed
        scanning = true
        Task {
            defer { scanning = false; key = "" }
            do {
                let found = try await Sweep.scan(wif: wif, destination: target, rate: rate, server: server) { type in
                    status = tr("Checking") + " · " + type.title
                }
                guard epoch == model.networkID else { throw WalletError.cancelled }
                destination = target
                results = found
                connection = epoch
                status = found.isEmpty ? tr("No UTXOs") : ""
            } catch {
                status = ""
                if epoch == model.networkID { model.report(error) }
            }
        }
    }

    private func send() {
        guard let server = model.server, let epoch = connection, model.networkID == epoch,
              !model.spending, model.status == .online else { model.report(WalletError.offline); return }
        model.spending = true
        Task {
            defer { model.spending = false; status = "" }
            do {
                for result in results where sent[result.id] == nil {
                    guard epoch == model.networkID else { return }
                    status = tr("Broadcast") + " · " + result.type.title
                    let review = try result.sign()
                    guard let bytes = review.raw else { throw WalletError.signing }
                    let tx = try Transaction(transactionBytes: bytes)
                    let id = try await server.broadcast(tx)
                    guard epoch == model.networkID else { return }
                    sent[result.id] = id
                    if let engine = model.bitcoin, engine.wallet.isMine(script: tx.output()[0].scriptPubkey) {
                        engine.recordBroadcast(tx)
                        try model.refreshBitcoin(engine)
                    }
                }
            } catch {
                if epoch == model.networkID { model.report(error) }
            }
        }
    }
}
#endif
