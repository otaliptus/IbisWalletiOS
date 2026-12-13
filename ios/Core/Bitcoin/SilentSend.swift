import BitcoinDevKit
import Foundation

extension BitcoinWallet {
    /// BIP 352 commits to the selected inputs. First price the transaction with
    /// same-size Taproot outputs, then pin those exact inputs for the final PSBT.
    func prepare(_ recipients: [Recipient], rate: Double, selected: Set<String>,
                 frozen: Set<String>, policy: CoinPolicy) throws -> TransactionReview {
        let silent = recipients.indices.filter { recipients[$0].address.lowercased().hasPrefix("sp1") }
        guard !silent.isEmpty else {
            return try prepareStandard(recipients, rate: rate, selected: selected, frozen: frozen, policy: policy)
        }
        guard (1...250).contains(recipients.count) else { throw WalletError.invalidRequest }
        switch source {
        case .mnemonic, .wif: break
        default: throw WalletError.unavailable
        }
        let curve = try Curve()
        let destinations = try silent.map { try SilentAddress(recipients[$0].address, curve: curve).value }
        var preview = recipients
        let placeholder = try Bech32.encode("bc", words: [1] + Bech32.words(Data(repeating: 1, count: 32)), checksum: .modified)
        for index in silent { preview[index] = Recipient(address: placeholder, amount: recipients[index].amount) }
        let initial = try prepareStandard(preview, rate: rate, selected: selected, frozen: frozen, policy: policy)
        let outputs = try silentOutputs(initial.inputs, recipients: destinations, curve: curve)
        var mapping = [String: String]()
        for (index, output) in zip(silent, outputs) {
            let address = try output.address()
            guard mapping[address] == nil else { throw WalletError.invalidTransaction }
            mapping[address] = output.recipient
            preview[index] = Recipient(address: address, amount: recipients[index].amount)
        }
        var final = try prepareStandard(preview, rate: rate, selected: Set(initial.inputs), frozen: frozen, policy: policy)
        guard Set(initial.inputs) == Set(final.inputs), initial.fee == final.fee else { throw WalletError.stale }
        for index in silent {
            let expected = preview[index]
            guard final.outputs.contains(where: {
                $0.destination == expected.address && (expected.amount == nil || expected.amount == $0.amount)
            }) else { throw WalletError.invalidTransaction }
        }
        final.silentRecipients = mapping
        return final
    }

    func silentInputs(_ ids: [String], curve: Curve) throws -> [SilentPayment.Input] {
        let local = Dictionary(uniqueKeysWithValues: wallet.listUnspent().map { ($0.outpoint.identifier, $0) })
        var receiver: SilentReceiver?
        return try ids.map { id -> SilentPayment.Input in
            if let coin = silentLedger.coins[id] {
                guard coin.available, let phrase = source.recovery else { throw WalletError.stale }
                let owner = try receiver ?? SilentReceiver(phrase: phrase)
                receiver = owner
                return try SilentPayment.Input(secret: owner.spendingKey(for: coin), taproot: true)
            }
            guard let coin = local[id] else { throw WalletError.stale }
            let script = coin.txout.scriptPubkey.toBytes()
            // Match Android's supported single-key input types.
            guard [.p2pkh, .p2wpkh, .p2tr].contains(ScriptKind(script)) else { throw WalletError.unavailable }
            let key = try SigningKey.derive(source: source, change: coin.keychain == .internal, index: coin.derivationIndex)
            return try SilentPayment.input(key, prevout: script, curve: curve)
        }
    }

    func silentOutputs(_ ids: [String], recipients: [String], curve: Curve) throws -> [SilentPayment.Output] {
        let keys = try silentInputs(ids, curve: curve)
        return try SilentPayment.create(inputs: keys, outpoints: ids, recipients: recipients, curve: curve)
    }

    func matchSilentOutputs(_ ids: [String], destinations: [String: String],
                            curve: Curve) throws -> [(address: String, recipient: String)] {
        let keys = try silentInputs(ids, curve: curve)
        let pairs = destinations.map { (address: $0.key, recipient: $0.value) }
        return try SilentPayment.match(inputs: keys, outpoints: ids, expected: pairs, curve: curve)
    }
}
