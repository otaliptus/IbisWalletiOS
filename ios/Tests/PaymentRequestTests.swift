import XCTest
@testable import IbisKit

final class PaymentRequestTests: XCTestCase {
    let address = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"

    func testAboutDonationMatchesAndroidAndLeavesAmountOpen() throws {
        let donation = PaymentRequest.donation
        XCTAssertEqual(donation.uri, "bitcoin:bc1qwjvn8qf27g6fesna35828u4wjpeh325rlu05a8")
        XCTAssertNil(donation.amount)
        XCTAssertEqual(try PaymentRequest.parse(donation.uri), donation)
        let words = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let main = WalletRecord(name: "Main", source: try .fromWords(words, type: .segwit))
        let choices = try donation.routes(in: main)
        XCTAssertEqual(choices.first?.request.destination, donation.destination)
        XCTAssertThrowsError(try donation.routes(in: WalletRecord(name: "Watch", source: .address(address))))
    }

    func testExactAmounts() throws {
        for amount: UInt64 in [1, 999, 100_000_000, 131_313_131, AmountUnit.maxMoney] {
            XCTAssertEqual(try AmountUnit.bitcoin.parse(AmountUnit.bitcoin.format(amount)), amount)
        }
        for bad in ["-1", "nan", "0.000000001", "0", "1e-8", "21000000.00000001", "1,23"] {
            XCTAssertThrowsError(try AmountUnit.bitcoin.parse(bad))
        }
    }

    func testBitcoinURIs() throws {
        let request = PaymentRequest(rail: .bitcoin, destination: address, amount: 12, label: "Lunch & tea + кофе",
                                     message: "2/2", lightning: "lnbc1", payjoin: "https://example.org/a#key")
        XCTAssertEqual(try PaymentRequest.parse(request.uri), request)
        XCTAssertThrowsError(try PaymentRequest.parse("bitcoin:\(address)?amount=3&amount=4"))
        XCTAssertThrowsError(try PaymentRequest.parse("bitcoin:\(address)?req-unknown=y"))
        XCTAssertThrowsError(try PaymentRequest.parse("bitcoin:\(address.dropLast())"))
    }

    func testAndroidLayerRequestsKeepAmountsAndLabels() throws {
        for (text, rail) in [
            ("ark1qtestaddressonly?amount=0.00010000&label=Coffee", PaymentRail.ark),
            ("spark:spark1qqexamplepaymentrequest?amount=0.0001&label=Coffee", .spark),
        ] {
            let request = try PaymentRequest.parse(text)
            XCTAssertEqual(request.rail, rail)
            XCTAssertEqual(request.amount, 10_000)
            XCTAssertEqual(request.label, "Coffee")
            XCTAssertEqual(try PaymentRequest.parse(request.uri), request)
        }
    }

    func testLiquidRequestUsesAssetPrecisionAndRange() throws {
        let address = "lq1qqf8er278e6nyvuwtgf39e6ewvdcnjupn9a86rzpx655y5lhkt0walu3djf9cklkxd3ryld97hu8h3xepw7sh2rlu7q45dcew5"
        let unknown = String(repeating: "ab", count: 32)
        for id in [LiquidAsset.tether, unknown] {
            let text = "liquidnetwork:\(address)?assetid=\(id.uppercased())&amount=31000000.00000001"
            let request = try PaymentRequest.parse(text)
            XCTAssertEqual(request.assetID, id)
            XCTAssertEqual(request.amount, 3_100_000_000_000_001)
            XCTAssertEqual(try PaymentRequest.parse(request.uri), request)
            let unit = LiquidAsset.unit(id, bitcoinUnit: .sats)
            XCTAssertEqual(unit.format(1), "0.00000001")
            XCTAssertEqual(try unit.parse("31000000.00000001", maximum: LiquidAsset.maximum(id)), request.amount)
        }
        let base = "liquid:\(address)?assetid="
        XCTAssertThrowsError(try PaymentRequest.parse(base + LiquidAsset.bitcoin + "&amount=31000000"))
        XCTAssertThrowsError(try PaymentRequest.parse(base + unknown + "&amount=92233720368.54775808"))
        XCTAssertThrowsError(try PaymentRequest.parse(base + "USDt"))
        XCTAssertThrowsError(try PaymentRequest.parse("bitcoin:\(self.address)?assetid=\(unknown)"))
        for other in ["ert1qwhh2n5qypypm0eufahm2pvj8raj9zq5c27cysu", "tex1q6rz28mcfaxtmd6v789l9rrlrusdprr9p634wu8"] {
            XCTAssertThrowsError(try PaymentRequest.parse("liquid:\(other)?amount=0.1"))
            XCTAssertThrowsError(try PaymentRequest.parse(other))
        }
    }

    func testAddressLabelsRemainLocalUntilSharedAndResetOnRotation() throws {
        for (rail, destination) in [(PaymentRail.bitcoin, address), (.ark, "ark1test"), (.spark, "spark1test")] {
            var form = ReceiveRequest()
            form.setAddressLabel("Coffee + lunch")
            XCTAssertEqual(try form.payload(address: destination, rail: rail, unit: .sats), destination)
            form.amount = "2345"
            var request = try PaymentRequest.parse(form.payload(address: destination, rail: rail, unit: .sats))
            XCTAssertEqual(request.amount, 2345)
            XCTAssertNil(request.label)
            form.embedLabel = true
            request = try PaymentRequest.parse(form.payload(address: destination, rail: rail, unit: .sats))
            XCTAssertEqual(request.label, "Coffee + lunch")
            XCTAssertEqual(request.rail, rail)
            XCTAssertEqual(request.destination, destination)
            let android = destination + "?amount=0.00002345&label=Coffee+%2B+lunch"
            XCTAssertEqual(try PaymentRequest.parse(android), request)

            form.message = "one-time message"
            form.setAddressLabel("Other")
            XCTAssertFalse(form.embedLabel)
            XCTAssertTrue(form.message.isEmpty)
            XCTAssertNil(form.sharedLabel)
            form.validAmount = false
            XCTAssertThrowsError(try form.payload(address: destination, rail: rail, unit: .sats))
            form.clearAmount()
            XCTAssertEqual(try form.payload(address: destination, rail: rail, unit: .sats), destination)
        }
    }

    func testReceiveURIUsesLiquidPrecisionAndRejectsInvalidAmounts() throws {
        let address = "lq1qqf8er278e6nyvuwtgf39e6ewvdcnjupn9a86rzpx655y5lhkt0walu3djf9cklkxd3ryld97hu8h3xepw7sh2rlu7q45dcew5"
        var form = ReceiveRequest()
        XCTAssertEqual(try form.payload(address: address, rail: .liquid, unit: .sats, asset: LiquidAsset.bitcoin), address)
        form.amount = "5,00000001"
        let payload = try form.payload(address: address, rail: .liquid, unit: .bitcoin, asset: LiquidAsset.tether)
        let request = try PaymentRequest.parse(payload)
        XCTAssertEqual(request.amount, 500_000_001)
        XCTAssertEqual(request.assetID, LiquidAsset.tether)
        for bad in ["0", "-1", "5.000000001", "1.1,2"] {
            form.amount = bad
            XCTAssertThrowsError(try form.payload(address: address, rail: .liquid, unit: .bitcoin))
        }
    }

    func testCombinedRequestRouting() throws {
        let invoice = try BoltFixture.invoice()
        let offer = "lno1zcss9mk8y3wkklfvevcrszlmu23kfrxh49px20665dqwmn4p72pksese"
        let base = "bitcoin:\(address)?amount=0.000012&label=Coffee&lightning=\(invoice)"
        let invitation = try PaymentRequest.parse(base + "&offer=" + offer)
        let words = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var wallet = try WalletRecord(name: "Local", source: .fromWords(words, type: .segwit))
        XCTAssertEqual(try invitation.routes(in: wallet).map(\.rail), [.bitcoin])
        wallet.enabled = [.ark, .spark, .liquid]
        let options = try invitation.routes(in: wallet)
        XCTAssertEqual(options.map(\.rail), [.bitcoin, .spark, .ark])
        XCTAssertEqual(options.map(\.request.destination), [address, invoice, offer])
        XCTAssertEqual(options.map(\.request.amount), [1_200, 1_200, 1_200])
        XCTAssertEqual(options.map(\.request.label), ["Coffee", "Coffee", "Coffee"])
        XCTAssertEqual(try PaymentRequest.parse(invitation.uri), invitation)
        XCTAssertFalse(invitation.protocolURI.contains(offer))
        XCTAssertFalse(invitation.protocolURI.contains(invoice))

        let required = try PaymentRequest.parse(base + "&req-pj=https://example.com/pj")
        XCTAssertEqual(try required.routes(in: wallet).map(\.rail), [.bitcoin])
        let conflicting = try PaymentRequest.parse("bitcoin:\(address)?amount=0.001&lightning=\(invoice)")
        XCTAssertThrowsError(try conflicting.routes(in: wallet))
        XCTAssertThrowsError(try PaymentRequest.parse(base + "&lno=" + offer + "&offer=" + offer))
        let onlyOffer = try PaymentRequest.parse("bitcoin:?lno=" + offer + "&amount=0.0001")
        XCTAssertEqual(onlyOffer.amount, 10_000)
        XCTAssertEqual(try onlyOffer.routes(in: wallet).map(\.rail), [.ark])
        var node = WalletRecord(name: "Node", source: .lightning)
        node.node = NodeConfiguration(type: .lnd)
        XCTAssertThrowsError(try onlyOffer.routes(in: node))
        node.node?.type = .cln
        XCTAssertEqual(try onlyOffer.routes(in: node).map(\.rail), [.lightning])
    }

    func testBitcoinWithdrawalRoutesKeepAmountAndRespectSpecialRequests() throws {
        let words = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var wallet = try WalletRecord(name: "Local", source: .fromWords(words, type: .segwit))
        wallet.enabled = [.ark, .spark, .liquid]
        let payment = try PaymentRequest.parse("bitcoin:\(address)?amount=0.0000042&label=Coffee")
        let choices = try payment.routes(in: wallet)
        XCTAssertEqual(choices.map(\.rail), [.bitcoin, .spark, .ark])
        XCTAssertTrue(choices.allSatisfy { $0.request == payment })

        var invitation = payment
        invitation.payjoin = "https://example.com/pj"
        XCTAssertEqual(try invitation.routes(in: wallet).map(\.rail), [.bitcoin])
        let silent = try PaymentRequest.parse(SilentReceiver(phrase: words).address.value.uppercased())
        XCTAssertEqual(try silent.routes(in: wallet).map(\.rail), [.bitcoin])
        wallet.enabled = [.liquid]
        XCTAssertEqual(try payment.routes(in: wallet).map(\.rail), [.bitcoin])
    }

    func testExactDustThresholdAndAndroidBackupLimits() throws {
        for amount: UInt64 in [1, 23, 500, 999, 1000, 10_000] {
            XCTAssertEqual(CoinPolicy.customDustLimit(String(amount)), amount)
        }
        for invalid in ["", "+1", "-1", "1.5", "0", "10001", "1_000", "999999999999999999999"] {
            XCTAssertNil(CoinPolicy.customDustLimit(invalid))
        }
        for (stored, expected) in [(-25, 1), (0, 1), (801, 801), (10001, 10000)] {
            var preferences = Preferences()
            WalletBackup.restoreSettings(["dustMaxSats": Int64(stored)], into: &preferences)
            XCTAssertEqual(preferences.coinPolicy.dustLimit, UInt64(expected))
        }
    }

    func testDustAndManualSelection() throws {
        let policy = CoinPolicy()
        let coin = Coin(txid: "tx", index: 1, value: 330, address: address,
                        script: Data([0, 20]) + Data(repeating: 1, count: 20), isChange: false, confirmed: true)
        XCTAssertFalse(policy.suspectedDust(coin, feeRate: 1))
        XCTAssertTrue(policy.suspectedDust(coin, feeRate: 5))
        XCTAssertEqual(try policy.eligible([coin], frozen: [], selected: [], feeRate: 5), [])
        XCTAssertEqual(try policy.eligible([coin], frozen: [], selected: [coin.id], feeRate: 5), [coin])
        XCTAssertThrowsError(try policy.eligible([coin], frozen: [coin.id], selected: [coin.id], feeRate: 5))
    }
}
