#if os(iOS)
import SwiftUI
import UIKit

@MainActor
enum Ibis {
    private(set) static var language = WalletLanguage.english
    private(set) static var localization: Bundle?
    static var theme = Theme.dark
    static var face = Typeface.system

    static func apply(_ prefs: Preferences) {
        let selection = WalletLanguage(stored: prefs.language)
        if language != selection {
            language = selection
            localization = selection == .english ? nil : selection.bundle
        }
        face = prefs.typeface
        theme = prefs.theme
    }

    static var background: Color { theme == .amoled ? .black : Color(rgb: 0x0d1117) }
    static var surface: Color { theme == .amoled ? .black : Color(rgb: 0x161b22) }
    static var field: Color { theme == .amoled ? Color(rgb: 0x111111) : Color(rgb: 0x21262d) }
    static var card: Color { theme == .amoled ? .black : Color(rgb: 0x1c2128) }
    static let orange = Color(rgb: 0xcd7f32)
    static let amber = Color(rgb: 0xe09530)
    static let primary = Color(rgb: 0xf0f6fc)
    static let muted = Color(rgb: 0xa2acb8)
    static let border = Color(rgb: 0x676767).opacity(0.55)
    static let green = Color(rgb: 0x42bc7a)
    static let red = Color(rgb: 0xec6a68)

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        // Keep the hierarchy when the user changes Dynamic Type, including
        // the two bundled typefaces.
        let style: Font.TextStyle
        switch size {
        case ...13: style = .footnote
        case ...15: style = .subheadline
        case ...16: style = .callout
        case ...18: style = .body
        case ...20: style = .title3
        case ...24: style = .title2
        case ...30: style = .title
        default: style = .largeTitle
        }
        let heavy = weight == .semibold || weight == .bold || weight == .heavy
        switch face {
        case .system: return .system(style, weight: weight)
        case .atkinson: return .custom("AtkinsonHyperlegible-" + (heavy ? "Bold" : "Regular"), size: size, relativeTo: style)
        case .openRunde:
            let name = weight == .bold ? "Bold" : heavy ? "Semibold" : weight == .medium ? "Medium" : "Regular"
            return .custom("OpenRunde-" + name, size: size, relativeTo: style)
        }
    }
}

@MainActor func tr(_ text: String) -> String {
    Ibis.localization?.localizedString(forKey: text, value: text, table: nil) ?? text
}

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

extension PaymentRail {
    @MainActor var tint: Color {
        switch self {
        case .bitcoin: Ibis.amber
        case .lightning: Color(rgb: 0xeeb311)
        case .liquid: Color(rgb: 0x58aea3)
        case .spark: Color(rgb: 0xb96bdd)
        case .ark: Color(rgb: 0xd87970)
        }
    }
    var symbol: String {
        switch self {
        case .bitcoin: "bitcoinsign.circle.fill"
        case .liquid: "drop.fill"
        case .lightning: "bolt.fill"
        case .spark: "sparkle"
        case .ark: "sailboat.fill"
        }
    }
}

struct ActionStyle: ButtonStyle {
    var filled = true
    var destructive = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let color = destructive ? Ibis.red : Ibis.orange
        configuration.label
            .font(Ibis.font(16, .semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(filled ? Color.black : (destructive ? Ibis.red : Ibis.primary))
            .background(filled ? color : Ibis.field, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(filled ? .clear : Ibis.border))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.42)
            .contentShape(Rectangle())
    }
}

struct Panel<Content: View>: View {
    var title: String?
    @ViewBuilder var content: () -> Content

    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(tr(title)).font(Ibis.font(16, .semibold)).foregroundStyle(Ibis.amber)
                    .accessibilityAddTraits(.isHeader)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Ibis.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Ibis.border, lineWidth: 0.7))
    }
}

struct Page<Content: View>: View {
    var title: String
    @ViewBuilder var content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content() }
                .frame(maxWidth: 640)
                .padding(16)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Ibis.background)
        .navigationTitle(tr(title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Ibis.surface, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }
}

struct Hint: View {
    let message: String
    var color: Color
    init(_ message: String, color: Color? = nil) {
        self.message = message
        self.color = color ?? Ibis.muted
    }
    var body: some View {
        Text(tr(message)).font(Ibis.font(14)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

/// Keep paired actions and values together even at accessibility sizes.
struct AdaptiveRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    var spacing: CGFloat = 12
    @ViewBuilder var content: (Bool) -> Content

    var body: some View {
        let stack = size.isAccessibilitySize
        let layout = stack ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
                           : AnyLayout(HStackLayout(spacing: spacing))
        layout { content(stack) }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LabeledPicker<Selection: Hashable, Content: View>: View {
    private let title: String
    @Binding var selection: Selection
    @ViewBuilder var content: () -> Content

    init(_ title: String, selection: Binding<Selection>, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self._selection = selection
        self.content = content
    }

    var body: some View {
        AdaptiveRow(spacing: 4) { stacked in
            Text(tr(title)).foregroundStyle(Ibis.muted).font(Ibis.font(14))
            if !stacked { Spacer(minLength: 4) }
            // Let the menu announce its selected option. Overriding its label
            // with the field title hides the current selection from VoiceOver.
            Picker(tr(title), selection: $selection, content: content).labelsHidden().pickerStyle(.menu)
                .accessibilityIdentifier("picker." + title)
        }.frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
    }
}

struct MenuRow: View {
    let title: String
    let icon: String
    var detail: String?
    var trailing = true

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(Ibis.amber).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(tr(title)).font(Ibis.font(16, .medium)).foregroundStyle(Ibis.primary)
                if let detail { Hint(detail) }
            }
            Spacer(minLength: 4)
            if trailing { Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ibis.muted) }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

@MainActor
enum IbisClipboard {
    private static var lastChange: Int?

    @discardableResult
    static func copy(_ text: String, sensitive: Bool) -> Int {
        let board = UIPasteboard.general
        board.setItems([["public.utf8-plain-text": text]],
                       options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(sensitive ? 60 : 300)])
        let change = board.changeCount
        lastChange = change
        return change
    }

    static func clear(ifCurrent change: Int? = nil) {
        if let change, change != lastChange { return }
        let board = UIPasteboard.general
        if board.changeCount == lastChange { board.items = [] }
        lastChange = nil
    }
}

extension View {
    func copyFeedback(_ visible: Binding<Bool>, seconds: Int = 3) -> some View {
        task(id: visible.wrappedValue) {
            guard visible.wrappedValue else { return }
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { visible.wrappedValue = false }
        }
    }
}

/// Addresses and descriptors must never gain punctuation when a line wraps.
struct VerbatimText: UIViewRepresentable {
    let value: String
    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakMode = .byCharWrapping
        label.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 14, weight: .regular))
        label.adjustsFontForContentSizeCategory = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.text = value
        label.accessibilityLabel = value
        label.textColor = UIColor(Ibis.primary)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    }
}

struct CopyText: View {
    let text: String
    var sensitive = false
    @State private var copied = false

    var body: some View {
        HStack(alignment: .center) {
            VerbatimText(value: text)
                .frame(maxWidth: .infinity, alignment: .leading).privacySensitive()
            Button {
                IbisClipboard.copy(text, sensitive: sensitive)
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 38, height: 44)
            }.accessibilityLabel(tr("Copy")).copyFeedback($copied, seconds: 2)
        }.padding(.horizontal, 10).padding(.vertical, 5)
            .background(Ibis.field, in: RoundedRectangle(cornerRadius: 8))
    }
}
#endif
