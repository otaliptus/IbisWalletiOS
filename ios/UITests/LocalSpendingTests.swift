import XCTest
@testable import IbisKit

#if targetEnvironment(simulator)
extension WalletUITests {
    @MainActor
    func testShowAllRevealsEveryRemainingUsedAddress() throws {
        let words = String(repeating: "abandon ", count: 11) + "about"
        let wallet = try BitcoinWallet(source: .fromWords(RecoveryPhrase(words), type: .segwit))
        let first = try wallet.receive(index: 0).address
        let rest = try (1...24).map { try wallet.receive(index: UInt32($0)).address }
        let chain = try ElectrumChain(address: first, additionalAddresses: rest)
        let fixture = try ElectrumFixture(chain: chain)
        defer { fixture.close() }
        let app = try connect(to: fixture)
        let addresses = app.buttons["wallet.addresses"]
        revealAboveTabs(addresses, in: app)
        addresses.tap()
        app.pressVisible(app.segmentedControls.buttons["Used"].firstMatch)
        XCTAssertTrue(app.buttons["address.receive.24"].waitForExistence(timeout: 8))

        let expand = app.buttons["addresses.expand"]
        for _ in 0..<6 where !expand.isHittable { app.swipeUp() }
        XCTAssertTrue(expand.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(expand.label, "Show all (5)")
        capture(app, "Show remaining used addresses")
        expand.tap()
        XCTAssertTrue(expand.waitForNonExistence(timeout: 5))
        let oldest = app.buttons["address.receive.0"]
        for _ in 0..<3 where !oldest.isHittable { app.swipeUp() }
        XCTAssertTrue(oldest.wait(for: \.isHittable, toEqual: true, timeout: 5))
        oldest.tap()
        XCTAssertTrue(app.staticTexts[first].waitForExistence(timeout: 5))
    }

    @MainActor
    func testAddressSearchFindsAnIndexOutsideTheFirstPage() {
        let app = importWallet()
        let addresses = app.buttons["wallet.addresses"]
        revealAboveTabs(addresses, in: app)
        addresses.tap()
        let search = app.textFields["Search"].firstMatch
        app.pressVisible(search)
        search.typeText("#72")
        let match = app.buttons["address.receive.72"]
        XCTAssertTrue(match.waitForExistence(timeout: 8))
        app.navigationBars.firstMatch.tap()
        XCTAssertFalse(app.buttons["address.receive.0"].exists)
        XCTAssertFalse(app.buttons["addresses.expand"].exists)
        capture(app, "Search later address")
        app.pressVisible(app.segmentedControls.buttons["Change"].firstMatch)
        XCTAssertTrue(app.buttons["address.change.0"].waitForExistence(timeout: 6))
        XCTAssertFalse(match.exists)
    }

    @MainActor
    func testGenerationBackupResetsAfterRegeneration() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        finishWelcome(app)
        app.pressVisible(app.buttons["wallet.generate"])
        let name = app.textFields["Wallet name"].firstMatch
        app.pressVisible(name)
        name.typeText("Offline backup\n")
        app.navigationBars.firstMatch.tap()
        let generate = app.buttons["Generate"].firstMatch
        app.pressVisible(app.buttons["Advanced"].firstMatch)
        let birthday = app.textFields["Birthday height"].firstMatch
        // XCTest can report a partially visible field as hittable even when
        // its centre is below the bottom of the smaller iPhone's screen.
        if birthday.frame.maxY > app.frame.maxY { app.swipeUp() }
        app.pressVisible(birthday)
        birthday.typeText("0")
        XCTAssertTrue(generate.wait(for: \.isEnabled, toEqual: false, timeout: 5))
        XCTAssertTrue(app.staticTexts["Enter a height above zero and at or below the chain tip."].exists)
        birthday.typeText(XCUIKeyboardKey.delete.rawValue + "1")
        app.navigationBars.firstMatch.tap()
        XCTAssertTrue(generate.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        app.pressVisible(generate)
        let qr = app.buttons["generate.seedQR"]
        app.pressVisible(qr)
        XCTAssertTrue(app.buttons["qr.expand"].waitForExistence(timeout: 6))
        app.buttons["Close"].firstMatch.tap()
        let verified = app.switches["I have backed up my recovery phrase"].firstMatch
        app.flipReviewSwitch(verified)
        let create = app.buttons["Create Wallet"].firstMatch
        XCTAssertTrue(create.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        app.pressVisible(app.buttons["generate.regenerate"])
        XCTAssertTrue(create.wait(for: \.isEnabled, toEqual: false, timeout: 5))
        XCTAssertTrue(app.buttons["generate.copy"].exists)
    }

    @MainActor
    func testDonationOpensOnlyAnEditablePaymentRequest() {
        let app = importWallet()
        openDrawerItem("About", in: app)
        app.pressVisible(app.buttons["about.donate"])
        XCTAssertTrue(app.buttons["donate.copy"].waitForExistence(timeout: 8))
        capture(app, "Donation address")
        app.pressVisible(app.buttons["qr.expand"])
        app.pressVisible(app.buttons["qr.close"])
        app.pressVisible(app.buttons["donate.continue"])
        let route = app.buttons["incoming.Bitcoin"]
        XCTAssertTrue(route.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts[PaymentRequest.donation.destination].firstMatch.exists)
        app.pressVisible(route)
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["review.broadcast"].exists)
    }

    @MainActor
    func testPasteSignedRawTransactionIntoOpenReview() throws {
        let app = importWallet()
        let words = Array(repeating: "abandon", count: 11).joined(separator: " ") + " about"
        let seed = try RecoveryPhrase(words)
        let coordinator = try BitcoinWallet(source: .fromWords(seed, type: .segwit))
        let address = try coordinator.receive(index: 0).address
        coordinator.recordBroadcast(try ElectrumChain(address: address).funding)
        let destination = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        let proposal = try coordinator.prepare([Recipient(address: destination, amount: 25_000)], rate: 3,
                                               selected: [], frozen: [], policy: CoinPolicy())
        let signed = try coordinator.sign(proposal)
        app.buttons["tab.send"].tap()
        let open = app.buttons["send.signPSBT"]
        revealAboveTabs(open, in: app)
        open.tap()
        let field = app.textFields["PSBT"].firstMatch
        app.pressVisible(field)
        field.typeText(try XCTUnwrap(proposal.psbt))
        app.buttons["transaction.done"].tap()
        app.pressVisible(app.buttons["transaction.inspect"])
        app.pressVisible(app.buttons["review.paste"])
        let returned = app.textFields["Paste signed PSBT base64 or raw transaction hex"].firstMatch
        let combine = app.buttons["review.combine"]
        XCTAssertTrue(combine.waitForExistence(timeout: 8))
        XCTAssertFalse(combine.isEnabled)
        if combine.frame.maxY > app.frame.height - 70 { app.swipeUp() }
        capture(app, "Paste signed transaction")
        app.pressVisible(returned)
        returned.typeText(try XCTUnwrap(signed.raw).hex)
        app.buttons["transaction.done"].tap()
        app.pressVisible(combine)
        XCTAssertTrue(app.staticTexts["Raw transaction"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["review.broadcast"].exists)
        XCTAssertFalse(app.buttons["review.paste"].exists)
    }

    @MainActor
    func testOfflineSigningRequiresReviewAndDoesNotBroadcast() throws {
        let app = importWallet()
        let words = Array(repeating: "abandon", count: 11).joined(separator: " ") + " about"
        let seed = try RecoveryPhrase(words)
        let coordinator = try BitcoinWallet(source: .fromWords(seed, type: .segwit))
        let first = try coordinator.receive(index: 0).address
        coordinator.recordBroadcast(try ElectrumChain(address: first).funding)
        let target = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        let proposal = try coordinator.prepare([Recipient(address: target, amount: 25_000)], rate: 3,
                                               selected: [], frozen: [], policy: CoinPolicy())
        let psbt = try XCTUnwrap(proposal.psbt)

        app.buttons["tab.send"].tap()
        let open = app.buttons["send.signPSBT"]
        revealAboveTabs(open, in: app)
        open.tap()
        let field = app.textFields["PSBT"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(psbt)
        app.buttons["transaction.done"].tap()
        app.buttons["transaction.inspect"].tap()
        XCTAssertTrue(app.staticTexts[target].firstMatch.waitForExistence(timeout: 8))
        capture(app, "Offline signer outputs")
        let sign = app.buttons["review.sign"].firstMatch
        let reviewed = app.switches["signer.reviewed"].firstMatch
        XCTAssertTrue(reviewed.waitForExistence(timeout: 8))
        XCTAssertFalse(sign.isEnabled)
        app.flipReviewSwitch(reviewed)
        XCTAssertTrue(sign.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        if !sign.isHittable { app.swipeUp() }
        sign.tap()
        XCTAssertTrue(app.staticTexts["Raw transaction"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Export PSBT"].firstMatch.exists)
        XCTAssertFalse(app.buttons["review.broadcast"].exists)
        XCTAssertFalse(app.buttons["Connect"].exists)
        capture(app, "Signed for export")
    }

    /// Only the simulator and this in-memory chain exchange transactions.
    @MainActor
    private func connect(to fixture: ElectrumFixture) throws -> XCUIApplication {
        let ready = expectation(description: "Loopback server is ready")
        fixture.start { ready.fulfill() }
        wait(for: [ready], timeout: 5)
        let port = try XCTUnwrap(fixture.port)
        let app = importWallet()

        app.buttons["drawer.open"].tap()
        app.pressVisible(app.buttons["drawer.Server Settings"])
        app.pressVisible(app.buttons["Add server"])
        let host = app.textFields["Host"].firstMatch
        app.pressVisible(host)
        host.typeText("tcp://127.0.0.1:\(port)")
        app.navigationBars["Electrum"].tap()
        app.pressVisible(app.buttons["server.test"])
        XCTAssertTrue(app.staticTexts["Ibis fixture"].waitForExistence(timeout: 10))
        XCTAssertEqual(fixture.receivedMethods, ["server.version", "blockchain.headers.subscribe"])
        app.pressVisible(app.buttons["Save"].firstMatch)
        app.pressVisible(app.buttons["server.connect.127.0.0.1.\(port)"])
        XCTAssertTrue(app.buttons["Full sync"].waitForExistence(timeout: 15))
        app.navigationBars["Server Settings"].buttons.firstMatch.tap()

        return app
    }

    @MainActor
    func testManualBroadcastRequiresReviewAndConfirmation() throws {
        let words = String(repeating: "abandon ", count: 11) + "about"
        let engine = try BitcoinWallet(source: .fromWords(RecoveryPhrase(words), type: .segwit))
        let chain = try ElectrumChain(address: engine.receive(index: 0).address)
        engine.recordBroadcast(chain.funding)
        let fixture = try ElectrumFixture(chain: chain)
        defer { fixture.close() }
        let app = try connect(to: fixture)
        let target = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        let plan = try engine.prepare([Recipient(address: target, amount: 25_000)], rate: 3,
                                      selected: [], frozen: [], policy: CoinPolicy())
        let signed = try engine.sign(plan)
        app.pressVisible(app.buttons["drawer.open"])
        app.pressVisible(app.buttons["drawer.tools"])
        app.pressVisible(app.buttons["tools.Broadcast Transaction"])
        let input = app.textFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        capture(app, "Broadcast transaction")
        app.pressVisible(input)
        input.typeText(try XCTUnwrap(signed.psbt))
        app.buttons["transaction.done"].tap()
        app.pressVisible(app.buttons["transaction.inspect"])
        let button = app.buttons["review.broadcast"].firstMatch
        let reviewed = app.switches["broadcast.reviewed"].firstMatch
        XCTAssertTrue(reviewed.waitForExistence(timeout: 8))
        XCTAssertFalse(button.isEnabled)
        app.flipReviewSwitch(reviewed)
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        app.pressVisible(button)
        let sheet = app.sheets["Broadcast transaction?"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        capture(app, "Broadcast confirmation")
        let cancel = sheet.buttons["Cancel"].firstMatch
        if cancel.exists {
            cancel.tap()
        } else {
            // Popover presentations expose the background as the dismissal control.
            let background = app.otherElements["PopoverDismissRegion"].firstMatch
            XCTAssertTrue(background.exists)
            background.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.65)).tap()
        }
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertFalse(fixture.receivedMethods.contains("blockchain.transaction.broadcast"))
        app.pressVisible(button)
        app.pressVisible(sheet.buttons["Broadcast"].firstMatch)
        XCTAssertTrue(app.staticTexts["Payment sent"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(fixture.receivedMethods.filter { $0 == "blockchain.transaction.broadcast" }.count, 1)
    }

    /// Exercise the shipping UI against a synthetic chain owned by the test
    /// runner. The app receives the listener address through Server Settings.
    @MainActor
    func testCoinControlAndLocalPayment() throws {
        continueAfterFailure = false
        let first = "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"
        let chain = try ElectrumChain(address: first)
        let fixture = try ElectrumFixture(chain: chain)
        defer { fixture.close() }
        let app = try connect(to: fixture)
        let balance = app.buttons["balance.total"]
        XCTAssertTrue(balance.waitForExistence(timeout: 8))
        XCTAssertEqual(balance.label, "0.001 BTC")
        capture(app, "Local payment received")
        app.pressVisible(app.buttons["wallet.coins"])
        app.pressVisible(app.buttons["Freeze"].firstMatch)
        XCTAssertFalse(app.buttons["Select all"].isEnabled)
        app.pressVisible(app.buttons["Unfreeze"].firstMatch)
        app.pressVisible(app.buttons["Select all"])
        let selected = app.staticTexts["coin.total.BTC"].firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertEqual(selected.label, "0.001 BTC")
        XCTAssertTrue(app.buttons["Clear selection"].isEnabled)
        capture(app, "Local output selected")
        app.pressVisible(app.buttons["Send"].firstMatch)

        let address = app.textFields["Bitcoin address"].firstMatch
        let target = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        app.pressVisible(address)
        address.typeText(target)
        let amount = app.textFields["Amount (BTC)"].firstMatch
        app.pressVisible(amount)
        amount.typeText("0.00025")
        app.pressVisible(app.buttons["tab.balance"])
        app.pressVisible(app.buttons["tab.send"])
        XCTAssertEqual(address.value as? String, target)
        XCTAssertEqual(amount.value as? String, "0.00025")
        let review = app.buttons["Review"].firstMatch
        let tabs = app.buttons["tab.balance"]
        // A button behind a safe-area inset can still report isHittable.
        // Scroll the entire payment control above the fixed tab bar.
        XCTAssertTrue(review.waitForExistence(timeout: 6))
        if review.frame.maxY > tabs.frame.minY { app.swipeUp() }
        XCTAssertLessThanOrEqual(review.frame.midY, tabs.frame.minY)
        app.pressVisible(review)
        XCTAssertTrue(app.staticTexts[target].firstMatch.waitForExistence(timeout: 6))
        capture(app, "Local payment review")
        let parents = app.switches["psbt.parents"].firstMatch
        XCTAssertEqual(parents.value as? String, "1")
        app.pressVisible(app.buttons["QR"].firstMatch)
        app.pressVisible(app.buttons["qr.expand"].firstMatch)
        let playback = app.buttons["qr.playback"].firstMatch
        XCTAssertTrue(playback.waitForExistence(timeout: 5))
        app.pressVisible(app.buttons["Next frame"].firstMatch)
        XCTAssertEqual(playback.label, "Resume animation")
        let current = playback.value as? String
        app.pressVisible(app.buttons["Previous frame"].firstMatch)
        XCTAssertNotEqual(playback.value as? String, current)
        app.pressVisible(playback)
        XCTAssertEqual(playback.label, "Pause animation")
        capture(app, "Animated PSBT")
        app.pressVisible(app.buttons["qr.close"])
        app.pressVisible(app.buttons["QR"].firstMatch)
        XCTAssertTrue(app.buttons["qr.expand"].firstMatch.waitForNonExistence(timeout: 5))

        // Compare the actual PSBT export before and after the switch. The
        // full payload is too long to use as an XCUIElement identifier.
        let base64 = app.buttons["Base64"].firstMatch
        app.pressVisible(base64)
        let header = TransactionReview.psbtMagic.base64EncodedString().dropLast() // Remove padding.
        let encoded = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", String(header))).firstMatch
        XCTAssertTrue(encoded.waitForExistence(timeout: 5))
        let full = try XCTUnwrap(Data(base64Encoded: encoded.label))
        let compact = try PSBTEncoding.compactExport(full, inputs: 1, outputs: 2)
        XCTAssertLessThan(compact.count, full.count)
        app.flipReviewSwitch(parents)
        XCTAssertTrue(encoded.wait(for: \.label, toEqual: compact.base64EncodedString(), timeout: 6))
        app.pressVisible(base64)
        app.pressVisible(app.buttons["review.sign"].firstMatch)
        app.pressVisible(app.buttons["review.broadcast"])
        app.pressVisible(app.buttons["Broadcast"].firstMatch)
        XCTAssertTrue(app.staticTexts["Payment sent"].firstMatch.waitForExistence(timeout: 8))
        capture(app, "Local broadcast accepted")
        app.pressVisible(app.buttons["Done"].firstMatch)
        XCTAssertTrue(balance.waitForExistence(timeout: 8))
        XCTAssertTrue(balance.label.hasPrefix("0.00074"), balance.label)
        app.terminate()
        app.launch()
        XCTAssertTrue(balance.waitForExistence(timeout: 15))
        XCTAssertTrue(balance.label.hasPrefix("0.00074"), balance.label)

        app.pressVisible(app.buttons["wallet.addresses"])
        app.pressVisible(app.segmentedControls.buttons["Used"].firstMatch)
        let spent = app.buttons["address.receive.0"]
        XCTAssertTrue(spent.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["address.change.0"].waitForExistence(timeout: 6))
        capture(app, "Spent and change addresses")
        app.pressVisible(spent)
        XCTAssertTrue(app.staticTexts[first].waitForExistence(timeout: 6))
        capture(app, "Bitcoin address details")
        app.pressVisible(app.buttons["Close"].firstMatch)
        app.pressVisible(app.segmentedControls.buttons["Receive"].firstMatch)
        XCTAssertTrue(app.buttons["address.receive.1"].waitForExistence(timeout: 6))
        XCTAssertFalse(spent.exists)
    }
}

@MainActor
private extension XCUIApplication {
    func flipReviewSwitch(_ row: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(row.waitForExistence(timeout: 6), file: file, line: line)
        for _ in 0..<4 where !row.isHittable {
            if row.frame.midY < frame.midY { swipeDown() }
            else { swipeUp() }
        }
        // The row includes both the label and the much narrower UISwitch.
        let control = row.descendants(matching: .switch).firstMatch
        if control.exists {
            XCTAssertTrue(control.isHittable, file: file, line: line)
            control.tap()
        } else {
            XCTAssertTrue(row.isHittable, file: file, line: line)
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
    }

    func pressVisible(_ button: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(button.waitForExistence(timeout: 8), file: file, line: line)
        for _ in 0..<4 where !button.isHittable {
            if button.frame.midY < frame.midY { swipeDown() }
            else { swipeUp() }
        }
        XCTAssertTrue(button.isHittable, file: file, line: line)
        button.tap()
    }
}
#endif
