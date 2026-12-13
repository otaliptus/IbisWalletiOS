#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

/// Shared by generated and imported wallets, including the separate duress profile.
private struct WalletCreationOptions {
    var path = ""
    var gap = "20"
    var birthday = ""

    func wallet(name: String, source: WalletSource, tip: UInt32?) throws -> WalletRecord {
        guard let limit = UInt32(gap), (1...5000).contains(limit) else { throw WalletError.invalidKey }
        guard let birthday = WalletBirthday(birthday, tip: tip) else { throw WalletError.invalidBirthday }
        return WalletRecord(name: name.trimmed, source: source, gap: limit, birthday: birthday.height)
    }
}

struct BirthdayField: View {
    @Binding var text: String
    let tip: UInt32?

    var body: some View {
        Field("Birthday height", $text, keyboard: .numberPad)
        if WalletBirthday(text, tip: tip) == nil {
            Hint(WalletError.invalidBirthday.rawValue, color: Ibis.red)
        }
        if let tip { LabeledContent(tr("Chain tip"), value: String(tip)) }
    }
}

private struct AdvancedWalletFields: View {
    @EnvironmentObject private var model: WalletModel
    @Binding var options: WalletCreationOptions
    var showsPath = true

    var body: some View {
        Panel {
            DisclosureGroup(tr("Advanced")) {
                VStack(spacing: 12) {
                    if showsPath { Field("Custom derivation path", $options.path) }
                    Field("Gap limit", $options.gap, keyboard: .numberPad)
                    BirthdayField(text: $options.birthday, tip: model.bitcoinTip)
                }.padding(.top, 12)
            }
        }
    }
}

struct GenerateView: View {
    var prepare: ((WalletRecord) throws -> Void)?
    @State private var options = WalletCreationOptions()
    @EnvironmentObject private var model: WalletModel
    @State private var count = 12
    @State private var name = ""
    @State private var type = AddressType.segwit
    @State private var passphrase = ""
    @State private var dice = ""
    @State private var useDice = false
    @State private var generated: GeneratedSeed?
    @State private var copied = false
    @State private var seedCopy: Int?
    @State private var showSeedQR = false
    @State private var verified = false
    @State private var saving = false

    var body: some View {
        Page("Generate Wallet") {
            if generated == nil {
                Panel {
                    Field("Wallet name", $name)
                    LabeledPicker("Address type", selection: $type) {
                        ForEach(AddressType.allCases.filter { $0 != .nested }, id: \.self) { Text(tr($0.title)).tag($0) }
                    }
                    Picker(tr("Seed words"), selection: $count) {
                        Text("12").tag(12)
                        Text("24").tag(24)
                    }.pickerStyle(.segmented)
                    Field("Passphrase (optional)", $passphrase, secret: true)
                    Toggle(tr("Dice rolls"), isOn: $useDice).tint(Ibis.orange)
                    if useDice {
                        if count == 12 {
                            Hint("Dice only. Roll a fair six-sided die at least 50 times. No device randomness is mixed in.")
                        } else {
                            Hint("Dice only. Roll a fair six-sided die at least 100 times. No device randomness is mixed in.")
                        }
                        Field("Dice rolls", $dice, secret: true, keyboard: .numberPad)
                        Hint("\(dice.removingWhitespace.count) / \(count == 12 ? 50 : 100)")
                    }
                }
                AdvancedWalletFields(options: $options)
                Button(tr("Generate")) { generate() }
                    .buttonStyle(ActionStyle())
                    .disabled(name.trimmed.isEmpty || (useDice && dice.trimmed.isEmpty) ||
                              WalletBirthday(options.birthday, tip: model.bitcoinTip) == nil)
            } else if let generated {
                Panel("Recovery phrase") {
                    LabeledContent(tr("Master fingerprint"), value: generated.fingerprint)
                        .accessibilityIdentifier("generate.fingerprint")
                    WordGrid(phrase: generated.recovery.words)
                    seedActions(generated)
                    Hint("Write down the words in order. Anyone with your backup can spend your funds.", color: Ibis.amber)
                    if !passphrase.isEmpty { Hint("Recovery also requires your passphrase.") }
                    Toggle(tr("I have backed up my recovery phrase"), isOn: $verified).tint(Ibis.orange)
                }
                Button(tr("Create Wallet")) {
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            let source = try WalletSource.fromWords(generated.recovery, type: type, customPath: options.path)
                            var wallet = try options.wallet(name: name, source: source, tip: model.bitcoinTip)
                            wallet.arkGeneratedHere = !useDice
                            if let prepare { try prepare(wallet) }
                            else { try await model.add(wallet) }
                        } catch { model.report(error) }
                    }
                }.buttonStyle(ActionStyle()).disabled(!verified || saving)
                Button(tr("Back")) { resetBackup(); self.generated = nil }
                    .buttonStyle(ActionStyle(filled: false)).disabled(saving)
            }
        }
        .sheet(isPresented: $showSeedQR) {
            if let generated {
                NavigationStack {
                    Page("SeedQR") {
                        QRCodeView(content: generated.qr, dimension: 310)
                        Hint("Write down the words in order. Anyone with your backup can spend your funds.", color: Ibis.amber)
                        if !generated.recovery.passphrase.isEmpty { Hint("Recovery also requires your passphrase.") }
                    }.toolbar { Button(tr("Close")) { showSeedQR = false } }
                }.privacySensitive()
            }
        }
    }

    private func seedActions(_ seed: GeneratedSeed) -> some View {
        HStack {
            Button {
                seedCopy = IbisClipboard.copy(seed.recovery.words, sensitive: true)
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 44, height: 44)
            }
            .accessibilityLabel(tr(copied ? "Copied" : "Copy seed phrase"))
            .accessibilityIdentifier("generate.copy")
            .copyFeedback($copied)
            Spacer()
            Button { generate() } label: { Image(systemName: "arrow.clockwise").frame(width: 44, height: 44) }
                .accessibilityLabel(tr("Regenerate")).accessibilityIdentifier("generate.regenerate")
            Spacer()
            Button { showSeedQR = true } label: { Image(systemName: "qrcode").frame(width: 44, height: 44) }
                .accessibilityLabel("SeedQR").accessibilityIdentifier("generate.seedQR")
        }.disabled(saving)
    }

    private func generate() {
        do {
            let seed = try GeneratedSeed(count: count, dice: useDice ? dice : "", passphrase: passphrase)
            resetBackup()
            generated = seed
        } catch { model.report(error) }
    }

    private func resetBackup() {
        if let seedCopy { IbisClipboard.clear(ifCurrent: seedCopy) }
        seedCopy = nil
        copied = false
        showSeedQR = false
        verified = false
    }
}

struct WordGrid: View {
    var phrase: String
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 10)], spacing: 10) {
            ForEach(Array(phrase.split(separator: " ").enumerated()), id: \.offset) { index, word in
                HStack(spacing: 8) {
                    Text("\(index + 1)").foregroundStyle(Ibis.muted).font(.caption.monospacedDigit())
                    Text(word).font(Ibis.font(16, .semibold)).minimumScaleFactor(0.65).lineLimit(1)
                    Spacer(minLength: 0)
                }.padding(9).background(Ibis.field, in: RoundedRectangle(cornerRadius: 8))
            }
        }.privacySensitive()
    }
}

struct ImportView: View {
    enum Kind: String, CaseIterable {
        case words = "Seed phrase", electrum = "Electrum", account = "Extended key"
        case descriptor = "Descriptor", address = "Bitcoin address", wif = "Private key (WIF)"
        case liquid = "Liquid descriptor"
    }

    @EnvironmentObject private var model: WalletModel
    @State private var kind: Kind

    private let prepare: ((WalletRecord) throws -> Void)?

    init(startingKind: Kind = .words, prepare: ((WalletRecord) throws -> Void)? = nil) {
        _kind = State(initialValue: startingKind)
        self.prepare = prepare
    }
    @State private var name = ""
    @State private var material = ""
    @State private var choosing = false
    @State private var visible = false
    @State private var passphrase = ""
    @State private var fingerprint = ""
    @State private var options = WalletCreationOptions()
    @State private var type = AddressType.segwit
    @State private var saving = false

    var body: some View {
        Page("Import Wallet") {
            Panel {
                Field("Wallet name", $name)
                LabeledPicker("Import type", selection: Binding(get: { kind }, set: changeKind)) {
                    ForEach(Kind.allCases.filter { prepare == nil || $0 != .liquid }, id: \.self) { Text(tr($0.rawValue)).tag($0) }
                }
                Field(kind.rawValue, $material, secret: !visible, multiline: true, seedWords: kind == .words)
                AdaptiveRow { stacked in
                    Toggle(tr("Show"), isOn: $visible).tint(Ibis.orange)
                    if !stacked { Spacer() }
                    ScanButton(account: .wallet(type)) { read($0, fromQR: true) }
                }
                Button(tr("Choose file")) { choosing = true }
                    .accessibilityIdentifier("import.file")
                if kind == .words || kind == .electrum {
                    let count = material.split(whereSeparator: \.isWhitespace).count
                    Hint("\(count) \(tr("words"))").accessibilityIdentifier("import.count")
                }
                if kind == .words || kind == .electrum { Field("Passphrase (optional)", $passphrase, secret: true) }
                if [.words, .account, .wif].contains(kind) {
                    LabeledPicker("Address type", selection: $type) {
                        ForEach(AddressType.allCases, id: \.self) { Text(tr($0.title)).tag($0) }
                    }
                }
                if kind == .account { Field("Master fingerprint", $fingerprint) }
            }
            AdvancedWalletFields(options: $options, showsPath: [.account, .words, .electrum].contains(kind))
            Button(tr("Import Wallet")) { save() }.buttonStyle(ActionStyle())
                .disabled(name.trimmed.isEmpty || material.trimmed.isEmpty || saving ||
                          WalletBirthday(options.birthday, tip: model.bitcoinTip) == nil)
                .accessibilityIdentifier("import.confirm")
            if prepare == nil {
                NodeImportButton()
                Button { model.navigate(.multisig) } label: { Label(tr("Multisig"), systemImage: "person.2") }
                    .buttonStyle(ActionStyle(filled: false))
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { selection in
            do { read(try WalletFile.read(selection.get(), maximum: 512_000), fromQR: false) }
            catch { if !error.isUserCancelled { model.report(WalletError.invalidFile) } }
        }
    }

    private func changeKind(_ next: Kind) {
        kind = next
        material = ""
        passphrase = ""
        visible = false
        options.path = ""
        fingerprint = ""
    }

    private func read(_ data: Data, fromQR: Bool) {
        do {
            let item = try WalletImport.decode(data, preferred: type, electrum: kind == .electrum,
                                               compactSeed: fromQR && kind == .words)
            switch item {
            case let .words(phrase, format):
                changeKind(format == .bip39 ? .words : .electrum)
                material = phrase
            case let .account(key, detected, master, origin):
                changeKind(.account)
                type = detected
                fingerprint = master
                options.path = origin
                material = key
            case .descriptor(let value):
                changeKind(.descriptor)
                material = value
            case .liquid(let value):
                guard prepare == nil else { throw WalletError.invalidKey }
                changeKind(.liquid)
                material = value
            case .address(let value):
                changeKind(.address)
                material = value
            case .wif(let value):
                changeKind(.wif)
                material = value
            }
        } catch { model.report(error) }
    }

    private func source() throws -> WalletSource {
        let value = material.trimmed
        switch kind {
        case .words, .electrum:
            let words = value.isASCIIDigits ? try SeedPhrase.fromQR(value) : value
            let format: SeedFormat
            if kind == .electrum {
                guard let detected = SeedPhrase.electrumFormat(words) else { throw WalletError.invalidSeed }
                format = detected
            } else { format = .bip39 }
            let recovery = try RecoveryPhrase(words, passphrase: passphrase, format: format)
            return try .fromWords(recovery, type: type, customPath: options.path)
        case .liquid: return .liquid(try LiquidWallet.validate(value).description)
        case .address: return .address(value)
        case .account:
            if value.hasPrefix("[") || value.hasPrefix("{") {
                guard case let .account(key, detected, master, origin) = try WalletImport.decode(Data(value.utf8), preferred: type)
                else { throw WalletError.invalidKey }
                return .extendedKey(key, detected, fingerprint: master, path: origin)
            }
            return try ImportedAccount(value, preferred: type, fingerprint: fingerprint, path: options.path).source
        case .descriptor:
            if value.contains("multi") || value.hasPrefix("{") || value.localizedCaseInsensitiveContains("Policy:") || value.uppercased().hasPrefix("BSMS 1.0") {
                return try MultisigImport.parse(value).source
            }
            return try DescriptorPair.imported(value)
        case .wif: return .wif(value, type)
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                let wallet = try options.wallet(name: name, source: source(), tip: model.bitcoinTip)
                if let prepare { try prepare(wallet) }
                else { try await model.add(wallet) }
            } catch { model.report(error) }
        }
    }
}
#endif
