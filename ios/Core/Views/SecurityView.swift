#if os(iOS)
import LocalAuthentication
import SwiftUI

struct PINEditor: View {
    let title: String
    let detail: String
    var destructive = false
    var dismissOnSubmit = true
    let submit: (String) -> Void
    @State private var entered = ""
    @State private var repeated = ""
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss

    private var valid: Bool {
        entered == repeated && entered.isASCIIDigits && (4...12).contains(entered.count)
    }

    var body: some View {
        Page(title) {
            Panel {
                Hint(detail, color: destructive ? Ibis.red : nil)
                Field("New PIN", $entered, secret: true, keyboard: .numberPad)
                Field("Confirm PIN", $repeated, secret: true, keyboard: .numberPad)
                Hint("Use 4 to 12 digits.")
                if !repeated.isEmpty && repeated != entered { Hint("PINs do not match", color: Ibis.red) }
                Button(tr("Save")) {
                    if destructive { confirming = true } else { apply() }
                }.buttonStyle(ActionStyle(destructive: destructive))
                    .accessibilityIdentifier("pin.save").disabled(!valid)
            }
        }
        .confirmationDialog(tr(detail), isPresented: $confirming, titleVisibility: .visible) {
            Button(tr("Enable"), role: .destructive) { apply() }
            Button(tr("Cancel"), role: .cancel) {}
        }
    }

    private func apply() {
        guard valid else { return }
        let value = entered
        entered = ""
        repeated = ""
        if dismissOnSubmit { dismiss() }
        submit(value)
    }
}

struct SecurityView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var requestedThreshold: Int?
    @State private var removeDecoy = false
    @State private var removePIN = false
    @State private var pendingBiometrics = false
    @State private var editing: PINKind?
    @State private var working = false

    enum PINKind: String, Hashable {
        case app = "App PIN", spend = "Spend PIN", duress = "Duress PIN", wipe = "Wipe PIN", cloak = "Calculator PIN"

        var detail: String {
            switch self {
            case .app: "Enter this PIN to unlock Ibis. Keep a separate backup of your recovery words."
            case .spend: "Confirm signing and spending with this PIN."
            case .duress: "This PIN opens an independent wallet list. Use a different PIN from the unlock and wipe PINs."
            case .wipe: "A special PIN that erases all app data when entered on the lock screen. With Cloak Mode, enter it in the calculator and press =."
            case .cloak: "Enter the PIN in the calculator and tap = to open Ibis. The Home Screen icon changes where supported. The app name remains visible in iOS settings."
            }
        }
    }

    var body: some View {
        Page("Security") {
            if let config = model.configuration {
                let canConfigure = model.session?.decoy == false
                if canConfigure { lockOptions(config) }
                spending
                if canConfigure && (config.hasPIN || config.biometrics) { contingencies(config) }
                Panel("Privacy") {
                    if canConfigure {
                        pinRow(.cloak, enabled: config.cloak)
                        if config.hasWipe {
                            Hint("With Wipe PIN enabled, enter that PIN and press = to erase all app data.", color: Ibis.red)
                        }
                        LabeledPicker("Clear Clipboard", selection: Binding(
                            get: { config.clipboardMode }, set: { change(.clipboard($0)) }
                        )) {
                            ForEach(ClipboardMode.allCases, id: \.self) { mode in
                                Text(tr(mode.rawValue)).tag(mode)
                            }
                        }
                        Hint("Only content copied from Ibis is cleared.")
                        if config.clipboardMode.clearsOnClose && !config.clipboardMode.clearsInBackground {
                            Hint("iOS may close a suspended app without warning. Choose When minimized to clear the clipboard sooner.")
                        }
                    }
                    Hint("iOS can capture screenshots while the wallet is open. Keep recovery information private.")
                }
                if config.hasPIN || config.biometrics || config.cloak {
                    Button(tr("Lock")) { model.lock() }.buttonStyle(ActionStyle(filled: false))
                }
            }
        }
        .disabled(working)
        .tint(Ibis.orange)
        .navigationDestination(item: $editing) { kind in
            if kind == .duress {
                DuressSetupView(detail: kind.detail)
            } else {
                let confirm = kind == .wipe || (kind == .cloak && model.configuration?.hasWipe == true)
                let detail = kind == .cloak && confirm
                    ? "With Wipe PIN enabled, enter that PIN and press = to erase all app data."
                    : kind.detail
                PINEditor(title: kind.rawValue, detail: detail, destructive: confirm) { pin in
                    switch kind {
                    case .app: applyVerified(.pin(pin))
                    case .spend: updateSpend(pin: pin)
                    case .wipe: applyVerified(.wipe(pin))
                    case .cloak: applyVerified(.cloak(pin))
                    case .duress: break
                    }
                }
            }
        }
        .confirmationDialog(tr("Removing the duress PIN deletes the separate wallets it opens."),
                            isPresented: $removeDecoy, titleVisibility: .visible) {
            Button(tr("Remove duress PIN"), role: .destructive) { change(.removeDuress) }
        }
        .confirmationDialog(tr("Remove app PIN?"), isPresented: $removePIN, titleVisibility: .visible) {
            Button(tr("Remove PIN"), role: .destructive) { change(.pin(nil)) }
        }
        .confirmationDialog(tr("Without a PIN, changing the enrolled biometrics may lock you out. Verify your backups first."),
                            isPresented: $pendingBiometrics, titleVisibility: .visible) {
            Button(tr("Enable")) { checkBiometrics { change(.biometrics(true)) } }
        }
        .alert(tr("Auto-wipe"), isPresented: Binding(get: { requestedThreshold != nil }, set: {
            if !$0 { requestedThreshold = nil }
        }), presenting: requestedThreshold) { number in
            Button(tr("Enable"), role: .destructive) { change(.threshold(number)) }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { number in
            Text(tr("All local wallets will be permanently erased after this many incorrect unlock attempts.") + " \(number)")
        }
    }

    @ViewBuilder private func lockOptions(_ config: Vault.Configuration) -> some View {
        Panel("App lock") {
            pinRow(.app, enabled: config.hasPIN)
            Toggle(tr("Randomize PIN pad"), isOn: Binding(
                get: { config.randomizePINPad }, set: { change(.randomizePINPad($0)) }
            ))
            .accessibilityIdentifier("security.randomPIN")
            .accessibilityHint(tr("Shuffle keypad digits on unlock"))
            Toggle(tr("Biometrics"), isOn: Binding(get: { config.biometrics }, set: { value in
                if !value && !config.hasPIN && config.hasDuress {
                    model.message = tr("Set an app PIN or remove the duress PIN before disabling biometrics.")
                } else if !value { change(.biometrics(false)) }
                else if !config.hasPIN { pendingBiometrics = true }
                else { checkBiometrics { change(.biometrics(true)) } }
            }))
            if config.biometrics && !config.hasPIN {
                Hint("Add a PIN for recovery if your biometric enrollment changes.", color: Ibis.amber)
            }
            if config.hasPIN || config.biometrics || config.cloak {
                LabeledPicker("Lock timing", selection: Binding(
                    get: { config.lockSeconds }, set: { change(.timing($0)) }
                )) {
                    Text(tr("Disabled")).tag(-1)
                    Text(tr("When minimized")).tag(0)
                    Text(tr("On device lock")).tag(-2)
                    Text(tr("After 1 minute")).tag(60)
                    Text(tr("After 5 minutes")).tag(300)
                }
            }
        }
    }

    private var spending: some View {
        Panel("Spending") {
            pinRow(.spend, enabled: model.preferences.spendPin != nil)
            Toggle(tr("Confirm spending with biometrics"), isOn: Binding(
                get: { model.preferences.biometricSpend },
                set: { enabled in
                    model.authorize(spend: true) {
                        if enabled { checkBiometrics { updateSpend(biometric: true) } }
                        else { updateSpend() }
                    }
                }
            ))
            if model.preferences.spendPin != nil {
                Hint("Enabling biometrics replaces the spend PIN.")
            }
        }
    }

    @ViewBuilder private func contingencies(_ config: Vault.Configuration) -> some View {
        Panel("Emergency access") {
            pinRow(.duress, enabled: config.hasDuress)
            if config.biometricsOnClear {
                Hint("To trigger biometric unlock, press 'C' on the lock screen PIN pad")
            }
            if config.hasPIN {
                pinRow(.wipe, enabled: config.hasWipe)
                LabeledPicker("Auto-wipe", selection: Binding(get: { config.autoWipe }, set: {
                    if $0 == 0 { change(.threshold(0)) } else { requestedThreshold = $0 }
                })) {
                    Text(tr("Disabled")).tag(0)
                    Text(tr("1 attempt")).tag(1)
                    Text(tr("3 attempts")).tag(3)
                    Text(tr("5 attempts")).tag(5)
                    Text(tr("10 attempts")).tag(10)
                }
                Hint("Auto-wipe counts incorrect PINs entered on the lock screen.", color: config.autoWipe > 0 ? Ibis.red : nil)
            }
        }
    }

    @ViewBuilder private func pinRow(_ kind: PINKind, enabled: Bool) -> some View {
        HStack {
            Button {
                if kind == .duress && model.current == nil {
                    model.report(WalletError.walletRequired)
                    return
                }
                model.authorize(spend: kind == .spend) { editing = kind }
            } label: {
                MenuRow(title: kind.rawValue, icon: enabled ? "lock.fill" : "lock.open",
                        detail: enabled ? "Enabled" : "Disabled", trailing: !enabled)
            }
            .accessibilityIdentifier("security.\(kind.rawValue)")
            .disabled(kind == .duress && enabled)
            if enabled {
                Button(tr("Remove"), role: .destructive) {
                    switch kind {
                    case .app:
                        if let config = model.configuration, !config.canRemoveAppPIN {
                            model.message = tr("Disable the duress PIN, wipe PIN and auto-wipe first.")
                        } else { removePIN = true }
                    case .spend: model.authorize(spend: true) { updateSpend() }
                    case .duress: removeDecoy = true
                    case .wipe: change(.wipe(nil))
                    case .cloak: change(.cloak(nil))
                    }
                }
                .font(Ibis.font(14))
                .accessibilityIdentifier("security.remove.\(kind.rawValue)")
            }
        }
    }

    private func checkBiometrics(_ perform: @escaping () -> Void) {
        let session = model.session?.id
        Task {
            let context = LAContext()
            let success = try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                             localizedReason: tr("Enable biometrics"))
            guard model.session?.id == session else { return }
            if success == true { perform() } else { model.report(WalletError.declined) }
        }
    }

    private func updateSpend(pin: String? = nil, biometric: Bool = false) {
        working = true
        Task {
            defer { working = false }
            do {
                var next = model.profile
                next.preferences.spendPin = try pin.map(PINEnvelope.verifier)
                next.preferences.biometricSpend = biometric
                try await model.commit(next)
            } catch { model.report(error) }
        }
    }

    private func change(_ operation: Vault.Change) {
        model.authorize { applyVerified(operation) }
    }

    private func applyVerified(_ operation: Vault.Change) {
        working = true
        Task {
            defer { working = false }
            do { try await model.applySecurity(operation) } catch { model.report(error) }
        }
    }
}
#endif
