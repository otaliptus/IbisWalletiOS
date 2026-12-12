#if os(iOS)
import SwiftUI

struct Field: View {
    let title: String
    @Binding var text: String
    var secret: Bool
    var keyboard: UIKeyboardType
    var multiline: Bool
    var seedWords: Bool
    @State private var selection: TextSelection?
    @ScaledMetric(relativeTo: .callout) private var secureFieldHeight = 22.0
    @FocusState private var focused: Bool

    init(_ title: String, _ text: Binding<String>, secret: Bool = false,
         keyboard: UIKeyboardType = .default, multiline: Bool = false, seedWords: Bool = false) {
        self.title = title
        _text = text
        self.secret = secret
        self.keyboard = keyboard
        self.multiline = multiline
        self.seedWords = seedWords
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr(title)).font(Ibis.font(13, .medium)).foregroundStyle(Ibis.muted)
                .accessibilityHidden(true)
            Group {
                if secret {
                    SecretInput(title: tr(title), text: $text, keyboard: keyboard, seedWords: seedWords)
                        .frame(height: secureFieldHeight)
                        .id(seedWords)
                } else if seedWords {
                    TextField("", text: $text, selection: $selection, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($focused)
                        .privacySensitive()
                } else {
                    TextField("", text: $text, axis: multiline ? .vertical : .horizontal)
                        .lineLimit(multiline ? 3...8 : 1...1)
                }
            }
            .font(Ibis.font(16))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(keyboard)
            .padding(12)
            .frame(minHeight: 46)
            .background(Ibis.field, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Ibis.border, lineWidth: 0.7))
            .accessibilityLabel(tr(title))
            if seedWords && !secret && focused {
                VisibleSeedSuggestions(text: $text, selection: $selection)
                    .privacySensitive()
            }
        }
    }
}

/// Keep UIKit's secure keyboard and preserve the insertion point across SwiftUI updates.
private struct SecretInput: UIViewRepresentable {
    let title: String
    @Binding var text: String
    var keyboard: UIKeyboardType
    let seedWords: Bool

    func makeCoordinator() -> Coordinator { Coordinator(value: $text) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.isSecureTextEntry = true
        field.font = .preferredFont(forTextStyle: .callout)
        field.adjustsFontForContentSizeCategory = true
        if seedWords { field.inputAccessoryView = SeedWordBar() }
        field.textContentType = .oneTimeCode
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.smartInsertDeleteType = .no
        field.clearsOnBeginEditing = false
        field.clearsOnInsertion = false
        field.keyboardType = keyboard
        field.returnKeyType = .done
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.edit(_:)), for: .editingChanged)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        field.placeholder = title
        field.accessibilityLabel = title
        context.coordinator.value = $text
        if field.text != text { field.text = text }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var value: Binding<String>
        init(value: Binding<String>) { self.value = value }
        @objc func edit(_ field: UITextField) {
            value.wrappedValue = field.text ?? ""
            refreshSuggestions(field)
        }

        func textFieldDidBeginEditing(_ field: UITextField) { refreshSuggestions(field) }
        func textFieldDidChangeSelection(_ field: UITextField) { refreshSuggestions(field) }
        func textFieldDidEndEditing(_ field: UITextField) { refreshSuggestions(field) }

        private func refreshSuggestions(_ field: UITextField) {
            (field.inputAccessoryView as? SeedWordBar)?.refresh(field)
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool { field.resignFirstResponder(); return true }
    }
}
#endif
