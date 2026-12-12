import XCTest
@testable import IbisKit

final class LocalizationTests: XCTestCase {
    func testEveryCompiledLanguageContainsSharedAndPlatformCopy() throws {
        let translations = ["Continue", "Continuar", "Continuar", "Продолжить", "Continuer", "Weiter", "続ける", "继续", "Lanjutkan"]
        XCTAssertEqual(translations.count, WalletLanguage.allCases.count)
        for (language, expected) in zip(WalletLanguage.allCases, translations) {
            let bundle = try XCTUnwrap(language.bundle, language.name)
            XCTAssertEqual(bundle.localizedString(forKey: "Continue", value: nil, table: nil), expected)
            let label = bundle.localizedString(forKey: "Appearance", value: nil, table: nil)
            XCTAssertEqual(label == "Appearance", language == .english, language.name)
            XCTAssertEqual(WalletLanguage(stored: language.resource), language)
            let value = WalletBackup.parseSettings(["appLocale": language.resource], servers: [:])
            XCTAssertEqual(value.language, language.rawValue)
            XCTAssertEqual(WalletBackup.settingsObject(value)["appLocale"] as? String, language.rawValue)
        }
    }

    func testFormattingFollowsAppLanguageAndKeepsProtocolValuesStable() {
        var settings = Preferences()
        settings.language = "es"
        settings.dateStyle = .dayFirst
        XCTAssertEqual(settings.dateExample(.dayFirst), "28/03/26")
        XCTAssertEqual(settings.dateExample(.yearFirst), "2026/03/28")
        XCTAssertEqual(settings.dateExample(.monthFirst), "03/28/26")
        XCTAssertTrue(settings.dateExample(.long).contains("marzo"))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(settings.displayDate(date).hasSuffix("/11/23"))
        XCTAssertTrue(settings.displayDate(date, time: true).contains(" · "))
        XCTAssertTrue(settings.displayPercent(0.001).contains("0,1"))
        settings.dateStyle = .long
        XCTAssertTrue(settings.displayDate(date).contains("noviembre"))
        settings.language = "en"
        XCTAssertTrue(settings.displayDate(date).contains("November"))
        XCTAssertEqual(settings.displayPercent(0.001), "0.1%")
        XCTAssertEqual(AmountUnit.bitcoin.format(100_000), "0.001")
    }

    func testLocaleFallback() {
        for tag in ["", "invalid", "unknown", "../Resources"] {
            XCTAssertEqual(WalletLanguage(stored: tag), .english)
        }
        XCTAssertEqual(WalletLanguage(stored: "pt_BR"), .portuguese)
        XCTAssertEqual(WalletLanguage(stored: "zh-Hans"), .chinese)
        XCTAssertEqual(WalletLanguage(stored: "id"), .indonesian)
    }
}
