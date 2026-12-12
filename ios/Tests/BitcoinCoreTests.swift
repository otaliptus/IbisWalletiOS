#if os(macOS)
import BitcoinDevKit
import XCTest
@testable import IbisKit

/// Optional independent validation of transactions created by the production
/// wallet. This test never uses the operator's Bitcoin configuration or data.
final class BitcoinCoreTests: XCTestCase {
    /// Rehearse a small, single-output return without importing a private key
    /// into the coordinator or sending any transaction to the public network.
    func testWatchOnlyRoundTripWithOfflineSigner() throws {
        try XCTSkipUnless(PrivateChain.enabled,
                          "Set IBIS_REGTEST=1 with bitcoind and bitcoin-cli on PATH.")
        let node = PrivateChain()
        try node.start()
        defer { node.stop() }

        let seed = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let account = try seed.account(path: AddressType.segwit.path)
        let signer = try BitcoinWallet(source: .fromWords(seed, type: .segwit))
        let imported = try ImportedAccount(account.xpub, preferred: .segwit, fingerprint: account.fingerprint)
        let watch = try BitcoinWallet(source: imported.source)
        XCTAssertFalse(watch.canSign)
        XCTAssertEqual(try watch.receive(index: 0).address, try signer.receive(index: 0).address)

        let deposit: UInt64 = 5_000
        try node.fund(watch, value: deposit)
        let reopened = try BitcoinWallet(source: imported.source, snapshot: watch.snapshot())
        XCTAssertEqual(reopened.balance().total, deposit)
        let address = try node.returnAddress()
        let plan = try reopened.prepare([Recipient(address: address, amount: nil)], rate: 2,
                                        selected: [], frozen: [], policy: CoinPolicy())
        let fee = try XCTUnwrap(plan.fee)
        XCTAssertLessThanOrEqual(fee, 500)
        XCTAssertEqual(plan.inputs.count, 1)
        XCTAssertEqual(plan.outputs, [TransferOutput(destination: address, amount: deposit - fee, mine: false)])
        var saved = WalletRecord(name: "Watch only", source: imported.source)
        saved.saveSigningDraft(plan)

        let file = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(plan.psbt)))
        let offline = try OfflineSigner.review(file, wallet: signer.wallet)
        let record = WalletRecord(name: "Offline", source: signer.source)
        let signed = try OfflineSigner(walletID: record.id).sign(offline, using: signer, current: record)
        let resumed = try saved.resumeSigning(in: reopened)
        let returned = try resumed.importingSignature(Data(XCTUnwrap(signed.psbt).utf8), wallet: reopened.wallet)
        XCTAssertTrue(returned.finalized)
        XCTAssertEqual(returned.outputs, plan.outputs)
        XCTAssertEqual(returned.fee, fee)
        try node.check(returned)
        try node.submit(returned, to: reopened)
        XCTAssertEqual(reopened.balance().total, 0)
        try node.confirmReceipt(deposit - fee, at: address)
    }

    func testSpendingOnPrivateChain() throws {
        try XCTSkipUnless(PrivateChain.enabled,
                          "Set IBIS_REGTEST=1 with bitcoind and bitcoin-cli on PATH.")
        let node = PrivateChain()
        try node.start()
        defer { node.stop() }

        let seed = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        for type in AddressType.allCases {
            let engine = try BitcoinWallet(source: .fromWords(seed, type: type))
            try checkSpending(engine, on: node)
        }

        let signers = try ["one", "two"].map { try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: $0) }
        for script in MultisigScript.allCases {
            let accounts = try signers.map { try $0.account(path: script.path()) }
            let source = try script.source(threshold: 2, accounts: accounts, sorted: true, signers: signers)
            try checkSpending(BitcoinWallet(source: source), on: node)
        }
    }

    private func checkSpending(_ engine: BitcoinWallet, on node: PrivateChain) throws {
        try node.fund(engine)
        let recipients = [Recipient(address: "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", amount: 25_000)]
        let plan = try engine.prepare(recipients, rate: 3, selected: [], frozen: [], policy: CoinPolicy())
        let signed = try engine.sign(plan)
        try node.check(signed)

        // Use another instance with no chain state, as an air-gapped signer would.
        let offline = try BitcoinWallet(source: engine.source)
        let record = WalletRecord(name: "Offline", source: engine.source)
        let file = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(plan.psbt)))
        let review = try OfflineSigner.review(file, wallet: offline.wallet)
        let response = try OfflineSigner(walletID: record.id).sign(review, using: offline, current: record)
        let combined = try plan.combine(with: response, wallet: engine.wallet)
        try node.check(combined)
        try node.submit(signed, to: engine)
        for action in FeeAction.allCases {
            let bump = try engine.bump(signed.txid, action: action, rate: 12, frozen: [], policy: CoinPolicy())
            let replacement = try engine.sign(bump)
            try node.check(replacement)
        }
    }
}

/// Each invocation has a fresh data directory, RPC cookie and loopback port.
/// Only address encodings change for regtest. The signed bytes and
/// locking scripts are passed to Bitcoin Core unchanged.
final class PrivateChain {
    static var enabled: Bool { ProcessInfo.processInfo.environment["IBIS_REGTEST"] == "1" }

    private let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: ".build/regtest-\(UUID().uuidString)")
    private let daemon = Process()
    private let port = Int.random(in: 50000...64000)
    private var options: [String] {
        ["-regtest", "-datadir=\(directory.path)", "-conf=\(directory.path)/bitcoin.conf", "-rpcport=\(port)"]
    }

    func start() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data().write(to: directory.appending(path: "bitcoin.conf"))
        daemon.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        daemon.arguments = ["bitcoind"] + options + [
            "-nosettings", "-networkactive=0", "-listen=0", "-listenonion=0", "-discover=0", "-dnsseed=0",
            "-rpcbind=127.0.0.1", "-rpcallowip=127.0.0.1", "-fallbackfee=0.00002000", "-printtoconsole=0",
        ]
        do {
            try daemon.run()
            let chain = try json("getblockchaininfo")
            let network = try json("getnetworkinfo")
            guard chain["chain"] as? String == "regtest", chain["blocks"] as? Int == 0,
                  network["networkactive"] as? Bool == false else { throw WalletError.network }
            _ = try rpc("createwallet", "fixture")
            _ = try rpc("generatetoaddress", "101", rpc("getnewaddress"))
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if daemon.isRunning {
            daemon.terminate()
            daemon.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: directory)
    }

    func fund(_ engine: BitcoinWallet, value: UInt64 = 100_000, index: UInt32 = 0) throws {
        let address = try engine.receive(index: index).address
        let script = try Address(address: address, network: .bitcoin).scriptPubkey()
        let target = try Address.fromScript(script: script, network: .regtest)
        let amount = NSDecimalNumber(decimal: Decimal(value) / 100_000_000).stringValue
        let txid = try rpc("sendtoaddress", target.description, amount)
        let bytes = try XCTUnwrap(Data(hex: rpc("getrawtransaction", txid)))
        _ = try rpc("generatetoaddress", "1", rpc("getnewaddress"))
        engine.recordBroadcast(try Transaction(transactionBytes: bytes))
        XCTAssertTrue(engine.coins().contains { $0.value == value && $0.script == script.toBytes() })
    }

    func returnAddress() throws -> String {
        let address = try Address(address: rpc("getnewaddress", "", "bech32"), network: .regtest)
        return try Address.fromScript(script: address.scriptPubkey(), network: .bitcoin).description
    }

    func confirmReceipt(_ sats: UInt64, at destination: String) throws {
        let script = try Address(address: destination, network: .bitcoin).scriptPubkey()
        let address = try Address.fromScript(script: script, network: .regtest)
        _ = try rpc("generatetoaddress", "1", rpc("getnewaddress"))
        let amount = try rpc("getreceivedbyaddress", address.description, "1")
        XCTAssertEqual(Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")),
                       Decimal(sats) / 100_000_000)
    }

    func check(_ review: TransactionReview) throws {
        let raw = try XCTUnwrap(review.raw).hex
        let reply = try rpc("testmempoolaccept", "[\"\(raw)\"]")
        let results = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [[String: Any]]
        let report = try XCTUnwrap(results?.first)
        XCTAssertEqual(report["txid"] as? String, review.txid)
        XCTAssertEqual(report["allowed"] as? Bool, true, report["reject-reason"] as? String ?? "")
        XCTAssertEqual(report["vsize"] as? UInt64, review.vsize)
    }

    func submit(_ review: TransactionReview, to engine: BitcoinWallet) throws {
        let bytes = try XCTUnwrap(review.raw)
        let id = try rpc("sendrawtransaction", bytes.hex)
        XCTAssertEqual(id, review.txid)
        engine.recordBroadcast(try Transaction(transactionBytes: bytes))
    }

    private func json(_ command: String) throws -> [String: Any] {
        let reply = try rpc(command)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    }

    private func rpc(_ command: String, _ arguments: String...) throws -> String {
        guard daemon.isRunning else { throw WalletError.network }
        let client = Process()
        let result = Pipe()
        client.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        client.arguments = ["bitcoin-cli"] + options + [
            "-rpcconnect=127.0.0.1", "-rpcwait", "-rpcwaittimeout=15", command,
        ] + arguments
        client.standardOutput = result
        try client.run()
        let data = result.fileHandleForReading.readDataToEndOfFile()
        client.waitUntilExit()
        guard client.terminationStatus == 0 else { throw WalletError.network }
        return String(decoding: data, as: UTF8.self).trimmed
    }
}
#endif
