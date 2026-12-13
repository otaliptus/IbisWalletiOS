#if os(iOS)
import LocalAuthentication
import SwiftUI

public struct IbisRootView: View {
    @StateObject private var model = WalletModel()
    @StateObject private var privacy = PrivacyScreen()
    @Environment(\.scenePhase) private var scene

    public init() {}

    public var body: some View {
        ZStack {
            Ibis.background.ignoresSafeArea()
            switch model.phase {
            case .starting: ProgressView().tint(Ibis.amber)
            case .failure:
                VStack(spacing: 20) {
                    Hint(WalletError.storage.rawValue)
                    Button(tr("Retry")) { Task { await model.start() } }
                }
            case .calculator: CalculatorView()
            case .locked: UnlockView()
            case .wallet:
                if model.profile.welcomed {
                    WalletHome()
                } else { WelcomeView() }
            }
        }
        .disabled(model.committing)
        .sheet(item: $model.challenge) { request in ChallengeView(request: request) }
        .sheet(item: $model.certificateReview) { request in ElectrumTrustView(request: request) }
        .sheet(item: $model.incomingTransaction) { preview in IncomingTransactionView(preview: preview) }
        .sheet(item: $model.incomingPayment) { preview in IncomingPaymentView(preview: preview) }
        .alert(tr("Ibis Wallet"), isPresented: Binding(get: { model.message != nil }, set: {
            if !$0 { model.message = nil }
        })) {
            Button(tr("OK"), role: .cancel) { model.message = nil }
        } message: { Text(model.message ?? "") }
        .environmentObject(model)
        .environment(\.locale, model.preferences.locale)
        .foregroundStyle(Ibis.primary)
        .tint(Ibis.amber)
        .font(Ibis.font(16))
        .preferredColorScheme(.dark)
        .task { if model.phase == .starting { await model.start() } }
        .task(id: model.payjoinDeadline) { await model.waitForPayjoinDeadline() }
        .task(id: model.automaticUpdates && scene == .active) {
            if model.automaticUpdates && scene == .active { await model.checkVersion(automatic: true) }
        }
        .onChange(of: scene) { _, value in
            privacy.update(active: value == .active)
            model.sceneChanged(value)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            privacy.update(active: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            privacy.update(active: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            if model.configuration?.lockSeconds == -2 { model.lock() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            model.protectedDataAvailable()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            if model.configuration?.clipboardMode.clearsOnClose == true { IbisClipboard.clear() }
        }
        .onOpenURL { model.route($0) }
    }
}

struct WelcomeView: View {
    @EnvironmentObject private var model: WalletModel
    private let intro = "Ibis is a self-custodial wallet built for power users, with privacy and customization at its core. All network services are disabled by default. Open the options menu and configure Ibis to your liking."

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    Image("ibis_flying", bundle: .main)
                        .resizable().scaledToFit().frame(height: 126)
                        .accessibilityLabel("Ibis Wallet")
                    Text(tr("Welcome to Ibis Wallet"))
                        .font(Ibis.font(24, .bold)).foregroundStyle(Ibis.amber)
                        .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    Text(tr(intro)).font(Ibis.font(15)).lineSpacing(3)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    Panel {
                        AppearanceOptions()
                        Divider()
                        Toggle(tr("Check GitHub for app updates"), isOn: model.preference(\.checkUpdates))
                            .font(Ibis.font(14)).tint(Ibis.orange)
                    }
                    Button(tr("Continue")) { Task { await model.finishWelcome() } }
                        .buttonStyle(ActionStyle()).accessibilityIdentifier("welcome.continue")
                }
                .padding(22)
                .frame(maxWidth: 510)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }
}

struct AppearanceOptions: View {
    @EnvironmentObject private var model: WalletModel
    var body: some View {
        Group {
            LabeledPicker("Language", selection: model.preference(\.language)) {
                ForEach(WalletLanguage.allCases, id: \.self) { language in
                    Text(verbatim: language.name).tag(language.rawValue)
                }
            }
            LabeledPicker("Theme", selection: model.preference(\.theme)) {
                Text(tr("Dark")).tag(Theme.dark)
                Text("AMOLED").tag(Theme.amoled)
            }
            LabeledPicker("Date format", selection: model.preference(\.dateStyle)) {
                ForEach(DateStyle.allCases, id: \.self) { style in
                    Text(verbatim: model.preferences.dateExample(style)).tag(style)
                }
            }
            LabeledPicker("Typeface", selection: model.preference(\.typeface)) {
                Text(tr("System")).tag(Typeface.system)
                Text("Atkinson Hyperlegible").tag(Typeface.atkinson)
                Text("Open Runde").tag(Typeface.openRunde)
            }
        }.pickerStyle(.menu).font(Ibis.font(15))
    }
}

struct UnlockView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var entered = ""
    @State private var failed = false
    @State private var checking = false

    private var usesPad: Bool {
        guard let config = model.configuration, config.acceptsUnlockPIN else { return false }
        return config.randomizePINPad || config.biometricsOnClear
    }

    var body: some View {
        Group {
            if usesPad {
                ScrollView { controls.frame(maxWidth: .infinity) }
                    .defaultScrollAnchor(.center, for: .alignment)
                    .scrollBounceBehavior(.basedOnSize)
            } else {
                controls
            }
        }
        .disabled(checking)
        .task { if model.configuration?.promptsForBiometrics == true { open(true) } }
    }

    private var controls: some View {
        VStack(spacing: usesPad ? 12 : 20) {
            Spacer()
            Image("ibis", bundle: .main).resizable().scaledToFit().frame(height: usesPad ? 60 : 110)
            Text("Ibis Wallet").font(Ibis.font(24, .bold))
            if let config = model.configuration, config.acceptsUnlockPIN {
                if usesPad {
                    PINPad(title: "Enter PIN", value: $entered, shuffled: config.randomizePINPad,
                           onClear: config.biometricsOnClear ? { open(true) } : nil)
                } else { Field("Enter PIN", $entered, secret: true, keyboard: .numberPad) }
                if failed { Hint("Incorrect PIN", color: Ibis.red) }
                Button(tr("Unlock")) { open(false) }.buttonStyle(ActionStyle()).disabled(entered.isEmpty)
            }
            if model.configuration?.promptsForBiometrics == true {
                Button { open(true) } label: { Label(tr("Biometrics"), systemImage: "faceid") }
            }
            if checking { ProgressView() }
            Spacer()
        }
        .frame(maxWidth: 360)
        .padding(24)
    }

    private func open(_ biometric: Bool) {
        guard !checking else { return }
        checking = true
        failed = false
        Task {
            defer { checking = false; entered = "" }
            do {
                let result = try await (biometric ? model.vault.openBiometric(reason: tr("Unlock wallet"))
                                        : model.vault.openPIN(entered))
                guard model.foreground, model.phase == .locked else {
                    await model.vault.lock()
                    return
                }
                try model.enter(result)
            } catch is Vault.Erased {
                await model.afterErase()
            } catch { failed = !biometric }
        }
    }
}

struct ChallengeView: View {
    let request: WalletModel.Challenge
    @EnvironmentObject private var model: WalletModel
    @State private var value = ""
    @State private var failed = false
    @State private var checking = false
    private var shuffled: Bool { model.configuration?.randomizePINPad == true }

    var body: some View {
        Group {
            if shuffled {
                ScrollView { controls.frame(maxWidth: .infinity) }
                    .defaultScrollAnchor(.center, for: .alignment)
                    .scrollBounceBehavior(.basedOnSize)
            } else {
                controls
            }
        }
        .presentationDetents(shuffled ? [.large] : [.height(280)])
        .presentationBackground(Ibis.surface)
    }

    private var controls: some View {
        VStack(spacing: 16) {
            if shuffled { PINPad(title: request.title, value: $value, shuffled: true).disabled(checking) }
            else { Field(request.title, $value, secret: true, keyboard: .numberPad) }
            if failed { Hint("Incorrect PIN", color: Ibis.red) }
            Button(tr("Confirm")) {
                checking = true
                Task {
                    defer { checking = false; value = "" }
                    let ok = try? await request.verify(value)
                    guard model.challenge?.id == request.id else { return }
                    if ok == true { model.challenge = nil; request.accept() }
                    else { failed = true }
                }
            }.buttonStyle(ActionStyle()).disabled(checking || value.isEmpty)
            Button(tr("Cancel")) { model.challenge = nil }
        }
        .padding(24)
    }
}
#endif
