#if os(iOS)
import Foundation

struct IncomingTransaction: Identifiable {
    enum Action: String {
        case sign = "Sign Transaction"
        case broadcast = "Broadcast Transaction"
        case decode = "Decoder"
        case liquid = "Review PSET"
    }

    let id = UUID()
    let walletID: UUID?
    let epoch: UUID
    let document: TransactionFile
    let actions: [Action]
}

extension WalletModel {
    func previewTransaction(at url: URL) throws {
        guard phase == .wallet, !lockedWallet, !spending, !committing, challenge == nil,
              incomingPayment == nil, incomingTransaction == nil, certificateReview == nil,
              importedFile == nil else { throw WalletError.stale }
        let data = try WalletFile.read(url, maximum: TransactionReview.maxBytes * 2)
        let document = try TransactionFile(data)
        let review = try document.validate()
        var actions = [IncomingTransaction.Action]()
        let bitcoinAvailable = current?.source.isBitcoin == true && availableRails.contains(.bitcoin)
        switch document.kind {
        case .pset:
            guard availableRails.contains(.liquid) else { throw WalletError.unavailable }
            actions = [.liquid]
        case .psbt:
            if bitcoinAvailable, review?.finalized == true {
                actions.append(.broadcast)
            } else if bitcoinAvailable, current?.source.canSign == true {
                actions.append(.sign)
            }
            actions.append(.decode)
        case .transaction:
            if bitcoinAvailable { actions.append(.broadcast) }
            actions.append(.decode)
        }
        incomingTransaction = IncomingTransaction(walletID: current?.id, epoch: networkID,
                                                  document: document, actions: actions)
    }

    func acceptTransaction(_ action: IncomingTransaction.Action, from preview: IncomingTransaction) {
        guard incomingTransaction?.id == preview.id else { return }
        incomingTransaction = nil
        do {
            guard phase == .wallet, preview.walletID == current?.id, preview.epoch == networkID,
                  preview.actions.contains(action), !lockedWallet, !spending, !committing,
                  challenge == nil, certificateReview == nil, importedFile == nil else { throw WalletError.stale }
            if action != .decode {
                let target: PaymentRail = action == .liquid ? .liquid : .bitcoin
                guard availableRails.contains(target) else { throw WalletError.unavailable }
                if rail != target { try activate(rail: target) }
            }
            importedFile = preview.document.bytes
            switch action {
            case .liquid: home(.send)
            case .sign: navigate(.signer)
            case .broadcast: navigate(.broadcast)
            case .decode: navigate(.decoder)
            }
        } catch { report(error) }
    }
}
#endif
