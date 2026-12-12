#if os(iOS)
import SwiftUI

struct PreferencesView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var changingAlerts = false

    var body: some View {
        Page("Settings") {
            SettingsCard(.appearance, icon: "paintpalette") {
                AppearanceOptions()
                LabeledPicker("Swipe between", selection: model.preference(\.swipeMode)) {
                    ForEach(SwipeMode.allCases, id: \.self) { Text(tr($0.title)).tag($0) }
                }
                Toggle(tr("Privacy mode"), isOn: model.preference(\.hidden))
                LabeledPicker("Bitcoin", selection: model.preference(\.unit)) {
                    ForEach(AmountUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                LabeledPicker("Layer 2", selection: model.preference(\.layerUnit)) {
                    ForEach(AmountUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Divider()
                Text(tr("Animated QR codes")).font(Ibis.font(16, .semibold))
                LabeledPicker("Density", selection: model.preference(\.density)) {
                    ForEach(QRDensity.allCases, id: \.self) { Text(tr($0.rawValue.capitalized)).tag($0) }
                }
                LabeledContent(tr("Brightness"), value: model.preferences.displayPercent(model.preferences.qrBrightness))
                Slider(value: model.preference(\.qrBrightness), in: 0.2...1, step: 0.05)
                    .accessibilityLabel(tr("QR code brightness"))
            }
            SettingsCard(.transactions, icon: "arrow.left.arrow.right") {
                Toggle(tr("Spend Unconfirmed"), isOn: Binding(get: {
                    !model.preferences.coinPolicy.confirmedOnly
                }, set: { enabled in
                    model.preference(\.coinPolicy.confirmedOnly).wrappedValue = !enabled
                }))
                Toggle(tr("RBF by default"), isOn: model.preference(\.coinPolicy.replaceByFee))
                Toggle(tr("Require coin control"), isOn: model.preference(\.coinPolicy.requireSelection))
                Toggle(tr("Consolidate change"), isOn: model.preference(\.coinPolicy.consolidateChange))
                if model.preferences.coinPolicy.consolidateChange {
                    Hint("Spend change first. If it cannot cover the amount and fees, include other available coins.")
                }
                Toggle(tr("Dust protection"), isOn: model.preference(\.coinPolicy.dustProtection))
                if model.preferences.coinPolicy.dustProtection {
                    DustThresholdPicker(limit: model.preference(\.coinPolicy.dustLimit))
                }
                Divider()
                PayjoinOptions()
            }
            SettingsCard(.connectivity, icon: "wifi") {
                if model.session?.decoy == false && model.configuration?.cloak != true {
                    Toggle(tr("Wallet Notifications"), isOn: Binding(get: { model.preferences.notifications }, set: { enabled in
                        changingAlerts = true
                        Task {
                            await model.enableAlerts(enabled)
                            changingAlerts = false
                        }
                    })).disabled(changingAlerts)
                    Hint("Receive private alerts for new incoming payments while syncing. Individually locked wallets are excluded.")
                }
                Toggle(tr("Background Connectivity"), isOn: model.preference(\.keepConnection))
                Hint("Finish a sync when leaving the app. iOS limits background time. Locking disconnects your wallet.")
                Toggle(tr("Read and write NFC tags"), isOn: model.preference(\.nfc)).disabled(!NFCSession.available)
                if !NFCSession.available { Hint("NFC is unavailable on this device.") }
                else { Hint("Read payment requests and exchange PSBTs with compatible NFC tags.") }
            }
            SettingsCard(.services, icon: "network") {
                Button { model.navigate(.servers) } label: { MenuRow(title: "Server Settings", icon: "server.rack") }
                MarketOptionsView(bitcoinFees: true)
                ExplorerOptions(rail: .bitcoin)
            }
        }.tint(Ibis.orange)
    }
}

struct ToolsView: View {
    @EnvironmentObject private var model: WalletModel
    private let tools: [Destination] = [.signer, .broadcast, .signMessage, .verifyMessage, .sweep, .decoder, .checksum]

    var body: some View {
        Page("Tools") {
            Panel {
                ForEach(tools, id: \.self) { item in
                    Button { model.navigate(item) } label: { MenuRow(title: item.rawValue, icon: item.icon) }
                        .accessibilityIdentifier("tools.\(item.rawValue)")
                }
            }
        }
    }
}

struct ChecksumView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var words = ""
    @State private var candidates = [String]()
    @State private var rolls = ""
    @State private var choice = ""

    var body: some View {
        Page("Checksum Helper") {
            Panel {
                Field("First 11 or 23 words", $words, secret: true, seedWords: true)
                    .onChange(of: words) { _, _ in candidates = []; choice = "" }
                Button(tr("Calculate")) {
                    do { candidates = try SeedPhrase.checksumCandidates(words) } catch { model.report(error) }
                }.buttonStyle(ActionStyle())
            }
            if !candidates.isEmpty {
                Panel {
                    Field("Dice rolls", $rolls, secret: true, keyboard: .numberPad)
                    Hint("Enter at least 5 rolls to select a checksum word.")
                    Button(tr("Select")) {
                        do { choice = try SeedPhrase.choose(candidates, dice: rolls) }
                        catch { model.report(error) }
                    }.buttonStyle(ActionStyle()).disabled(rolls.count < 5)
                    if !choice.isEmpty { Text(choice).font(Ibis.font(24, .bold)).foregroundStyle(Ibis.amber) }
                }
                Panel("\(candidates.count)") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84))]) {
                        ForEach(candidates, id: \.self) { word in
                            Text(word).foregroundStyle(choice == word ? Ibis.amber : Ibis.primary)
                        }
                    }
                }
            }
        }
    }
}

struct AboutView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var showDonation = false
    @State private var continueDonation = false
    @State private var copied = false
    private let donation = PaymentRequest.donation

    var body: some View {
        Page("About") {
            UpdateOptions()
            Panel {
                Image("ibis_flying", bundle: .main).resizable().scaledToFit().frame(height: 130)
                    .frame(maxWidth: .infinity)
                Text("Ibis Wallet").font(Ibis.font(21, .bold))
                Hint("Self-custodial Bitcoin wallet")
                Text("MIT License · aeonBTC")
                CopyText(text: "https://github.com/aeonBTC/IbisWallet")
                Hint("Bitcoin Development Kit · Liquid Wallet Kit · Bark · Breez SDK · Tor · URKit")
            }
            Button { copied = false; showDonation = true } label: {
                Label(tr("Donate"), systemImage: "heart.fill")
            }.buttonStyle(ActionStyle()).accessibilityIdentifier("about.donate")
        }
        .sheet(isPresented: $showDonation, onDismiss: openDonation) {
            NavigationStack {
                Page("Donate") {
                    Panel {
                        QRCodeView(content: donation.uri)
                            .highPriorityGesture(LongPressGesture().onEnded { _ in copyAddress() })
                        Button { copyAddress() } label: {
                            HStack {
                                VerbatimText(value: donation.destination)
                                Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 44, height: 44)
                            }
                        }.accessibilityIdentifier("donate.copy")
                        if copied { Hint("Copied", color: Ibis.green) }
                    }
                    Button(tr("Donate")) {
                        continueDonation = true
                        showDonation = false
                    }.buttonStyle(ActionStyle()).accessibilityIdentifier("donate.continue")
                }.toolbar { Button(tr("Close")) { showDonation = false } }
                .copyFeedback($copied)
            }
        }
    }

    private func copyAddress() {
        IbisClipboard.copy(donation.destination, sensitive: false)
        copied = true
    }

    private func openDonation() {
        guard continueDonation else { return }
        continueDonation = false
        do { try model.previewPayment(donation.uri, origin: .donation) }
        catch { model.report(error) }
    }
}
#endif
