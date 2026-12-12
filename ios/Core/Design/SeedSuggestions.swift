#if os(iOS)
import SwiftUI

/// The secure text field keeps its system keyboard. This accessory supplies
/// local BIP39 completions without enabling system text prediction.
final class SeedWordBar: UIInputView {
    private let words = UIStackView()
    private var displayed = [String]()

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 46), inputViewStyle: .keyboard)
        autoresizingMask = [.flexibleWidth]
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        addSubview(scroll)
        words.translatesAutoresizingMaskIntoConstraints = false
        words.spacing = 6
        scroll.addSubview(words)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            words.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            words.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            words.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            words.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            words.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private static func completion(_ field: UITextField) -> SeedWordCompletion? {
        guard field.isFirstResponder, let caret = field.selectedTextRange, caret.isEmpty,
              let source = field.text else { return nil }
        let offset = field.offset(from: field.beginningOfDocument, to: caret.start)
        return SeedWordCompletion(source, cursor: offset)
    }

    func refresh(_ field: UITextField) {
        let options = Self.completion(field)?.suggestions ?? []
        guard displayed != options else { return }
        displayed = options
        for button in words.arrangedSubviews { button.removeFromSuperview() }
        for word in options {
            let action = UIAction(title: word) { [weak field] _ in
                guard let field, let result = Self.completion(field)?.complete(word) else { return }
                field.text = result.text
                if let caret = field.position(from: field.beginningOfDocument, offset: result.cursor) {
                    field.selectedTextRange = field.textRange(from: caret, to: caret)
                }
                field.sendActions(for: .editingChanged)
            }
            var configuration = UIButton.Configuration.tinted()
            configuration.baseForegroundColor = UIColor(Ibis.amber)
            let button = UIButton(configuration: configuration, primaryAction: action)
            button.accessibilityIdentifier = "seed.suggest." + word
            words.addArrangedSubview(button)
        }
    }
}

/// Visible multiline entry uses SwiftUI selection and the same completion
/// rules as the secure single-line field.
struct VisibleSeedSuggestions: View {
    @Binding var text: String
    @Binding var selection: TextSelection?

    var body: some View {
        if let completion {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(completion.suggestions, id: \.self) { word in
                        Button {
                            guard completion.source == text, let result = completion.complete(word) else { return }
                            text = result.text
                            selection = TextSelection(insertionPoint: String.Index(utf16Offset: result.cursor, in: text))
                        } label: { Text(verbatim: word).frame(minHeight: 30) }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("seed.suggest." + word)
                    }
                }
            }
        }
    }

    private var completion: SeedWordCompletion? {
        guard case .selection(let range) = selection?.indices, range.isEmpty,
              range.lowerBound <= text.endIndex, let index = range.lowerBound.samePosition(in: text.utf16) else {
            return nil
        }
        let cursor = text.utf16.distance(from: text.utf16.startIndex, to: index)
        return SeedWordCompletion(text, cursor: cursor)
    }
}
#endif
