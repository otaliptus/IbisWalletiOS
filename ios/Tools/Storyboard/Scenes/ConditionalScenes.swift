#if DEBUG && targetEnvironment(simulator)
import SwiftUI
@testable import IbisKit

/// These records model interrupted operations without constructing spendable
/// transactions. Nothing in this target can submit an action from a preview.
extension ScreenBook {
    func paymentScreens(_ document: TransactionFile) async throws {
        let review = try TransactionReview.decode(document.bytes, wallet: model.bitcoin?.wallet)
        guard let output = review.outputs.first(where: { !$0.mine }) else { throw WalletError.invalidTransaction }
        let request = PaymentRequest(
            rail: .bitcoin, destination: output.destination, amount: output.amount,
            payjoin: "https://directory.example/preview", disableOutputSubstitution: true
        )
        model.status = .online
        try await detail("payjoin-send", PayjoinSendReview(review: review, request: request, label: "Example"))
        let card = try record(PayjoinSession.self, [
            "id": UUID().uuidString, "sender": true, "uri": request.uri,
            "relay": "https://relay.example", "tor": true,
            "expires": Date().timeIntervalSinceReferenceDate + 1800,
            "created": Date().timeIntervalSinceReferenceDate, "receiver": "", "required": false,
            "phase": "awaitingProposal", "events": "", "amount": output.amount,
            "reserved": review.inputs, "broadcastingFallback": false, "dismissed": false
        ])
        try await detail("payjoin-wait", Page("Payjoin") { PayjoinSessionCard(session: card) })
        model.status = .offline
        let requestPIN = WalletModel.Challenge(title: "Spend PIN", verify: { _ in false }, accept: {})
        try await show("challenge", home(.balance).sheet(isPresented: .constant(true)) {
            ChallengeView(request: requestPIN)
        })
    }

    func sparkRecoveryScreens() async throws {
        let id = String(repeating: "9b", count: 32)
        let retry = PendingSparkDeposit(txid: id, raw: Data(), inputs: [], amount: 125_000, fee: 210,
                                        address: watchAddress, personal: true, label: "Example")
        model.updateWallet { $0.pendingSparkDeposit = retry }
        try await detail("spark-retry", SparkTransferView())
        let plan = try record(SparkExitPlan.self, [
            "id": UUID().uuidString, "status": "Checked", "destination": watchAddress,
            "amount": 125_000, "fee": 210, "rate": 2, "cooperativeFee": 0, "cpfpFee": 0,
            "fanoutFee": 0, "refundFee": 0, "sweepFee": 210, "funding": [], "leaves": [],
            "transactions": [["id": id, "kind": "Sweep", "hex": "", "parents": [], "status": "Ready"]],
            "failed": []
        ])
        model.updateWallet { $0.pendingSparkDeposit = nil; $0.sparkExit = plan }
        try await detail("spark-plan", SparkRecoveryView())
        model.updateWallet { $0.sparkExit = nil }
    }

    func registeredDeposit() async throws {
        let registration = try record(ArkBoardRegistration.self, [
            "txid": String(repeating: "bd", count: 32), "raw": "", "amount": 125_000,
            "fundingAddress": watchAddress, "expiry": 880_250
        ])
        model.updateWallet { $0.arkBoardTransaction = registration }
        try await detail("ark-registered", ArkBoardView())
        model.updateWallet { $0.arkBoardTransaction = nil }
    }

    private func record<T: Decodable>(_ type: T.Type, _ fields: [String: Any]) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: fields))
    }
}
#endif
