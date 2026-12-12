import XCTest
@testable import IbisKit

final class CalculatorTests: XCTestCase {
    private let locale = Locale(identifier: "en_US")

    func testLeadingZerosAndFullInputAreRetained() {
        var calculator = Calculator()
        XCTAssertEqual(calculator.type("001234="), "001234")
        XCTAssertEqual(calculator.display(locale: locale), "1,234")
        XCTAssertEqual(calculator.type("+00001="), "00001")
        XCTAssertEqual(calculator.display(locale: locale), "1,235")
        XCTAssertNil(calculator.press("="))
        XCTAssertEqual(calculator.display(locale: locale), "1,236")
        XCTAssertNil(calculator.press("AC"))
        XCTAssertNil(calculator.press("="))
        XCTAssertEqual(calculator.type("1234567890123="), "1234567890123")
        XCTAssertEqual(calculator.display(locale: locale), "123,456,789,012")
    }

    func testChainingAndDecimalMath() {
        var calculator = Calculator()
        XCTAssertNil(calculator.type("8+"))
        XCTAssertEqual(calculator.highlighted, "+")
        XCTAssertNil(calculator.type("2×"))
        XCTAssertEqual(calculator.display(locale: locale), "10")
        XCTAssertEqual(calculator.type("5="), "5")
        XCTAssertEqual(calculator.display(locale: locale), "50")
        XCTAssertNil(calculator.type("±%"))
        XCTAssertEqual(calculator.display(locale: locale), "-0.5")
        XCTAssertEqual(calculator.display(locale: Locale(identifier: "de_DE")), "-0,5")
        XCTAssertNil(calculator.press("AC"))
        XCTAssertEqual(calculator.type(".5−0.25="), "0.25")
        XCTAssertEqual(calculator.display(locale: locale), "0.25")
        XCTAssertNil(calculator.press("="))
        XCTAssertEqual(calculator.display(locale: locale), "0")
    }

    func testEmptyEqualsAndPercentageNeverCheckCodes() {
        var calculator = Calculator()
        XCTAssertNil(calculator.press("="))
        XCTAssertNil(calculator.type("10÷="))
        XCTAssertEqual(calculator.display(locale: locale), "1")
        XCTAssertNil(calculator.press("AC"))
        XCTAssertNil(calculator.type("3500%="))
        XCTAssertEqual(calculator.display(locale: locale), "35")
        XCTAssertEqual(calculator.type("÷0="), "0")
        XCTAssertEqual(calculator.display(locale: locale), "Error")
        XCTAssertNil(calculator.type("123"))
        XCTAssertEqual(calculator.display(locale: locale), "123")
    }
}

private extension Calculator {
    mutating func type(_ keys: String) -> String? {
        var candidate: String?
        for key in keys { candidate = press(String(key)) }
        return candidate
    }
}
