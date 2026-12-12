#if os(iOS)
import Foundation

extension WalletModel {
    func openQueuedURL() {
        guard let url = queuedURL, phase == .wallet, profile.welcomed,
              url.isFileURL || current != nil else { return }
        queuedURL = nil
        route(url)
    }

    /// Opening a link must never overwrite a draft or switch networks before
    /// the user approves the request. A pending approval belongs to one wallet.
    func route(_ url: URL) {
        guard phase == .wallet, profile.welcomed, url.isFileURL || current != nil else {
            if queuedURL == nil { queuedURL = url }
            return
        }
        do {
            if url.isFileURL {
                try previewTransaction(at: url)
            } else {
                try previewPayment(url.absoluteString)
            }
        } catch { report(error) }
    }

    func previewPayment(_ raw: String, origin: IncomingPayment.Origin = .link) throws {
        guard phase == .wallet, let current, !lockedWallet else { throw WalletError.locked }
        guard !spending, !committing, challenge == nil, incomingPayment == nil,
              incomingTransaction == nil, certificateReview == nil else { throw WalletError.stale }
        let request = try PaymentRequest.parse(raw)
        let choices = try request.routes(in: current).filter { availableRails.contains($0.rail) }
        guard !choices.isEmpty else { throw WalletError.unavailable }
        incomingPayment = IncomingPayment(walletID: current.id, original: raw, choices: choices, origin: origin)
    }

    func acceptPayment(_ choice: PaymentRoute, from preview: IncomingPayment) {
        guard preview.id == incomingPayment?.id else { return }
        incomingPayment = nil
        do {
            guard phase == .wallet, let wallet = current, wallet.id == preview.walletID,
                  !lockedWallet, !spending, !committing, challenge == nil, preview.choices.contains(choice),
                  availableRails.contains(choice.rail) else { throw WalletError.stale }
            if wallet.source == .lightning {
                rail = choice.rail
                showNodeBalance()
            } else if rail != choice.rail {
                try activate(rail: choice.rail)
            }
            switch choice.rail {
            case .bitcoin:
                bitcoinDraft = BitcoinSendDraft(unit: preferences.unit, payment: choice.request)
            case .liquid:
                liquidDraft = LiquidSendDraft()
            case .ark, .lightning, .spark:
                if choice.rail == .spark, choice.request.rail != .spark || choice.request.amount != nil {
                    chooseSparkAsset(nil)
                }
                layerDraft = LayerSendDraft(unit: preferences.layerUnit, tokenID: sparkAsset, payment: choice.request)
            }
            payment = choice.request
            home(.send)
        } catch { report(error) }
    }
}
#endif
