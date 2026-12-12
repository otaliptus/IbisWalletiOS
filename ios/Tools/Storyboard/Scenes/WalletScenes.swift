#if DEBUG && targetEnvironment(simulator)
import BitcoinDevKit
import SwiftUI
@testable import IbisKit

extension ScreenBook {
    /// Use a synthetic previous transaction and three public test accounts.
    /// No server is configured and the app never submits the example.
    func coordinatorExample(_ example: RecoveryPhrase) async throws {
        let keys = try ["first", "second", "third"].map { try RecoveryPhrase(example.words, passphrase: $0) }
        let script = MultisigScript.native
        let accounts = try keys.map { try $0.account(path: script.path()) }
        let source = try script.source(threshold: 3, accounts: accounts, sorted: true, signers: Array(keys.prefix(2)))
        try await model.add(WalletRecord(name: "Coordinator", source: source))
        guard let engine = model.bitcoin else { throw WalletError.walletRequired }
        let receiving = try engine.receive(index: 0)
        let scriptPubkey = try Address(address: receiving.address, network: .bitcoin).scriptPubkey().toBytes()
        var bytes = Data([1, 0, 0, 0, 1]) + Data(repeating: 0x11, count: 32)
        bytes += Data([0, 0, 0, 0, 0, 255, 255, 255, 255, 1])
        bytes += BitcoinEncoding.little(UInt64(100_000)) + BitcoinEncoding.sized(scriptPubkey)
        bytes += Data(repeating: 0, count: 4)
        engine.recordBroadcast(try Transaction(transactionBytes: bytes))
        let recipient = Recipient(address: "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", amount: 25_000)
        let review = try engine.prepare([recipient], rate: 3, selected: [], frozen: [], policy: CoinPolicy())
        let partial = try engine.sign(review)
        guard partial.signatures == SignatureProgress(present: 2, required: 3) else { throw WalletError.signing }
        try await detail("signature-progress", ReviewView(initial: partial))
    }

    /// Exercise the actual owner and duress policies with the preview host's
    /// temporary vault. No device enrollment or personal wallet is involved.
    func biometricExample() async throws {
        try await model.applySecurity(.biometrics(true))
        try await detail("biometric-setup", DuressSetupView(detail: SecurityView.PINKind.duress.detail))
        let travel = WalletRecord(name: "Travel", source: .address("1BoatSLRHtKNngkdXEeobR76b53LETtpyT"))
        try await model.applySecurity(.addDuress(pin: "200002", wallet: DuressWallet(travel)))
        guard model.configuration?.hasPIN == false, model.configuration?.biometricsOnClear == true else {
            throw WalletError.invalidPin
        }
        try await detail("biometric-security", SecurityView())
        try await show("biometric-duress", UnlockView())
    }

    func basics(_ wallet: WalletRecord) async throws {
        model.drawer = true
        try await show("drawer", WalletHome())
        model.drawer = false
        let destinations: [(String, Destination)] = [
            ("generate", .generate), ("import", .restore), ("manage", .manage),
            ("node-setup", .node), ("multisig", .multisig), ("servers", .servers),
            ("security", .security), ("backup", .backup), ("settings", .preferences),
            ("layers", .layers), ("tools", .tools), ("about", .about),
            ("signer", .signer), ("broadcast", .broadcast), ("decoder", .decoder),
            ("sweep", .sweep), ("checksum", .checksum), ("sign-message", .signMessage),
            ("verify-message", .verifyMessage), ("addresses", .addresses),
            ("coins", .coins), ("silent", .silentPayments), ("payjoin", .payjoin)
        ]
        for (name, destination) in destinations {
            model.path = [destination]
            try await show(name, WalletHome())
        }
        model.path = []
        try await detail("edit-wallet", WalletSettingsView(wallet: wallet))
        let formats: [(String, ImportView.Kind)] = [
            ("electrum", .electrum), ("account", .account), ("descriptor", .descriptor),
            ("address", .address), ("wif", .wif), ("liquid", .liquid)
        ]
        for (label, kind) in formats {
            try await detail("import-" + label, ImportView(startingKind: kind))
        }
        for section in [SettingsSection.appearance, .transactions, .connectivity, .services] {
            model.expandedSettings = [section]
            try await detail("settings-" + section.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"), PreferencesView())
        }
        model.expandedSettings.removeAll()
    }
}
#endif
