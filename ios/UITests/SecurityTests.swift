import XCTest

@MainActor
extension WalletUITests {
    private func openSecurity(_ app: XCUIApplication) {
        openDrawerItem("Security", in: app)
        XCTAssertTrue(app.navigationBars["Security"].waitForExistence(timeout: 6))
    }

    private func setPIN(_ pin: String, in app: XCUIApplication) {
        let save = app.buttons["pin.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        for index in 0...1 {
            let field = app.secureTextFields.element(boundBy: index)
            field.tap()
            if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { field.tap() }
            field.typeText(pin)
        }
        if !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isEnabled)
        save.tap()
    }

    private func enterPIN(_ pin: String, submit: String, in app: XCUIApplication) {
        let action = app.buttons[submit].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        let field = app.secureTextFields.firstMatch
        field.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { field.tap() }
        field.typeText(pin)
        action.tap()
    }

    func testSelectedLanguageAppliesToLockedRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        let language = app.buttons["picker.Language"]
        XCTAssertTrue(language.waitForExistence(timeout: 20))
        language.tap()
        app.buttons["Español"].tap()
        XCTAssertTrue(app.staticTexts["Bienvenido a Ibis Wallet"].waitForExistence(timeout: 5))
        app.buttons["welcome.continue"].tap()
        let drawer = app.buttons["drawer.open"]
        XCTAssertTrue(drawer.waitForExistence(timeout: 7))
        drawer.tap()
        app.buttons["drawer.Security"].tap()
        let pin = app.buttons["security.App PIN"]
        XCTAssertTrue(pin.waitForExistence(timeout: 6))
        pin.tap()
        setPIN("103105", in: app)
        let lock = app.buttons["Bloquear"].firstMatch
        XCTAssertTrue(lock.waitForExistence(timeout: 8))
        if !lock.isHittable { app.swipeUp() }
        lock.tap()
        XCTAssertTrue(app.buttons["Desbloquear"].waitForExistence(timeout: 7))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Desbloquear"].waitForExistence(timeout: 15))
        XCTAssertFalse(drawer.exists)
        capture(app, "Spanish lock screen")
        enterPIN("103105", submit: "Desbloquear", in: app)
        XCTAssertTrue(drawer.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["wallet.generate"].label.contains("Generar"))
    }

    func testCalculatorAndCloakUnlock() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        finishWelcome(app)
        openSecurity(app)

        let cloak = app.buttons["security.Calculator PIN"]
        if !cloak.isHittable { app.swipeUp() }
        cloak.tap()
        setPIN("001958", in: app)
        let lock = app.buttons["Lock"].firstMatch
        XCTAssertTrue(lock.waitForExistence(timeout: 10))
        if !lock.isHittable { app.swipeUp() }
        lock.tap()
        let display = app.staticTexts["calculator.result"]
        XCTAssertTrue(display.waitForExistence(timeout: 8))
        for key in ["5", "+", "2", "=", "="] {
            app.buttons["calculator." + key].tap()
        }
        XCTAssertEqual(display.label, "9")
        capture(app, "Calculator")
        app.terminate()
        app.launch()
        XCTAssertTrue(display.waitForExistence(timeout: 14))
        XCTAssertEqual(display.label, "0")
        for key in ["0", "0", "1", "9", "5", "8", "="] {
            app.buttons["calculator." + key].tap()
        }
        openSecurity(app)
        let remove = app.buttons["security.remove.Calculator PIN"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        if !remove.isHittable { app.swipeUp() }
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 8))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["drawer.open"].waitForExistence(timeout: 14))
        XCTAssertFalse(display.exists)
    }

    func testIndividualWalletLockAndRetry() {
        let app = importWallet()
        openDrawerItem("Manage Wallets", in: app)
        let edit = app.buttons["wallet.edit.0"]
        XCTAssertTrue(edit.waitForExistence(timeout: 6))
        edit.tap()
        let pin = app.buttons["wallet.setPIN"]
        XCTAssertTrue(pin.waitForExistence(timeout: 6))
        if !pin.isHittable { app.swipeUp() }
        pin.tap()
        setPIN("964287", in: app)
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        app.terminate()
        app.launch()
        let unlock = app.buttons["Unlock wallet"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 12))
        capture(app, "Locked wallet")
        unlock.tap()
        enterPIN("464287", submit: "Confirm", in: app)
        XCTAssertTrue(app.staticTexts["Incorrect PIN"].waitForExistence(timeout: 4))
        enterPIN("964287", submit: "Confirm", in: app)
        XCTAssertTrue(unlock.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.buttons["tab.receive"].waitForExistence(timeout: 6))
    }

    func testDuressSetupAndSeparateUnlock() {
        let app = importWallet()
        openSecurity(app)
        app.buttons["security.App PIN"].tap()
        setPIN("186251", in: app)
        let setup = app.buttons["security.Duress PIN"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        if !setup.isHittable { app.swipeUp() }
        setup.tap()
        enterPIN("186251", submit: "Confirm", in: app)
        let start = app.buttons["duress.import"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        capture(app, "Secondary profile setup")
        start.tap()

        let name = app.textFields["Wallet name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        name.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { name.tap() }
        name.typeText("Travel")
        let secret = app.secureTextFields.firstMatch
        secret.tap()
        // A second public BIP39 vector in this run's isolated test directory.
        secret.typeText("legal winner thank year wave sausage worth useful legal winner thank yellow\n")
        app.navigationBars.firstMatch.tap()
        let confirm = app.buttons["import.confirm"]
        if !confirm.isHittable { app.swipeUp() }
        confirm.tap()
        setPIN("239173", in: app)
        XCTAssertTrue(app.navigationBars["Security"].waitForExistence(timeout: 8))
        XCTAssertTrue(setup.waitForExistence(timeout: 4))
        XCTAssertTrue(setup.wait(for: \.isEnabled, toEqual: false, timeout: 5))
        let lock = app.buttons["Lock"].firstMatch
        if !lock.isHittable { app.swipeUp() }
        lock.tap()
        enterPIN("239173", submit: "Unlock", in: app)
        let owner = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Test wallet'")).firstMatch
        let travel = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Travel'")).firstMatch
        XCTAssertTrue(travel.waitForExistence(timeout: 10))
        XCTAssertFalse(owner.exists)
        openSecurity(app)
        XCTAssertFalse(app.buttons["security.App PIN"].exists)
        XCTAssertFalse(setup.exists)
        XCTAssertTrue(app.buttons["security.Spend PIN"].exists)

        app.terminate()
        app.launch()
        enterPIN("186251", submit: "Unlock", in: app)
        XCTAssertTrue(owner.waitForExistence(timeout: 10))
        XCTAssertFalse(travel.exists)
    }
}
