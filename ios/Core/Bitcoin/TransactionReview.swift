import BitcoinDevKit
import Foundation

struct TransferOutput: Hashable, Codable {
    let destination: String
    let amount: UInt64
    let mine: Bool

    init(destination: String, amount: UInt64, mine: Bool) {
        self.destination = destination
        self.amount = amount
        self.mine = mine
    }

    init(_ output: TxOut, wallet: Wallet?, watched: Data? = nil) {
        let script = output.scriptPubkey
        destination = (try? Address.fromScript(script: script, network: .bitcoin).description)
            ?? "Script " + script.toBytes().hex
        amount = output.value.toSat()
        mine = wallet?.isMine(script: script) ?? (watched == script.toBytes())
    }
}

/// Count the least-signed input, as in Android's coordinator. A signer can
/// contribute several Taproot leaves, but still counts only once per input.
struct SignatureProgress: Equatable {
    let present: Int
    let required: Int

    var complete: Self { Self(present: required, required: required) }

    static func count(_ inputs: [Input], required: Int) -> Self {
        let minimum = inputs.map { input -> Int in
            if input.finalScriptWitness?.isEmpty == false || input.finalScriptSig?.toBytes().isEmpty == false {
                return required
            }
            let taprootKeys = Set(input.tapScriptSigs.keys.map { $0.xonlyPubkey.lowercased() })
            return max(input.partialSigs.count, taprootKeys.count)
        }.min() ?? 0
        return Self(present: min(required, minimum), required: required)
    }
}

struct TransactionReview: Identifiable {
    let id = UUID()
    let inputs: [String]
    let outputs: [TransferOutput]
    let fee: UInt64?
    let vsize: UInt64
    let weight: UInt64
    private(set) var knownInputs = 0
    private(set) var signatures: SignatureProgress?
    let replaceable: Bool
    let psbt: String?
    let compactPSBT: Data?
    let raw: Data?
    let txid: String
    let finalized: Bool
    var replacing: String?
    var previousFee: UInt64?
    var feePackage: FeePackage?
    var requestedRate: Double?
    var silentRecipients = [String: String]()
    // An imported transaction may contain an unrecognized one-time output.
    var knowsRecipients = false

    static let maxBytes = 4_000_000
    static let psbtMagic = Data([0x70, 0x73, 0x62, 0x74, 0xff])

    static func decode(_ file: Data, wallet: Wallet? = nil) throws -> Self {
        let document = try TransactionFile(file)
        switch document.kind {
        case .psbt:
            return try Self(psbt: Psbt(psbtBase64: document.bytes.base64EncodedString()), wallet: wallet)
        case .transaction:
            return try Self(transaction: Transaction(transactionBytes: document.bytes), wallet: wallet)
        case .pset: throw WalletError.invalidTransaction
        }
    }

    init(psbt: Psbt, wallet: Wallet?) throws {
        let transaction = try psbt.extractTx()
        let details = psbt.input()
        let inputs = transaction.input()
        guard details.count == inputs.count, !inputs.isEmpty else { throw WalletError.invalidTransaction }
        // A transaction cannot be reviewed against a previous output from another txid.
        var knownCount = 0
        for (detail, input) in zip(details, inputs) {
            let prevout = input.previousOutput
            let known = wallet?.getUtxo(op: prevout)
            if known != nil { knownCount += 1 }
            if let known, let witness = detail.witnessUtxo {
                guard known.txout.value.toSat() == witness.value.toSat(),
                      known.txout.scriptPubkey.toBytes() == witness.scriptPubkey.toBytes() else {
                    throw WalletError.invalidTransaction
                }
            }
            if let previous = detail.nonWitnessUtxo {
                let index = Int(prevout.vout)
                let outputs = previous.output()
                guard previous.computeTxid() == prevout.txid, outputs.indices.contains(index) else {
                    throw WalletError.invalidTransaction
                }
                if let witness = detail.witnessUtxo {
                    guard witness.value.toSat() == outputs[index].value.toSat(),
                          witness.scriptPubkey.toBytes() == outputs[index].scriptPubkey.toBytes() else {
                        throw WalletError.invalidTransaction
                    }
                }
            }
        }
        let finalized = details.allSatisfy { $0.finalScriptSig != nil || $0.finalScriptWitness != nil }
        try self.init(transaction: transaction, wallet: wallet, psbt: psbt, finalized: finalized)
        knownInputs = knownCount
        if let wallet, let policy = try? MultisigDescriptor(wallet.publicDescriptor(keychain: .external)),
           knownCount > 0 || policy.matchesOrigins(in: details) {
            signatures = .count(details, required: policy.threshold)
        }
    }

    init(transaction: Transaction, wallet: Wallet?, psbt: Psbt? = nil, finalized: Bool = true, knownFee: UInt64? = nil) throws {
        let inputs = transaction.input().map { $0.previousOutput.identifier }
        guard !inputs.isEmpty, !transaction.output().isEmpty, Set(inputs).count == inputs.count,
              !transaction.isCoinbase() else { throw WalletError.invalidTransaction }
        self.inputs = inputs
        if psbt == nil, let wallet {
            knownInputs = transaction.input().filter { wallet.getUtxo(op: $0.previousOutput) != nil }.count
        }
        outputs = transaction.output().map { TransferOutput($0, wallet: wallet) }
        var sum: UInt64 = 0
        for output in outputs {
            guard output.amount <= AmountUnit.maxMoney - sum else { throw WalletError.invalidAmount }
            sum += output.amount
        }
        fee = (try? psbt?.fee()) ?? (try? wallet?.calculateFee(tx: transaction).toSat()) ?? knownFee
        weight = transaction.weight()
        vsize = transaction.vsize()
        replaceable = transaction.isExplicitlyRbf()
        self.psbt = psbt?.serialize()
        if let text = self.psbt, let data = Data(base64Encoded: text),
           let smaller = try? PSBTEncoding.compactExport(data, inputs: inputs.count, outputs: outputs.count),
           smaller.count < data.count {
            compactPSBT = smaller
        } else {
            compactPSBT = nil
        }
        let populated = transaction.input().allSatisfy {
            !$0.scriptSig.toBytes().isEmpty || !$0.witness.isEmpty
        }
        self.finalized = finalized && populated
        self.raw = self.finalized ? transaction.serialize() : nil
        txid = transaction.computeTxid().description
    }

    static func signsAllOutputs(_ sighash: String?) -> Bool {
        guard let name = sighash?.trimmed.nonempty?.uppercased() else { return true }
        return ["ALL", "DEFAULT", "SIGHASH_ALL", "SIGHASH_DEFAULT", "0", "1", "00", "01",
                "0X0", "0X1", "0X00", "0X01", "0X00000000", "0X00000001"].contains(name)
    }

    func sign(using wallet: Wallet) throws -> Self {
        guard let psbt, !finalized, fee != nil else { throw WalletError.invalidTransaction }
        let proposal = try Psbt(psbtBase64: psbt)
        guard proposal.input().allSatisfy({ Self.signsAllOutputs($0.sighashType) }) else {
            throw WalletError.invalidTransaction
        }
        _ = try wallet.sign(psbt: proposal)
        guard proposal.serialize() != psbt else { throw WalletError.signing }
        return try checked(proposal, wallet: wallet)
    }

    /// Clipboard, file and scan returns all go through the same proposal checks.
    func importingSignature(_ bytes: Data, wallet: Wallet?) throws -> Self {
        guard !finalized, psbt != nil else { throw WalletError.invalidTransaction }
        let incoming = try Self.decode(bytes, wallet: wallet)
        if incoming.psbt == nil { return try acceptingFinalTransaction(incoming, wallet: wallet) }
        let result = try combine(with: incoming, wallet: wallet)
        if !result.finalized {
            guard result.psbt != psbt else { throw WalletError.noNewSignatures }
            if let signatures, (result.signatures?.present ?? 0) <= signatures.present {
                throw WalletError.noNewSignatures
            }
        }
        return result
    }

    /// Some signers return a finalized transaction instead of a PSBT.
    /// Only scriptSig and witness data may differ from the unsigned template.
    func acceptingFinalTransaction(_ other: TransactionReview, wallet: Wallet?) throws -> Self {
        guard let psbt, !finalized, let raw = other.raw, other.psbt == nil,
              other.inputs == inputs, other.outputs == outputs else { throw WalletError.invalidTransaction }
        let template = try Psbt(psbtBase64: psbt).extractTx()
        let signed = try Transaction(transactionBytes: raw)
        guard template.lockTime() == signed.lockTime(), template.version() == signed.version(),
              template.input().map(\.sequence) == signed.input().map(\.sequence),
              let fee, other.fee == nil || other.fee == fee else { throw WalletError.invalidTransaction }
        var result = try Self(transaction: signed, wallet: wallet, psbt: nil, finalized: true, knownFee: fee)
        result.signatures = signatures?.complete
        result.replacing = replacing
        result.previousFee = previousFee
        result.feePackage = feePackage
        result.requestedRate = requestedRate
        result.silentRecipients = silentRecipients
        result.knowsRecipients = knowsRecipients
        if let requestedRate { try result.validateFee(rate: requestedRate) }
        return result
    }

    func combine(with other: TransactionReview, wallet: Wallet?) throws -> Self {
        guard let psbt, let incoming = other.psbt else { throw WalletError.invalidTransaction }
        let proposal = try Psbt(psbtBase64: psbt).combine(other: Psbt(psbtBase64: incoming))
        if let wallet { _ = try wallet.finalizePsbt(psbt: proposal) }
        let result = proposal.finalize()
        return try checked(result.couldFinalize ? result.psbt : proposal, wallet: wallet)
    }

    func checked(_ proposal: Psbt, wallet: Wallet?) throws -> Self {
        var signed = try Self(psbt: proposal, wallet: wallet)
        // Finalization can strip key origins from an offline return.
        if signed.finalized, let signatures { signed.signatures = signatures.complete }
        signed.replacing = replacing
        signed.previousFee = previousFee
        signed.feePackage = feePackage
        signed.requestedRate = requestedRate
        signed.silentRecipients = silentRecipients
        signed.knowsRecipients = knowsRecipients
        if signed.finalized, let requestedRate { try signed.validateFee(rate: requestedRate) }
        guard signed.inputs == inputs, signed.outputs == outputs, signed.fee == fee else {
            throw WalletError.invalidTransaction
        }
        return signed
    }
}

extension OutPoint {
    var identifier: String { "\(txid):\(vout)" }
}

extension ChainPosition {
    var height: UInt32? {
        if case .confirmed(let time, _) = self { return time.blockId.height }
        return nil
    }

    var timestamp: UInt64? {
        switch self {
        case .confirmed(let time, _): time.confirmationTime
        case .unconfirmed(let lastSeen): lastSeen
        }
    }
}
