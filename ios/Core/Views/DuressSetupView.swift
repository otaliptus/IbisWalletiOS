#if os(iOS)
import SwiftUI

struct DuressSetupView: View {
    private enum Step {
        case choose, generate, restore
        indirect case pin(DuressWallet)
    }

    let detail: String
    @EnvironmentObject private var model: WalletModel
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.choose
    @State private var saving = false

    var body: some View {
        Group {
            switch step {
            case .choose:
                Page("Duress Wallet") {
                    Panel {
                        Hint(detail)
                        if model.configuration?.biometrics == true {
                            Hint("To trigger biometric unlock, press 'C' on the lock screen PIN pad")
                        }
                        Button(tr("Generate Wallet")) { step = .generate }
                            .buttonStyle(ActionStyle())
                            .accessibilityIdentifier("duress.generate")
                        Button(tr("Import Wallet")) { step = .restore }
                            .buttonStyle(ActionStyle(filled: false))
                            .accessibilityIdentifier("duress.import")
                    }
                }
            case .generate:
                GenerateView(prepare: prepare)
            case .restore:
                ImportView(prepare: prepare)
            case .pin(let wallet):
                PINEditor(title: "Duress PIN", detail: detail, dismissOnSubmit: false) { pin in
                    save(wallet, pin: pin)
                }
            }
        }
        .disabled(saving)
        .navigationBarBackButtonHidden(saving)
    }

    private func prepare(_ record: WalletRecord) throws {
        let wallet = DuressWallet(record)
        _ = try wallet.profile(for: model.profile)
        step = .pin(wallet)
    }

    private func save(_ wallet: DuressWallet, pin: String) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.applySecurity(.addDuress(pin: pin, wallet: wallet))
                dismiss()
            } catch { model.report(error) }
        }
    }
}
#endif
