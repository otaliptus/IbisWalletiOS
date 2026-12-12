#if os(iOS)
import SwiftUI

struct MessageView: View {
    let signing: Bool
    var initialID: UUID?
    @EnvironmentObject private var model: WalletModel
    @State private var selected: UUID?
    @State private var address = ""
    @State private var message = ""
    @State private var proof = ""
    @State private var variant: MessageProof.Variant?
    @State private var checked = false
    @State private var pending = false
    @State private var confirming = false
    @State private var change = false
    @State private var index = "0"

    private var wallets: [WalletRecord] { model.profile.wallets.filter { $0.source.supportsMessages } }
    private var wallet: WalletRecord? { wallets.first { $0.id == selected } }

    var body: some View {
        Page(signing ? "Sign Message" : "Verify Message") {
            if signing { signingOptions }
            Panel {
                Field("Bitcoin address", $address, multiline: true)
                ScanButton { data in
                    guard let text = String(data: data, encoding: .utf8) else { model.report(WalletError.invalidFile); return }
                    address = (try? PaymentRequest.parse(text))?.destination ?? text
                }
                Field("Message", $message, multiline: true)
                if signing {
                    Hint("Sign only messages you understand. Signing proves control of an address and can link it to you.")
                    Button(tr("Sign Message")) { confirming = true }
                        .buttonStyle(ActionStyle()).disabled(wallet == nil || address.trimmed.isEmpty || message.isEmpty)
                } else {
                    Field("Signature", $proof, multiline: true)
                    ScanButton { data in proof = String(data: data, encoding: .utf8) ?? "" }
                    Button(tr("Verify Message")) { verify() }.buttonStyle(ActionStyle())
                        .disabled(proof.trimmed.isEmpty || address.trimmed.isEmpty)
                }
                if pending { ProgressView() }
            }
            if signing && !proof.isEmpty {
                Panel("Signature") {
                    CopyText(text: proof)
                    QRCodeView(content: proof)
                    ShareLink(item: proof) { Label(tr("Share"), systemImage: "square.and.arrow.up") }
                }
            } else if checked {
                Panel {
                    if let variant {
                        Label(tr("Valid signature"), systemImage: "checkmark.seal.fill").foregroundStyle(Ibis.green)
                        Hint(variant.rawValue)
                    } else { Label(tr("Invalid signature"), systemImage: "xmark.circle").foregroundStyle(Ibis.red) }
                }
            }
        }
        .onAppear {
            guard signing, selected == nil else { return }
            let candidate = initialID ?? model.profile.currentID
            selected = wallets.first(where: { $0.id == candidate })?.id ?? wallets.first?.id
        }
        .onChange(of: selected) { _, _ in
            index = String(wallet?.receiveIndex ?? 0)
            change = false
            address = ""
            if let wallet, !model.isLocked(wallet) { derive() }
        }
        .onChange(of: address) { _, _ in invalidate() }
        .onChange(of: message) { _, _ in invalidate() }
        .onChange(of: proof) { _, _ in checked = false }
        .disabled(pending)
        .alert(tr("Sign Message"), isPresented: $confirming) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Sign")) { sign() }
        } message: { Text(address + "\n\n" + message) }
    }

    private var signingOptions: some View {
        Panel("Wallet") {
            if wallets.isEmpty { Hint("A single-signature wallet with private keys is required.") }
            else {
                LabeledPicker("Wallet", selection: $selected) {
                    ForEach(wallets) { Text($0.name).tag(Optional($0.id)) }
                }
                if let wallet {
                    if model.isLocked(wallet) {
                        Button(tr("Unlock wallet")) { model.withAccess(to: wallet) { derive() } }
                    } else if case .wif = wallet.source {
                        Button(tr("Use wallet address")) { derive() }
                    } else {
                        HStack(alignment: .bottom) {
                            Field("Index", $index, keyboard: .numberPad)
                            Toggle(tr("Change"), isOn: $change).fixedSize().frame(height: 46)
                        }
                        Button(tr("Use wallet address")) { derive() }
                    }
                }
            }
        }
    }

    private func derive() {
        guard let wallet, !model.isLocked(wallet) else { return }
        do {
            guard let number = UInt32(index), number < 1_000_000 else { throw WalletError.invalidAddress }
            let descriptors = try wallet.source.descriptors()
            let descriptor = change ? descriptors.change : descriptors.external
            guard let descriptor else { throw WalletError.invalidAddress }
            address = try descriptor.deriveAddress(index: number, network: .bitcoin).description
        } catch { model.report(error) }
    }

    private func invalidate() {
        if signing { proof = "" }
        checked = false
        variant = nil
    }

    private func sign() {
        guard let wallet, let session = model.session?.id else { return }
        let target = address
        let text = message
        let slot = UInt32(index)
        let internalChain = change
        model.withAccess(to: wallet) {
            model.authorize(spend: true) {
                pending = true
                Task {
                    defer { pending = false }
                    do {
                        let signature = try await Task.detached {
                            let verifier = try MessageProof(address: target, message: text)
                            if let slot, slot < 1_000_000,
                               let current = try? SigningKey.derive(source: wallet.source, change: internalChain, index: slot),
                               let signed = try? verifier.sign(current) { return signed }
                            return try verifier.sign(SigningKey.resolve(target, in: wallet))
                        }.value
                        guard session == model.session?.id, address == target, message == text,
                              selected == wallet.id, !model.isLocked(wallet) else { return }
                        proof = signature
                    } catch { if session == model.session?.id { model.report(error) } }
                }
            }
        }
    }

    private func verify() {
        do {
            variant = try MessageProof(address: address, message: message).verify(proof)
            checked = true
        } catch { model.report(error) }
    }
}
#endif
