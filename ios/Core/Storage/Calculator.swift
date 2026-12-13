import Foundation

/// The display can suppress leading zeros and insert thousands separators. Only
/// the keys typed since the last operator form a possible calculator code.
struct Calculator {
    private enum Operation: String {
        case add = "+", subtract = "−", multiply = "×", divide = "÷"

        func evaluate(_ a: Double, _ b: Double) -> Double {
            switch self {
            case .add: a + b
            case .subtract: a - b
            case .multiply: a * b
            case .divide: b == 0 ? .nan : a / b
            }
        }
    }

    private var plain = "0"
    private var typed = ""
    private var startsNewOperand = false
    private var first = 0.0
    private var operation: Operation?
    private var repeated: (Operation, Double)?

    private var value: Double { Double(plain) ?? 0 }
    var highlighted: String? { startsNewOperand ? operation?.rawValue : nil }

    func display(locale: Locale = .current) -> String {
        guard plain != "Error", !plain.contains("e") else { return plain }
        let parts = plain.components(separatedBy: ".")
        let integral = parts[0]
        let digits = integral.drop(while: { $0 == "-" })
        let chunks = stride(from: 0, to: digits.count, by: 3).map { offset in
            String(digits.dropLast(offset).suffix(3))
        }
        let sign = integral.hasPrefix("-") ? "-" : ""
        let whole = chunks.reversed().joined(separator: locale.groupingSeparator ?? ",")
        return parts.count == 2 ? sign + whole + (locale.decimalSeparator ?? ".") + parts[1] : sign + whole
    }

    /// Returns a candidate only when equals was pressed after nonempty input.
    mutating func press(_ key: String) -> String? {
        switch key {
        case "AC":
            self = Calculator()
        case "±":
            if plain != "0", plain != "Error" {
                plain = plain.hasPrefix("-") ? String(plain.dropFirst()) : "-" + plain
            }
        case "%":
            show(value / 100)
            typed = ""
        case "=":
            let candidate = typed
            if let operation {
                let second = value
                repeated = (operation, second)
                show(operation.evaluate(first, second))
                self.operation = nil
            } else if let (prior, second) = repeated {
                show(prior.evaluate(value, second))
            } else {
                startsNewOperand = true
            }
            typed = ""
            return candidate.nonempty
        default:
            if let next = Operation(rawValue: key) {
                if let operation, !startsNewOperand { show(operation.evaluate(first, value)) }
                first = value
                operation = next
                startsNewOperand = true
                typed = ""
                repeated = nil
            } else if key == "." || (key.count == 1 && key.isASCIIDigits) {
                append(key)
            }
        }
        return nil
    }

    private mutating func append(_ key: String) {
        if startsNewOperand {
            plain = "0"
            typed = ""
            startsNewOperand = false
        }
        // Keep one overflow character so long input can never match its PIN prefix.
        if typed.count <= 12 { typed += key }
        if key == ".", plain.contains(".") { return }
        guard plain.filter(\.isNumber).count < 12 else { return }
        if plain == "0", key != "." { plain = key }
        else { plain += key }
    }

    private mutating func show(_ number: Double) {
        startsNewOperand = true
        if !number.isFinite {
            plain = "Error"
        } else if let integer = Int64(exactly: number) {
            plain = String(integer)
        } else {
            plain = String(format: "%.10g", number)
        }
    }
}
