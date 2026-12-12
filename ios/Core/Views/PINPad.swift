#if os(iOS)
import SwiftUI

/// Keep the same positions throughout one unlock or confirmation, including
/// a failed attempt. Shuffling happens once per new screen.
struct PINPad: View {
    let title: String
    @Binding var value: String
    let onClear: (() -> Void)?
    @State private var digits: [Int]

    init(title: String, value: Binding<String>, shuffled: Bool, onClear: (() -> Void)? = nil) {
        self.title = title
        _value = value
        self.onClear = onClear
        let standard = Array(1...9) + [0]
        _digits = State(initialValue: shuffled ? standard.shuffled() : standard)
    }

    var body: some View {
        VStack(spacing: 10) {
            Text(tr(title)).font(Ibis.font(16, .medium))
            Text(verbatim: String(repeating: "•", count: value.count))
                .font(.title2.monospaced())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(minHeight: 28)
                .privacySensitive()
                .accessibilityIdentifier("pin.mask")
            Grid(horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(0..<3, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { column in
                            digit(digits[3 * row + column])
                        }
                    }
                }
                GridRow {
                    Button { value = ""; onClear?() } label: {
                        Text(verbatim: "C")
                            .font(Ibis.font(22, .medium))
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                    }
                        .accessibilityLabel(tr("Clear"))
                        .accessibilityIdentifier("pin.clear")
                        .disabled(value.isEmpty && onClear == nil)
                    digit(digits[9])
                    Button { if !value.isEmpty { value.removeLast() } } label: { key("delete.left") }
                        .accessibilityLabel(tr("Backspace"))
                        .accessibilityIdentifier("pin.backspace")
                        .disabled(value.isEmpty)
                }
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: 330)
    }

    private func digit(_ number: Int) -> some View {
        Button {
            if value.count < 12 { value.append(String(number)) }
        } label: {
            Text(verbatim: String(number))
                .font(Ibis.font(23, .semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Ibis.field, in: RoundedRectangle(cornerRadius: 10))
        }
        .disabled(value.count >= 12)
        .accessibilityIdentifier("pin.digit.\(number)")
    }

    private func key(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title3)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
    }
}
#endif
