import BitcoinDevKit
import BreezSdkSpark
import Foundation

extension Coin {
    var sparkWeight: UInt64? {
        switch ScriptKind(script) {
        case .p2wpkh: 273
        case .p2tr: 231
        case .p2wsh: 1500
        default: nil
        }
    }

    func fundingInput() throws -> CpfpInput {
        guard let weight = sparkWeight, value > 0 else { throw WalletError.coinSelection }
        return .custom(txid: txid, vout: index, valueSats: value, scriptPubkeyHex: script.hex, signedInputWeight: weight)
    }
}

/// A recovery signer can spend only the reviewed Bitcoin outputs. Any further
/// wallet inputs have to come from an already signed change output of this exit.
actor SparkFundingSigner: CpfpSigner {
    private let record: WalletRecord
    private var allowed: Set<String>
    private var feeBudget: UInt64
    private var signed = [Data: Data]()

    init(record: WalletRecord, funding: [Coin], feeBudget: UInt64) {
        self.record = record
        allowed = Set(funding.map(\.id))
        self.feeBudget = feeBudget
    }

    func signPsbt(psbtBytes: Data) async throws -> Data {
        try Task.checkCancellation()
        if let prior = signed[psbtBytes] { return prior }
        let engine = try BitcoinWallet(source: record.source, snapshot: record.snapshot, gap: record.gap)
        let wallet = engine.wallet
        let psbt = try Psbt(psbtBase64: psbtBytes.base64EncodedString())
        let review = try TransactionReview(psbt: psbt, wallet: wallet)
        let tx = try psbt.extractTx()
        let details = psbt.input()
        let unavailable = record.unavailableCoins(except: record.sparkExit.map { .sparkExit($0.id) })
        var spends = Set<String>()
        for (index, input) in tx.input().enumerated() {
            let ref = input.previousOutput
            let detail = details[index]
            let prevoutScript: Script?
            if let utxo = wallet.getUtxo(op: ref) {
                prevoutScript = utxo.txout.scriptPubkey
            } else if let witness = detail.witnessUtxo {
                prevoutScript = witness.scriptPubkey
            } else if let parent = detail.nonWitnessUtxo,
                      parent.computeTxid() == ref.txid,
                      parent.output().indices.contains(Int(ref.vout)) {
                prevoutScript = parent.output()[Int(ref.vout)].scriptPubkey
            } else {
                prevoutScript = nil
            }
            let owned = wallet.getUtxo(op: ref) != nil
                || prevoutScript.map { wallet.isMine(script: $0) } == true
                || !detail.bip32Derivation.isEmpty
                || !detail.tapKeyOrigins.isEmpty
            if owned {
                guard allowed.contains(ref.identifier), !unavailable.contains(ref.identifier) else {
                    throw WalletError.invalidTransaction
                }
                spends.insert(ref.identifier)
            }
        }
        guard !spends.isEmpty, let fee = review.fee, fee <= feeBudget else { throw WalletError.invalidTransaction }
        var returned = Set<String>()
        for (index, output) in tx.output().enumerated() {
            let bytes = output.scriptPubkey.toBytes()
            if bytes.first == 0x6a && output.value.toSat() == 0 { continue }
            guard wallet.isMine(script: output.scriptPubkey) else { throw WalletError.invalidTransaction }
            returned.insert("\(review.txid):\(index)")
        }
        guard !returned.isEmpty, let result = try review.sign(using: wallet).psbt,
              let data = Data(base64Encoded: result) else { throw WalletError.signing }
        allowed.subtract(spends)
        allowed.formUnion(returned)
        feeBudget -= fee
        signed[psbtBytes] = data
        return data
    }
}

extension SparkWallet {
    static let maxExitSize = 16 * 1024 * 1024

    static func normalizedExit(_ bytes: Data) throws -> String {
        guard bytes.count <= maxExitSize * 2 else { throw WalletError.invalidFile }
        let value = String(decoding: bytes, as: UTF8.self).removingWhitespace.lowercased()
        guard !value.isEmpty, value.utf8.count <= maxExitSize,
              value.utf8.count.isMultiple(of: 2), value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw WalletError.invalidFile }
        return value
    }

    func exportExit() async throws -> Data {
        let hex = try await active().exportUnilateralExitState().exitState
        return try Data(Self.normalizedExit(Data(hex.utf8)).utf8)
    }

    func importExit(_ data: Data) async throws -> ImportUnilateralExitStateResponse {
        let request = try ImportUnilateralExitStateRequest(exitState: Self.normalizedExit(data))
        return try await active().importUnilateralExitState(request: request)
    }

    func quoteExit(destination: String, rate: UInt64, selected: [Coin], recoverableOnly: Bool,
                   leafIDs: [String], walletID: UUID) async throws -> SparkExitQuote {
        let parsed = try PaymentRequest.parse(destination)
        guard parsed.rail == .bitcoin, parsed.amount == nil, parsed.payjoin == nil else {
            throw WalletError.invalidAddress
        }
        let target = try Address(address: parsed.destination, network: .bitcoin).description
        guard (1...AmountUnit.maxMoney).contains(rate), selected.allSatisfy({ $0.sparkWeight != nil }),
              Set(leafIDs).count == leafIDs.count else { throw WalletError.invalidRequest }
        // Exit state is fetched by a real sync, not by a cached heartbeat.
        try await synchronize()
        let info = try await active().getInfo(request: GetInfoRequest(ensureSynced: false))
        guard info.lastSyncError == nil else { throw WalletError.network }
        let kind: CpfpFundingKind
        if let coin = selected.max(by: { ($0.sparkWeight ?? 0) < ($1.sparkWeight ?? 0) }), let weight = coin.sparkWeight {
            kind = .custom(scriptPubkeyHex: coin.script.hex, signedInputWeight: weight)
        } else { kind = .p2wpkh }
        let scope: ExitLeafSelection = leafIDs.isEmpty ? (recoverableOnly ? .recoverableOnly : .all) : .specific(leafIds: leafIDs)
        let params = PrepareRecoverFundsRequest(feeRateSatPerVbyte: rate, fundingKind: kind,
                                                destination: target, selection: scope)
        let result = try await active().prepareRecoverFunds(request: params)
        guard result.destination == target, result.feeRateSatPerVbyte == rate else { throw WalletError.invalidTransaction }
        if !leafIDs.isEmpty, !Set(result.leaves.map(\.leafId)).isSubset(of: Set(leafIDs)) {
            throw WalletError.invalidTransaction
        }
        let balance = leafIDs.isEmpty && !recoverableOnly ? info.balanceSats : nil
        let quote = try SparkExitQuote(prepared: result, funding: selected, walletID: walletID, fullBalance: balance)
        try register(quote.id)
        return quote
    }

    func buildExit(_ quote: SparkExitQuote, record: WalletRecord) async throws -> SparkExitPlan {
        try quote.validate(in: record)
        try consume(quote.id)
        let l1FeeBudget = quote.prepared.cpfpFeeSats + quote.prepared.fanoutFeeSats
        let signer = SparkFundingSigner(record: record, funding: quote.funding, feeBudget: l1FeeBudget)
        let inputs = try quote.funding.map { try $0.fundingInput() }
        let params = RecoverFundsRequest(prepared: quote.prepared, fundingInputs: inputs)
        let result = try await active().recoverFunds(request: params, signer: inputs.isEmpty ? nil : signer)
        try quote.validateResult(result)
        return try SparkExitPlan(result, funding: quote.funding)
    }

    func checkExit(_ plan: SparkExitPlan) async throws -> SparkExitPlan {
        let input = try plan.native()
        let check = try await active().checkRecoverFunds(request: CheckRecoverFundsRequest(recovery: input))
        var refreshed = try plan.updatingStatuses(from: check.recovery)
        switch check.verdict {
        case .done:
            guard refreshed.transactions.allSatisfy({ $0.status == .confirmed }) else {
                throw WalletError.invalidTransaction
            }
            refreshed.status = .complete
        case .valid: refreshed.status = .valid
        case .redo: refreshed.status = .rebuild
        }
        return refreshed
    }
}

struct SparkExitPlan: Codable, Identifiable {
    enum Status: String, Codable {
        case built = "Built", valid = "Checked", complete = "Complete", rebuild = "Rebuild required"
    }

    struct Leaf: Codable, Identifiable {
        let id: String
        let sats: UInt64
        let unilateral: Bool
    }

    var id = UUID()
    var status = Status.built
    let destination: String
    let amount: UInt64
    let fee: UInt64
    let rate: UInt64
    let cooperativeFee: UInt64
    let cpfpFee: UInt64
    let fanoutFee: UInt64
    let refundFee: UInt64
    let sweepFee: UInt64
    let funding: [Coin]
    let leaves: [Leaf]
    private(set) var transactions: [SparkExitTransaction]
    private(set) var failed: [String]

    init(_ response: RecoverFundsResponse, funding: [Coin]) throws {
        amount = response.recoverableValueSats
        fee = response.totalFeeSats
        rate = response.feeRateSatPerVbyte
        cooperativeFee = response.cooperativeFeeSats
        cpfpFee = response.cpfpFeeSats
        fanoutFee = response.fanoutFeeSats
        refundFee = response.refundFeeSats
        sweepFee = response.sweepFeeSats
        destination = response.destination
        self.funding = funding
        leaves = response.leaves.map { Leaf(id: $0.leafId, sats: $0.valueSats, unilateral: $0.method == .unilateral) }
        transactions = try response.transactions.map(SparkExitTransaction.init)
        failed = response.failed.map(\.leafId)
    }

    /// A status check can advance confirmations and timelocks. Replacing a
    /// signed parent or CPFP child requires a new review, even with the same txid.
    func updatingStatuses(from response: RecoverFundsResponse) throws -> Self {
        let next = try Self(response, funding: funding)
        guard destination == next.destination, rate == next.rate, fee == next.fee, amount == next.amount,
              transactions.count == next.transactions.count, !transactions.isEmpty,
              Set(next.transactions.map(\.id)).count == transactions.count else {
            throw WalletError.invalidTransaction
        }
        let byID = Dictionary(uniqueKeysWithValues: next.transactions.map { ($0.id, $0) })
        var result = self
        for (index, row) in transactions.enumerated() {
            guard let update = byID[row.id], row.hex == update.hex,
                  row.kind == update.kind, row.node == update.node, row.csv == update.csv,
                  row.parents == update.parents else { throw WalletError.invalidTransaction }
            // The SDK may omit a confirmed step's CPFP child. Retain the
            // original signed bytes for export and subsequent chain checks.
            guard row.child == update.child || (update.status == .confirmed && update.child == nil) else {
                throw WalletError.invalidTransaction
            }
            result.transactions[index].status = update.status
            result.transactions[index].height = update.height
        }
        result.failed = Array(Set(failed + next.failed)).sorted()
        return result
    }

    func native() throws -> RecoverFundsResponse {
        let rows = leaves.map { RecoverFundsLeaf(leafId: $0.id, valueSats: $0.sats, method: $0.unilateral ? .unilateral : .cooperative) }
        return try RecoverFundsResponse(recoverableValueSats: amount, totalFeeSats: fee, cooperativeFeeSats: cooperativeFee,
                                        cpfpFeeSats: cpfpFee, fanoutFeeSats: fanoutFee, refundFeeSats: refundFee,
                                        sweepFeeSats: sweepFee, leaves: rows, failed: [],
                                        transactions: transactions.map { $0.native() },
                                        fundingInputs: funding.map { try $0.fundingInput() },
                                        feeRateSatPerVbyte: rate, destination: destination)
    }
}

struct SparkExitTransaction: Codable, Identifiable {
    enum Kind: String, Codable {
        case cooperative = "Cooperative", fanOut = "Fan out", node = "Node", refund = "Refund", sweep = "Sweep"
        var native: RecoveryTxKind {
            switch self {
            case .cooperative: .cooperative
            case .fanOut: .fanOut
            case .node: .node
            case .refund: .refund
            case .sweep: .sweep
            }
        }
    }
    enum Status: String, Codable {
        case ready = "Ready", confirmed = "Confirmed", parents = "Waiting for parents", timelock = "Timelocked"
        case unverified = "Unverified"
    }
    let id: String
    let kind: Kind
    let node: String?
    let hex: String
    let child: String?
    let csv: UInt32?
    let parents: [String]
    var status: Status
    var height: UInt32?

    init(_ tx: RecoveryTransaction) throws {
        guard let bytes = Data(hex: tx.txHex), try Transaction(transactionBytes: bytes).computeTxid().description == tx.txid
        else { throw WalletError.invalidTransaction }
        if let child = tx.cpfpTxHex {
            guard let data = Data(hex: child), try Transaction(transactionBytes: data).input().contains(where: {
                $0.previousOutput.txid.description == tx.txid
            }) else { throw WalletError.invalidTransaction }
        }
        id = tx.txid
        node = tx.nodeId
        hex = tx.txHex
        child = tx.cpfpTxHex
        csv = tx.csvTimelockBlocks
        parents = tx.dependsOn
        switch tx.kind {
        case .cooperative: kind = .cooperative
        case .fanOut: kind = .fanOut
        case .node: kind = .node
        case .refund: kind = .refund
        case .sweep: kind = .sweep
        }
        switch tx.status {
        case .confirmed(let block): status = .confirmed; height = block
        case .ready: status = .ready
        case .waitingForDependencies: status = .parents
        case .waitingForTimelock(let block): status = .timelock; height = block
        case .unverified: status = .unverified
        }
    }

    func native() -> RecoveryTransaction {
        let value: ExitTransactionStatus
        switch status {
        case .confirmed: value = .confirmed(blockHeight: height)
        case .ready: value = .ready
        case .parents: value = .waitingForDependencies
        case .timelock: value = .waitingForTimelock(spendableAtHeight: height)
        case .unverified: value = .unverified
        }
        return RecoveryTransaction(kind: kind.native, nodeId: node, txid: id, txHex: hex,
                                   cpfpTxHex: child, csvTimelockBlocks: csv, dependsOn: parents, status: value)
    }
}
