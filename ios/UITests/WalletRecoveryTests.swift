import XCTest

extension WalletUITests {
    @MainActor
    func testSeedCompletionInSecureAndVisibleFields() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        finishWelcome(app)
        XCTAssertTrue(app.buttons["wallet.import"].waitForExistence(timeout: 6))
        app.buttons["wallet.import"].tap()
        let input = app.secureTextFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        input.tap()
        input.typeText("aban")
        let word = app.buttons["seed.suggest.abandon"]
        XCTAssertTrue(word.waitForExistence(timeout: 5))
        word.tap()
        XCTAssertTrue(word.waitForNonExistence(timeout: 5))
        input.typeText("abou")
        let about = app.buttons["seed.suggest.about"]
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        about.tap()
        input.typeText("\n")
        let show = app.switches["Show"].firstMatch
        show.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let visible = app.textFields["Seed phrase"].firstMatch
        XCTAssertTrue(visible.waitForExistence(timeout: 6))
        XCTAssertEqual(visible.value as? String, "abandon about ")
        // A center tap can land inside an earlier word. Aim after the
        // text on the first line to exercise appending another word.
        visible.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.18)).tap()
        visible.typeText("abil")
        let ability = app.buttons["seed.suggest.ability"]
        XCTAssertTrue(ability.waitForExistence(timeout: 5))
        ability.tap()
        XCTAssertEqual(visible.value as? String, "abandon about ability ")
    }

    @MainActor
    func testPaymentLinkReviewAndCancellation() throws {
        let app = importWallet()
        let address = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        let url = try XCTUnwrap(URL(string: "bitcoin:\(address)?amount=0.000012&label=Coffee"))
        // XCUIApplication.open launches a new process. The model-level test
        // covers a link arriving while a draft is already on screen.
        let field = app.textFields["Bitcoin address"].firstMatch
        app.terminate()
        app.open(url)
        let cancel = app.buttons["incoming.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        capture(app, "Opened from a link")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.buttons["tab.send"].waitForExistence(timeout: 6))
        XCTAssertFalse(field.exists)
        app.terminate()
        app.open(url)
        let accept = app.buttons["incoming.Bitcoin"]
        XCTAssertTrue(accept.waitForExistence(timeout: 10))
        if !accept.isHittable { app.swipeUp() }
        accept.tap()
        XCTAssertTrue(accept.waitForNonExistence(timeout: 8))
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        XCTAssertEqual(field.value as? String, address)
        XCTAssertEqual(app.textFields["Amount (BTC)"].firstMatch.value as? String, "0.000012")
        XCTAssertEqual(app.textFields["Label"].firstMatch.value as? String, "Coffee")
    }

    #if targetEnvironment(simulator)
    @MainActor
    func testEncryptedBackupWithFiles() throws {
        // Use the simulator's local Files provider and a fresh vault for the restore.
        let app = importWallet()
        let password = "test-file-321"
        func openBackup() {
            app.buttons["drawer.open"].tap()
            app.buttons["drawer.Backup / Restore"].tap()
            XCTAssertTrue(app.segmentedControls.buttons["Restore"].waitForExistence(timeout: 6))
        }

        openBackup()
        let confirm = app.buttons["backup.confirm"]
        XCTAssertFalse(confirm.isEnabled)
        for index in 0..<2 {
            let input = app.secureTextFields.element(boundBy: index)
            if !input.isHittable { app.swipeUp() }
            input.tap()
            input.typeText(password + "\n")
        }
        if !confirm.isHittable { app.swipeUp() }
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()
        let accept = app.alerts.buttons["Continue"]
        XCTAssertTrue(accept.waitForExistence(timeout: 5))
        let started = Date()
        accept.tap()
        // The system Files sheet uses the simulator's language, independently of Ibis.
        let files = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        let save = files.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "Bewaar"])).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        let local = ["On My iPhone", "On My iPad", "Op mijn iPhone", "Op mijn iPad"]
        XCTAssertTrue(files.staticTexts.matching(NSPredicate(format: "label IN %@", local)).firstMatch.exists)
        // The Files exporter doesn't always expose its file name to accessibility.
        // Match only the backup created during this invocation.
        let stamps = (-1...Int(Date().timeIntervalSince(started) + 1)).map { offset in
            let time = started.addingTimeInterval(Double(offset)).ISO8601Format()
            return "Ibis-Backup-" + time.replacingOccurrences(of: ":", with: "-")
        }
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
        app.terminate()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        finishWelcome(app)
        XCTAssertTrue(app.buttons["wallet.import"].waitForExistence(timeout: 6))
        openBackup()
        app.segmentedControls.buttons["Restore"].tap()
        app.buttons["Choose file"].tap()

        let match = NSCompoundPredicate(orPredicateWithSubpredicates: stamps.map {
            NSPredicate(format: "label BEGINSWITH %@", $0)
        })
        let exported = app.descendants(matching: .any).matching(match).firstMatch
        XCTAssertTrue(exported.waitForExistence(timeout: 10))
        exported.tap()
        let input = app.secureTextFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText(password + "\n")
        app.buttons["Preview"].tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        XCTAssertEqual(app.switches["Test wallet"].firstMatch.value as? String, "1")
        for name in ["App settings", "Server settings"] {
            let item = app.switches[name].firstMatch
            XCTAssertEqual(item.value as? String, "1")
            if !item.isHittable { app.swipeUp() }
            item.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            XCTAssertEqual(item.value as? String, "0")
        }
        if !confirm.isHittable { app.swipeUp() }
        capture(app, "Selective restore")
        confirm.tap()
        XCTAssertTrue(accept.waitForExistence(timeout: 5))
        accept.tap()
        let success = app.alerts.staticTexts["Backup restored"]
        XCTAssertTrue(success.waitForExistence(timeout: 8))
        app.alerts.buttons["OK"].tap()
        app.buttons["tab.receive"].tap()
        XCTAssertTrue(app.staticTexts["bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"].waitForExistence(timeout: 8))
    }
    #endif

    @MainActor
    func testMultisigWithOneLocalSigner() {
        // Public BIP39 test mnemonic with empty passphrase and with "test".
        // Expected address independently derived for sorted 2-of-2 m/48'/0'/0'/2'/0/0.
        let cosigner = "871e1865:xpub6DfC4QoizTBLKBfgUvQJg117QWhv1q2aDBsB7B22RtLbxiGnmFvLozUjajQp9AYVCGmb3a5eXizfnZnuPp7oFvHRJKQAXX4VFEbn3gxAuQe"
        let address = "bc1qe7mys8yvxsad4zl7lpvdgcqtz049l5sv3g6n2gv2s2x4r67ya7uq7axfds"
        let app = importWallet()
        app.buttons["drawer.open"].tap()
        app.buttons["drawer.Manage Wallets"].tap()
        app.buttons["Multisig"].tap()

        let name = app.textFields["Wallet name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        name.tap()
        name.typeText("Shared\n")
        app.navigationBars.firstMatch.tap()
        let key = app.textFields["multisig.publicKey"].firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 6))
        if !key.isHittable { app.swipeUp() }
        key.tap()
        key.typeText(cosigner)
        app.navigationBars.firstMatch.tap()
        let add = app.buttons["Add cosigner"]
        if !add.isHittable { app.swipeUp() }
        add.tap()
        let review = app.buttons["Review"]
        XCTAssertFalse(review.isEnabled)
        let local = app.segmentedControls.buttons["Local signer"]
        if !local.isHittable { app.swipeUp() }
        local.tap()
        let useWallet = app.buttons["Use existing wallet"]
        XCTAssertTrue(useWallet.waitForExistence(timeout: 5))
        if !useWallet.isHittable { app.swipeUp() }
        useWallet.tap()
        app.buttons["Test wallet"].firstMatch.tap()
        if !review.isHittable { app.swipeUp() }
        XCTAssertTrue(review.isEnabled)
        review.tap()
        XCTAssertTrue(app.staticTexts[address].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Local signers, 1"].exists)
        let save = app.buttons["Save"]
        XCTAssertFalse(save.isEnabled)
        let verified = app.switches["I verified the configuration"].firstMatch
        if !verified.isHittable { app.swipeUp() }
        verified.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        if !save.isHittable { app.swipeUp() }
        capture(app, "Multisig policy")
        save.tap()
        XCTAssertTrue(app.buttons["tab.receive"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["tab.receive"].waitForExistence(timeout: 10))
        app.buttons["tab.receive"].tap()
        XCTAssertTrue(app.staticTexts[address].waitForExistence(timeout: 8))
    }
}
