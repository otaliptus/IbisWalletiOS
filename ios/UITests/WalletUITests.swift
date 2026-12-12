@testable import IbisKit
import XCTest
import UIKit

final class WalletUITests: XCTestCase {
    @MainActor
    func capture(_ app: XCUIApplication, _ name: String) {
        // XCUIApplication.screenshot can crop a rotated iPad to its old portrait bounds.
        let screenshot = app.frame.width > app.frame.height ? XCUIScreen.main.screenshot() : app.screenshot()
        let image = XCTAttachment(screenshot: screenshot)
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor
    private func revealBelow(_ control: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            if control.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(control.isHittable)
    }

    @MainActor
    func finishWelcome(_ app: XCUIApplication) {
        let start = app.buttons["welcome.continue"]
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        revealBelow(start, in: app)
        start.tap()
        // The simulator can consume a tap while it finishes activating.
        // Retry only onboarding setup, never a wallet or payment action.
        if !start.waitForNonExistence(timeout: 3), start.isHittable { start.tap() }
        XCTAssertTrue(app.buttons["wallet.import"].waitForExistence(timeout: 8))
    }

    @MainActor
    func importWallet(largeText: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        let id = UUID().uuidString
        app.launchArguments = ["-ibis-isolated-ui-tests", id]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityLarge.rawValue]
        }
        app.launch()
        finishWelcome(app)
        let button = app.buttons["wallet.import"]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        revealBelow(button, in: app)
        capture(app, "Empty wallet")
        button.tap()
        let name = app.textFields["Wallet name"].firstMatch
        // Retry only when the empty wallet is still visible and the import
        // sheet never opened. No wallet data has been entered yet.
        if !name.waitForExistence(timeout: 3), button.isHittable { button.tap() }
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        name.tap()
        // The simulator can drop the first focus request while completing
        // navigation. Wait for the keyboard before entering the fixture name.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { name.tap() }
        name.typeText("Test wallet\n")
        let keyboard = app.keyboards.firstMatch
        _ = keyboard.waitForNonExistence(timeout: 2)
        let secret = app.secureTextFields.firstMatch
        if largeText {
            revealBelow(secret, in: app)
            XCTAssertGreaterThan(secret.frame.height, 30)
            capture(app, "Large secure entry")
        }
        secret.tap()
        if !keyboard.waitForExistence(timeout: 2) { secret.tap() }
        // Public BIP39 vector in an isolated offline simulator session.
        for _ in 0..<11 { secret.typeText("abandon ") }
        secret.typeText("about\n")
        let count = app.staticTexts["import.count"]
        XCTAssertTrue(count.label.hasPrefix("12 "), "The keyboard sent \(count.label)")
        app.navigationBars.firstMatch.tap()
        let confirm = app.buttons["import.confirm"]
        revealBelow(confirm, in: app)
        confirm.tap()
        let menu = app.buttons["drawer.open"]
        XCTAssertTrue(menu.waitForExistence(timeout: 12))
        return app
    }

    @MainActor
    func testOfflineNodeImportAndTabs() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        finishWelcome(app)
        let add = app.buttons["node.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        let name = app.textFields["Wallet name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap()
        name.typeText("Test node")
        let connection = app.secureTextFields.firstMatch
        connection.tap()
        connection.typeText("lndconnect://node.example:8080?macaroon=AQID\n")
        app.navigationBars.firstMatch.tap()
        app.buttons["Import"].firstMatch.tap()
        let save = app.buttons["node.save"]
        if !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.buttons["network.Lightning"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["node.channels"].exists)
        capture(app, "Node balance")
        app.buttons["tab.send"].tap()
        XCTAssertTrue(app.staticTexts["Send Lightning"].waitForExistence(timeout: 6))
        capture(app, "Lightning payment")
        let label = app.textFields["Label"].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        if !label.isHittable { app.swipeUp() }
        label.tap()
        label.typeText("coffee\n")
        app.buttons["tab.balance"].tap()
        app.buttons["tab.send"].tap()
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        XCTAssertEqual(label.value as? String, "coffee")
        app.buttons["network.Bitcoin"].tap()
        XCTAssertTrue(app.buttons["Addresses"].waitForExistence(timeout: 6))
        app.buttons["tab.receive"].tap()
        XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["network.Lightning"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Connect"].exists)
    }

    @MainActor
    func testImportAndReopen() throws {
        let app = importWallet()
        let menu = app.buttons["drawer.open"]
        capture(app, "Dashboard")
        app.buttons["tab.receive"].tap()
        let expected = "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"
        XCTAssertTrue(app.staticTexts[expected].waitForExistence(timeout: 8))
        capture(app, "Receive")
        app.buttons["tab.send"].tap()
        XCTAssertTrue(app.buttons["Add recipient"].waitForExistence(timeout: 6))
        app.buttons["Add recipient"].tap()
        XCTAssertEqual(app.staticTexts.matching(identifier: "Recipient").count, 2)
        capture(app, "Send")
        app.buttons["tab.balance"].tap()
        app.buttons["tab.send"].tap()
        XCTAssertTrue(app.buttons["Add recipient"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(identifier: "Recipient").count, 2)
        if app.frame.width >= 700 {
            let device = XCUIDevice.shared
            let previous = device.orientation
            defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
            device.orientation = .landscapeLeft
            let add = app.buttons["Add recipient"]
            XCTAssertTrue(add.waitForExistence(timeout: 8))
            XCTAssertTrue(add.isHittable)
            XCTAssertGreaterThan(app.frame.width, app.frame.height)
            capture(app, "Landscape send")
        }
        app.terminate()
        app.launch()
        XCTAssertTrue(menu.waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Test wallet'")).firstMatch.exists)
    }

    @MainActor
    func testOfflineSilentPaymentLabels() {
        let app = importWallet()
        let silent = app.buttons["receive.silent"]
        let address = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'sp1'")).firstMatch

        func openSilentPayments() {
            app.buttons["tab.receive"].tap()
            XCTAssertTrue(silent.waitForExistence(timeout: 8))
            if !silent.isHittable { app.swipeUp() }
            silent.tap()
            XCTAssertTrue(address.waitForExistence(timeout: 8))
        }

        openSilentPayments()
        let base = address.label
        // Copied from the Android app’s Silent tab for the same public BIP39 vector.
        let android = "sp1qqfqnnv8czppwysafq3uwgwvsc638hc8rx3hscuddh0xa2yd746s7xqh"
            + "6yy9ncjnqhqxazct0fzh98w7lpkm5fvlepqec2yy0sxlq4j6ccc3h6t0g"
        XCTAssertEqual(base, android)
        capture(app, "Silent receive")
        let name = app.textFields["Label name"]
        if !name.isHittable { app.swipeUp() }
        name.tap()
        name.typeText("Book sales")
        app.navigationBars.firstMatch.tap()
        let save = app.buttons["silent.saveLabel"]
        if !save.isHittable { app.swipeUp() }
        save.tap()
        let label = app.buttons["silent.label.1"]
        XCTAssertTrue(label.waitForExistence(timeout: 8))
        XCTAssertEqual(label.label, "Book sales")
        app.swipeDown()
        let labeled = address.label
        XCTAssertNotEqual(labeled, base)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["drawer.open"].waitForExistence(timeout: 10))
        openSilentPayments()
        XCTAssertEqual(address.label, base)
        if !label.isHittable { app.swipeUp() }
        label.tap()
        app.swipeDown()
        XCTAssertEqual(address.label, labeled)
    }

    @MainActor
    func testOfflineMarketPreferencesPersist() {
        let app = importWallet()
        func openSettings() {
            XCTAssertTrue(app.buttons["drawer.open"].waitForExistence(timeout: 10))
            app.buttons["drawer.open"].tap()
            app.buttons["drawer.Server Settings"].tap()
            XCTAssertTrue(app.navigationBars["Server Settings"].waitForExistence(timeout: 6))
            app.swipeUp()
        }
        openSettings()
        let price = app.buttons["picker.Price source"].firstMatch
        XCTAssertTrue(price.waitForExistence(timeout: 6))
        if !price.isHittable { app.swipeUp() }
        price.tap()
        let yadio = app.buttons["Yadio"].firstMatch
        XCTAssertTrue(yadio.waitForExistence(timeout: 5))
        yadio.tap()
        let history = app.switches["Historical transaction values"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 6))
        // The menu expands the form. Bring the entire switch above the home indicator.
        app.swipeUp()
        XCTAssertTrue(history.isHittable)
        history.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Yadio provides the last 365 days."].waitForExistence(timeout: 6))
        capture(app, "Price settings")
        app.terminate()
        app.launch()
        openSettings()
        XCTAssertTrue(history.waitForExistence(timeout: 6))
        XCTAssertEqual(history.value as? String, "1")
        XCTAssertFalse(app.buttons["Disconnect"].exists)
    }

    @MainActor
    func testSettingsSectionSessionAndDustLimit() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        finishWelcome(app)
        let transactions = app.buttons["settings.Transactions"].firstMatch
        let dust = app.buttons["picker.Dust threshold"].firstMatch
        let value = app.textFields["dust.value"].firstMatch
        let save = app.buttons["dust.save"].firstMatch
        func open() {
            let menu = app.buttons["drawer.open"]
            XCTAssertTrue(menu.waitForExistence(timeout: 12))
            menu.tap()
            let settings = app.buttons["drawer.Settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 6))
            settings.tap()
            XCTAssertTrue(transactions.waitForExistence(timeout: 6))
        }
        open()
        XCTAssertFalse(dust.exists)
        transactions.tap()
        XCTAssertTrue(dust.waitForExistence(timeout: 5))
        revealBelow(dust, in: app)
        dust.tap()
        app.buttons["Custom"].firstMatch.tap()
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        revealBelow(value, in: app)
        value.tap()
        value.typeText("735")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertEqual(value.value as? String, "735")
        capture(app, "Custom dust threshold")
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        open()
        XCTAssertTrue(dust.waitForExistence(timeout: 5))
        XCTAssertEqual(value.value as? String, "735")
        app.terminate()
        app.launch()
        open()
        XCTAssertFalse(dust.exists)
        transactions.tap()
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertEqual(value.value as? String, "735")
    }

    @MainActor
    func testPayjoinSettingsAndOfflineRequest() {
        let app = importWallet()
        openDrawerItem("Settings", in: app)
        let transactions = app.buttons["settings.Transactions"].firstMatch
        XCTAssertTrue(transactions.waitForExistence(timeout: 8))
        transactions.tap()
        let enabled = app.switches["payjoin.enabled"].firstMatch
        XCTAssertTrue(enabled.waitForExistence(timeout: 8))
        if !enabled.isHittable { app.swipeUp() }
        XCTAssertEqual(enabled.value as? String, "0")
        enabled.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let sessions = app.buttons["payjoin.sessions"]
        XCTAssertTrue(sessions.waitForExistence(timeout: 6))
        if !sessions.isHittable { app.swipeUp() }
        capture(app, "Payjoin options")
        sessions.tap()
        let create = app.buttons["payjoin.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 6))
        XCTAssertFalse(create.isEnabled)
        XCTAssertTrue(app.buttons["payjoin.connect"].exists)
        let tor = app.switches["payjoin.tor"].firstMatch
        XCTAssertEqual(tor.value as? String, "0")
        revealBelow(tor, in: app)
        tor.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(tor.value as? String, "1")
        capture(app, "Offline Payjoin")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["tab.receive"].waitForExistence(timeout: 12))
        app.buttons["tab.receive"].tap()
        let receive = app.buttons["receive.payjoin"]
        XCTAssertTrue(receive.waitForExistence(timeout: 8))
        if !receive.isHittable { app.swipeUp() }
        receive.tap()
        XCTAssertTrue(create.waitForExistence(timeout: 6))
        XCTAssertFalse(create.isEnabled)
        XCTAssertEqual(tor.value as? String, "1")
    }

    @MainActor
    func testOfflineSwaps() {
        let app = importWallet()
        let swap = app.buttons["wallet.swap"]
        XCTAssertTrue(swap.waitForExistence(timeout: 7))
        swap.tap()
        XCTAssertTrue(app.navigationBars["Swap"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Connection settings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["swap.rates"].exists)
        capture(app, "Swap offline")
        app.navigationBars.buttons.firstMatch.tap()
        openDrawerItem("Layer 2 Options", in: app)
        let enable = app.switches["layer.Liquid"].firstMatch
        XCTAssertTrue(enable.waitForExistence(timeout: 7))
        enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let open = app.buttons["liquid.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 7))
        if !open.isHittable { app.swipeUp() }
        open.tap()
        XCTAssertTrue(swap.waitForExistence(timeout: 7))
        swap.tap()
        XCTAssertTrue(app.staticTexts["L-BTC → BTC"].waitForExistence(timeout: 6))
        app.buttons["swap.reverse"].tap()
        XCTAssertTrue(app.staticTexts["BTC → L-BTC"].waitForExistence(timeout: 6))
    }

    @MainActor
    func openDrawerItem(_ name: String, in app: XCUIApplication) {
        let open = app.buttons["drawer.open"]
        let item = app.buttons["drawer." + name]
        XCTAssertTrue(open.waitForExistence(timeout: 12))
        open.tap()
        // The dashboard hides its controls while the drawer is open.
        if !item.waitForExistence(timeout: 3), open.isHittable { open.tap() }
        XCTAssertTrue(item.waitForExistence(timeout: 6))
        revealBelow(item, in: app)
        item.tap()
        // Only a navigation row can remain in the open drawer. Never retry
        // controls that change settings, sign a transaction or submit a payment.
        if !item.waitForNonExistence(timeout: 3), item.isHittable { item.tap() }
        XCTAssertTrue(item.waitForNonExistence(timeout: 5))
    }

    /// A partially visible row can report isHittable even when its center is
    /// under the fixed tab bar. Wait for navigation to finish before scrolling.
    @MainActor
    func revealAboveTabs(_ row: XCUIElement, in app: XCUIApplication) {
        let tabs = app.buttons["tab.balance"].firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 6))
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        for _ in 0..<3 where !row.isHittable || row.frame.maxY > tabs.frame.minY {
            if row.frame.midY < app.frame.midY { app.swipeDown() }
            else { app.swipeUp() }
        }
        XCTAssertTrue(row.isHittable)
        XCTAssertLessThan(row.frame.midY, tabs.frame.minY)
    }

    @MainActor
    private func openDashboardRow(_ id: String, in app: XCUIApplication) {
        let row = app.buttons[id].firstMatch
        revealAboveTabs(row, in: app)
        row.tap()
    }

    @MainActor
    private func checkLayerDraft(_ app: XCUIApplication) {
        let add = app.buttons["Add recipient"]
        revealAboveTabs(add, in: app)
        add.tap()
        let recipients = app.staticTexts.matching(identifier: "Recipient")
        XCTAssertEqual(recipients.count, 2)
        app.buttons["tab.balance"].tap()
        app.buttons["tab.send"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertEqual(recipients.count, 2)
    }

    @MainActor
    func testArkOfflineDashboardAndRelaunch() {
        let app = importWallet()
        openDrawerItem("Layer 2 Options", in: app)
        let enable = app.switches["layer.Ark"].firstMatch
        XCTAssertTrue(enable.waitForExistence(timeout: 7))
        enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let open = app.buttons["ark.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 7))
        if !open.isHittable { app.swipeUp() }
        open.tap()
        let ark = app.buttons["network.Ark"]
        XCTAssertTrue(ark.waitForExistence(timeout: 7))
        capture(app, "Ark dashboard")
        openDashboardRow("ark.board", in: app)
        let withdraw = app.segmentedControls.buttons["Ark → Bitcoin"]
        XCTAssertTrue(withdraw.waitForExistence(timeout: 6))
        withdraw.tap()
        XCTAssertTrue(app.switches["withdraw.custom"].firstMatch.waitForExistence(timeout: 6))
        capture(app, "Ark transfer")
        app.navigationBars.buttons.firstMatch.tap()
        openDashboardRow("ark.coins", in: app)
        XCTAssertTrue(app.staticTexts["No VTXOs"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        openDashboardRow("ark.recovery", in: app)
        let scan = app.buttons["ark.mailbox"]
        XCTAssertTrue(scan.waitForExistence(timeout: 5))
        XCTAssertFalse(scan.isEnabled)
        let database = app.buttons["ark.database"]
        XCTAssertTrue(database.waitForExistence(timeout: 6))
        database.tap()
        XCTAssertTrue(app.buttons["ark.backup.import"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["ark.backup.folder"].exists)
        capture(app, "Ark database")
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        openDashboardRow("ark.exit", in: app)
        XCTAssertTrue(app.navigationBars["Unilateral exit"].waitForExistence(timeout: 6))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["tab.send"].tap()
        checkLayerDraft(app)
        app.buttons["tab.receive"].tap()
        XCTAssertTrue(app.buttons["Connection settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Connect to verify the receive address."].exists)
        app.segmentedControls.buttons["Lightning"].tap()
        XCTAssertTrue(app.buttons["Create invoice"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Create invoice"].isEnabled)
        app.terminate()
        app.launch()
        XCTAssertTrue(ark.waitForExistence(timeout: 15))
        ark.tap()
        XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 5))
        app.buttons["network.Bitcoin"].tap()
        XCTAssertTrue(app.buttons["Addresses"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSparkOfflineDashboard() {
        let app = importWallet()
        openDrawerItem("Layer 2 Options", in: app)
        let enable = app.switches["layer.Spark"].firstMatch
        XCTAssertTrue(enable.waitForExistence(timeout: 7))
        enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let open = app.buttons["spark.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 7))
        if !open.isHittable { app.swipeUp() }
        open.tap()
        XCTAssertTrue(app.buttons["network.Spark"].waitForExistence(timeout: 7))
        capture(app, "Spark dashboard")
        openDashboardRow("spark.exit", in: app)
        let prepare = app.buttons["spark.exit.prepare"]
        XCTAssertTrue(prepare.waitForExistence(timeout: 5))
        XCTAssertFalse(prepare.isEnabled)
        XCTAssertFalse(app.buttons["Export exit state"].isEnabled)
        capture(app, "Spark recovery")
        app.navigationBars.buttons.firstMatch.tap()
        openDashboardRow("spark.transfer", in: app)
        XCTAssertTrue(app.switches["spark.deposit.custom"].firstMatch.waitForExistence(timeout: 6))
        capture(app, "Spark deposit")
        app.segmentedControls.buttons["Spark → Bitcoin"].tap()
        let custom = app.switches["withdraw.custom"].firstMatch
        XCTAssertTrue(custom.waitForExistence(timeout: 6))
        custom.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let destination = app.textFields["Bitcoin address"].firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        XCTAssertTrue(destination.isEnabled)
        capture(app, "Spark transfer")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["tab.send"].tap()
        checkLayerDraft(app)
        app.buttons["tab.receive"].tap()
        XCTAssertTrue(app.buttons["Connection settings"].waitForExistence(timeout: 5))
        app.buttons["network.Bitcoin"].tap()
        XCTAssertTrue(app.buttons["Addresses"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testLiquidNetworkTabs() {
        let app = importWallet()
        openDrawerItem("Layer 2 Options", in: app)
        let enable = app.switches["layer.Liquid"].firstMatch
        XCTAssertTrue(enable.waitForExistence(timeout: 7))
        enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let open = app.buttons["liquid.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        if !open.isHittable { app.swipeUp() }
        open.tap()
        let bitcoin = app.buttons["network.Bitcoin"]
        XCTAssertTrue(bitcoin.waitForExistence(timeout: 8))
        capture(app, "Liquid dashboard")
        app.buttons["tab.receive"].tap()
        let address = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'lq1'")).firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 6))
        let first = address.label
        app.buttons["liquid.nextAddress"].tap()
        XCTAssertTrue(app.staticTexts["#1"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(address.label, first)
        let addresses = app.buttons["Addresses"].firstMatch
        if !addresses.isHittable { app.swipeUp() }
        addresses.tap()
        let change = app.segmentedControls.buttons["Change"].firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 8))
        change.tap()
        XCTAssertTrue(app.staticTexts["#0"].waitForExistence(timeout: 8))
        XCTAssertNotEqual(address.label, first)
        capture(app, "Liquid change addresses")
        app.segmentedControls.buttons["Used"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No addresses"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["tab.send"].waitForExistence(timeout: 8))
        capture(app, "Liquid address")
        app.buttons["tab.send"].tap()
        XCTAssertTrue(app.buttons["Add recipient"].waitForExistence(timeout: 5))
        app.buttons["Add recipient"].tap()
        app.buttons["tab.balance"].tap()
        app.buttons["tab.send"].tap()
        XCTAssertTrue(app.buttons["Add recipient"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(identifier: "Recipient").count, 2)
        bitcoin.tap()
        app.buttons["tab.receive"].tap()
        XCTAssertTrue(app.staticTexts["bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"].waitForExistence(timeout: 6))
    }

    @MainActor
    func testSilentPaymentStartBlockWhileOffline() {
        let app = importWallet()
        openDrawerItem("Manage Wallets", in: app)
        app.buttons["wallet.edit.0"].tap()
        let editor = app.buttons["wallet.silentStart"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        if !editor.isHittable { app.swipeUp() }
        editor.tap()
        let picker = app.buttons["picker.Silent Payments start block"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        picker.tap()
        app.buttons["Custom height"].tap()
        let field = app.textFields["Block height"]
        let save = app.buttons["silent.saveHeight"]
        field.tap()
        field.typeText("85000")
        XCTAssertFalse(save.isEnabled)
        field.typeText("0")
        app.navigationBars.firstMatch.tap()
        XCTAssertTrue(save.isEnabled)
        capture(app, "Silent scan height")
        save.tap()
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        XCTAssertTrue(picker.label.contains("849900") || (picker.value as? String)?.contains("849900") == true)
    }

    @MainActor
    func testEmbeddedLabelDoesNotFollowTheNextAddress() throws {
        let app = importWallet()
        app.buttons["tab.receive"].tap()
        let first = "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"
        let plain = app.staticTexts[first].firstMatch
        XCTAssertTrue(plain.waitForExistence(timeout: 8))
        let field = app.textFields["Label"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        revealAboveTabs(field, in: app)
        field.tap()
        field.typeText("coffee\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "coffee")
        XCTAssertTrue(plain.exists)
        let toggle = app.switches["receive.embed"].firstMatch
        revealAboveTabs(toggle, in: app)
        XCTAssertTrue(toggle.isEnabled)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        let shared = app.staticTexts["bitcoin:\(first)?label=coffee"].firstMatch
        XCTAssertTrue(shared.waitForExistence(timeout: 5))
        let next = app.buttons["bitcoin.nextAddress"]
        if !next.isHittable { app.swipeDown() }
        next.tap()
        XCTAssertTrue(shared.waitForNonExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertNotEqual(field.value as? String, "coffee")
    }

    @MainActor
    func testLabelPreviewAndQRExport() throws {
        let app = importWallet()
        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 7), file: file, line: line)
            for _ in 0..<4 where !element.isHittable {
                if element.frame.midY < app.frame.midY { app.swipeDown() }
                else { app.swipeUp() }
            }
            XCTAssertTrue(element.isHittable, file: file, line: line)
            element.tap()
        }
        tap(app.buttons["drawer.open"])
        tap(app.buttons["drawer.Manage Wallets"])
        tap(app.buttons["wallet.edit.0"])
        tap(app.buttons["wallet.labels"])
        let input = app.textFields["BIP 329 or CSV"].firstMatch
        tap(input)
        let txid = String(repeating: "a", count: 64)
        input.typeText(txid + ",coffee")
        tap(app.buttons["labels.done"])
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        tap(app.buttons["Preview"].firstMatch)
        tap(app.buttons["labels.apply"])
        let confirmation = app.alerts.buttons["OK"].firstMatch
        XCTAssertTrue(app.alerts.staticTexts["Labels imported"].firstMatch.waitForExistence(timeout: 7))
        tap(confirmation)
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        let export = app.buttons["labels.qr"]
        // Export precedes Import. Return toward the top after the keyboard
        // and import preview have both disappeared.
        for _ in 0..<3 where !export.isHittable { app.swipeDown() }
        tap(export)
        tap(app.buttons["qr.expand"].firstMatch)
        let enlarged = app.buttons["qr.enlarged"].firstMatch
        XCTAssertTrue(enlarged.waitForExistence(timeout: 5))
        capture(app, "Label export")
        let scan = try QRPayload.readImage(app.screenshot().pngRepresentation)
        let data = try XCTUnwrap(scan.transfer(using: QRTransfer(), account: nil))
        var labels = WalletLabels()
        let preview = try labels.merge(data)
        XCTAssertEqual(preview.imported, 1)
        XCTAssertEqual(labels[.bitcoin].transactions[txid], "coffee")
        tap(app.buttons["qr.close"])
        tap(app.buttons["labels.qr"])
        XCTAssertTrue(app.buttons["qr.expand"].waitForNonExistence(timeout: 4))
    }

    @MainActor
    func testCancelledWalletChangesPreserveTheAccount() {
        let app = importWallet()
        openDrawerItem("Manage Wallets", in: app)
        app.buttons["wallet.edit.0"].tap()
        let picker = app.buttons["picker.Address type"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        revealBelow(picker, in: app)
        picker.tap()
        let type = app.buttons["Taproot"].firstMatch
        XCTAssertTrue(type.waitForExistence(timeout: 5))
        type.tap()
        let save = app.buttons["Save"].firstMatch
        revealBelow(save, in: app)
        save.tap()
        let path = app.alerts["Change derivation path?"]
        XCTAssertTrue(path.waitForExistence(timeout: 6))
        capture(app, "Confirm account change")
        path.buttons["Cancel"].tap()
        XCTAssertTrue(path.waitForNonExistence(timeout: 5))

        let remove = app.buttons["Delete wallet"].firstMatch
        revealBelow(remove, in: app)
        // The last row can become hittable while the scroll view is still
        // decelerating. Wait for the control before opening the sheet once.
        XCTAssertTrue(remove.wait(for: \.isHittable, toEqual: true, timeout: 4))
        remove.tap()
        let deletion = app.buttons["wallet.delete.confirm"]
        XCTAssertTrue(deletion.waitForExistence(timeout: 6))
        XCTAssertFalse(deletion.isEnabled)
        capture(app, "Confirm wallet removal")
        app.buttons["wallet.delete.acknowledge"].tap()
        XCTAssertTrue(deletion.isEnabled)
        app.buttons["wallet.delete.cancel"].tap()
        XCTAssertTrue(deletion.waitForNonExistence(timeout: 5))
        remove.tap()
        XCTAssertTrue(deletion.waitForExistence(timeout: 6))
        XCTAssertFalse(deletion.isEnabled)
        app.buttons["wallet.delete.cancel"].tap()
        XCTAssertTrue(deletion.waitForNonExistence(timeout: 5))

        app.terminate()
        app.launch()
        let receive = app.buttons["tab.receive"]
        XCTAssertTrue(receive.waitForExistence(timeout: 12))
        receive.tap()
        let original = "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"
        XCTAssertTrue(app.staticTexts[original].waitForExistence(timeout: 8))
    }

    #if targetEnvironment(simulator)
    /// Only remove the public test address created inside this isolated launch.
    @MainActor
    func testAcknowledgedWatchOnlyRemovalPersistsAfterRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        finishWelcome(app)
        app.buttons["wallet.import"].tap()
        let name = app.textFields["Wallet name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap()
        name.typeText("Watch example\n")
        app.buttons["picker.Import type"].tap()
        app.buttons["Bitcoin address"].firstMatch.tap()
        let address = app.secureTextFields.firstMatch
        address.tap()
        address.typeText("1BoatSLRHtKNngkdXEeobR76b53LETtpyT\n")
        let save = app.buttons["import.confirm"]
        revealBelow(save, in: app)
        save.tap()
        openDrawerItem("Manage Wallets", in: app)
        app.buttons["wallet.edit.0"].tap()
        let remove = app.buttons["Delete wallet"].firstMatch
        revealBelow(remove, in: app)
        XCTAssertTrue(remove.wait(for: \.isHittable, toEqual: true, timeout: 4))
        remove.tap()

        let confirm = app.buttons["wallet.delete.confirm"]
        let acknowledgment = app.buttons["wallet.delete.acknowledge"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        XCTAssertFalse(confirm.isEnabled)
        XCTAssertEqual(acknowledgment.label, "Confirm removal")
        XCTAssertTrue(app.staticTexts["Watch example"].firstMatch.exists)
        acknowledgment.tap()
        XCTAssertTrue(confirm.isEnabled)
        capture(app, "Confirm watch-only removal")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 6))
        XCTAssertTrue(remove.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.buttons["wallet.edit.0"].exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["wallet.import"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["tab.balance"].exists)
    }

    @MainActor
    func testMultisigImportWithoutCamera() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        finishWelcome(app)
        openDrawerItem("Manage Wallets", in: app)
        let multisig = app.buttons["Multisig"].firstMatch
        XCTAssertTrue(multisig.waitForExistence(timeout: 6))
        multisig.tap()
        let mode = app.segmentedControls.buttons["Import"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 6))
        mode.tap()
        let file = app.buttons["Choose file"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 6))
        capture(app, "Import multisig configuration")
        let scan = app.buttons["Scan QR"].firstMatch
        revealBelow(scan, in: app)
        scan.tap()
        XCTAssertTrue(app.staticTexts["Camera unavailable"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Import image"].firstMatch.exists)
        capture(app, "Scanner without camera")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(file.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Review"].firstMatch.isEnabled)
    }
    #endif

    @MainActor
    func testWalletSettings() {
        let app = importWallet()
        openDrawerItem("Manage Wallets", in: app)
        app.buttons["wallet.edit.0"].tap()
        let name = app.textFields["Wallet name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap()
        name.typeText(" A")
        app.navigationBars.firstMatch.tap()
        let save = app.buttons["Save"].firstMatch
        if !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.buttons["wallet.select.0"].waitForExistence(timeout: 8))
        app.buttons["wallet.select.0"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["drawer.open"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Test wallet A'")).firstMatch.exists)
    }

    @MainActor
    private func lockTestApp(shuffled: Bool) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        finishWelcome(app)
        openDrawerItem("Security", in: app)
        let pin = app.buttons["security.App PIN"]
        XCTAssertTrue(pin.waitForExistence(timeout: 6))
        if shuffled {
            capture(app, "Security settings")
            let random = app.switches["security.randomPIN"].firstMatch
            XCTAssertEqual(random.value as? String, "0")
            random.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            XCTAssertEqual(random.value as? String, "1")
            let picker = app.buttons["picker.Clear Clipboard"].firstMatch
            revealBelow(picker, in: app)
            picker.tap()
            let choice = app.buttons["On lock and app close"].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            capture(app, "Clipboard timing")
            choice.tap()
            XCTAssertTrue(picker.waitForExistence(timeout: 5))
            XCTAssertTrue(picker.label.contains("On lock and app close") ||
                          (picker.value as? String)?.contains("On lock and app close") == true)
            if !pin.isHittable { app.swipeDown() }
        }
        pin.tap()
        let first = app.secureTextFields.element(boundBy: 0)
        let second = app.secureTextFields.element(boundBy: 1)
        first.tap()
        first.typeText("186251")
        second.tap()
        second.typeText("186251")
        let save = app.buttons["pin.save"]
        if !save.isHittable { app.swipeUp() }
        save.tap()
        let lock = app.buttons["Lock"].firstMatch
        XCTAssertTrue(lock.waitForExistence(timeout: 8))
        revealBelow(lock, in: app)
        lock.tap()
        return app
    }

    @MainActor
    func testShuffledPINAndClipboardTiming() {
        let app = lockTestApp(shuffled: true)
        let unlock = app.buttons["Unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 7))
        app.terminate()
        app.launch()
        XCTAssertTrue(unlock.waitForExistence(timeout: 12))
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        capture(app, "Shuffled PIN")
        let digits = (0...9).map { app.buttons["pin.digit.\($0)"].firstMatch }
        XCTAssertEqual(Set(digits.map { $0.frame.midX }).count, 3)
        XCTAssertEqual(Set(digits.map { $0.frame.midY }).count, 4)
        XCTAssertFalse(unlock.isEnabled)
        digits[0].tap()
        app.buttons["pin.clear"].tap()
        XCTAssertFalse(unlock.isEnabled)
        digits[3].tap()
        app.buttons["pin.backspace"].tap()
        XCTAssertFalse(unlock.isEnabled)
        for digit in [1, 8, 6, 2, 5, 1] { digits[digit].tap() }
        revealBelow(unlock, in: app)
        unlock.tap()
        XCTAssertTrue(app.buttons["drawer.open"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testPINLockAndRetry() {
        let app = lockTestApp(shuffled: false)
        let unlock = app.buttons["Unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 7))
        capture(app, "App lock")
        let input = app.secureTextFields.firstMatch
        input.tap()
        input.typeText("123123")
        unlock.tap()
        XCTAssertTrue(app.staticTexts["Incorrect PIN"].waitForExistence(timeout: 6))
        input.tap()
        input.typeText("186251")
        unlock.tap()
        XCTAssertTrue(app.buttons["drawer.open"].waitForExistence(timeout: 8))
        app.terminate()
        app.launch()
        XCTAssertTrue(unlock.waitForExistence(timeout: 12))
    }

    @MainActor
    func testDecoderWorksWithoutAWallet() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        finishWelcome(app)
        openDrawerItem("tools", in: app)
        let decoder = app.buttons["tools.Decoder"]
        XCTAssertTrue(decoder.waitForExistence(timeout: 5))
        decoder.tap()
        let input = app.textFields["Address, invoice, PSBT or transaction"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        input.tap()
        input.typeText("user@example.org")
        app.buttons["transaction.done"].tap()
        app.buttons["transaction.inspect"].tap()
        let result = app.staticTexts["https://example.org/.well-known/lnurlp/user"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Type, Lightning address"].exists)
        capture(app, "Decoded Lightning address")
        // The text occupies only the first line of the three-line field.
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.16)).tap()
        input.typeText("g")
        XCTAssertTrue(result.waitForNonExistence(timeout: 5))
        app.navigationBars.firstMatch.tap()
        app.buttons["Scan QR"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Camera unavailable"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["Import image"].firstMatch.exists)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertNotEqual(input.value as? String, "user@example.org")
    }

    @MainActor
    func testEveryLanguageUpdatesWelcomeWithoutRestart() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        let picker = app.buttons["picker.Language"]
        let start = app.buttons["welcome.continue"]
        XCTAssertTrue(picker.waitForExistence(timeout: 20))
        let choices = [
            ("Español", "Continuar"), ("Русский", "Продолжить"),
            ("Português (Brasil)", "Continuar"), ("Français", "Continuer"),
            ("Deutsch", "Weiter"), ("日本語", "続ける"), ("简体中文", "继续"),
            ("Bahasa Indonesia", "Lanjutkan"), ("English", "Continue"),
        ]
        for (name, label) in choices {
            picker.tap()
            let language = app.buttons[name]
            XCTAssertTrue(language.waitForExistence(timeout: 5), name)
            language.tap()
            XCTAssertTrue(start.wait(for: \.label, toEqual: label, timeout: 5), name)
            XCTAssertTrue(picker.label.contains(name) || (picker.value as? String)?.contains(name) == true, name)
            if ["Deutsch", "简体中文", "Português (Brasil)"].contains(name) {
                capture(app, "Welcome " + name)
            }
        }
        start.tap()
        XCTAssertTrue(app.buttons["wallet.generate"].waitForExistence(timeout: 6))
    }

    @MainActor
    func testLanguageSwitchAndRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        let language = app.buttons["picker.Language"]
        XCTAssertTrue(language.waitForExistence(timeout: 20))
        language.tap()
        let spanish = app.buttons["Español"]
        XCTAssertTrue(spanish.waitForExistence(timeout: 5))
        spanish.tap()
        XCTAssertTrue(app.staticTexts["Bienvenido a Ibis Wallet"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["welcome.continue"].label, "Continuar")
        capture(app, "Spanish welcome")
        app.buttons["welcome.continue"].tap()
        let generate = app.buttons["wallet.generate"]
        XCTAssertTrue(generate.waitForExistence(timeout: 6))
        XCTAssertTrue(generate.label.contains("Generar"))
        app.terminate()
        app.launch()
        XCTAssertTrue(generate.waitForExistence(timeout: 15))
        XCTAssertTrue(generate.label.contains("Generar"))
        app.buttons["drawer.open"].tap()
        let settings = app.buttons["drawer.Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertTrue(settings.isHittable)
        settings.tap()
        let appearance = app.buttons["settings.Appearance"].firstMatch
        XCTAssertTrue(appearance.waitForExistence(timeout: 6))
        XCTAssertTrue(appearance.label.contains("Apariencia"))
        appearance.tap()
        XCTAssertTrue(app.buttons["picker.Language"].waitForExistence(timeout: 5))
        capture(app, "Spanish settings")
    }

    @MainActor
    func testLargeTextWalletNavigation() {
        let app = importWallet(largeText: true)
        let total = app.buttons["balance.total"]
        XCTAssertTrue(total.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["tab.balance"].isSelected)
        XCTAssertTrue(app.buttons["Privacy mode"].isHittable)
        capture(app, "Large balance")
        let receive = app.buttons["tab.receive"]
        receive.tap()
        let address = app.staticTexts["bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"]
        XCTAssertTrue(address.waitForExistence(timeout: 6))
        XCTAssertTrue(receive.isSelected)
        revealBelow(address, in: app)
        capture(app, "Large receive")
        app.buttons["tab.send"].tap()
        let add = app.buttons["Add recipient"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        let tabBar = app.buttons["tab.send"]
        for _ in 0..<4 {
            if add.isHittable && add.frame.maxY <= tabBar.frame.minY { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertLessThanOrEqual(add.frame.maxY, tabBar.frame.minY)
        XCTAssertTrue(add.isHittable)
        capture(app, "Large send")
        add.tap()
        XCTAssertEqual(app.staticTexts.matching(identifier: "Recipient").count, 2)
    }

    @MainActor
    func testWelcomeAndWalletMenu() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ibis-isolated-ui-tests", UUID().uuidString]
        app.launch()
        let start = app.buttons["welcome.continue"]
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        let welcome = XCTAttachment(screenshot: app.screenshot())
        welcome.name = "Welcome"
        welcome.lifetime = .keepAlways
        add(welcome)
        start.tap()
        XCTAssertTrue(app.buttons["wallet.generate"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["wallet.import"].exists)
        app.buttons["drawer.open"].tap()
        XCTAssertTrue(app.buttons["drawer.tools"].waitForExistence(timeout: 4))
    }
}
