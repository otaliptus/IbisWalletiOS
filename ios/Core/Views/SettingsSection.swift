#if os(iOS)
import SwiftUI

enum SettingsSection: String {
    case appearance = "Appearance"
    case transactions = "Transactions"
    case connectivity = "Connectivity"
    case services = "External Services"
}

struct SettingsCard<Content: View>: View {
    @EnvironmentObject private var model: WalletModel
    let section: SettingsSection
    let icon: String
    @ViewBuilder let content: () -> Content

    init(_ section: SettingsSection, icon: String, @ViewBuilder content: @escaping () -> Content) {
        self.section = section
        self.icon = icon
        self.content = content
    }

    var body: some View {
        let expanded = model.expandedSettings.contains(section)
        Panel {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if expanded { model.expandedSettings.remove(section) }
                    else { model.expandedSettings.insert(section) }
                }
            } label: {
                HStack {
                    Label(tr(section.rawValue), systemImage: icon)
                        .font(Ibis.font(16, .semibold))
                    Spacer()
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.subheadline)
                }
                .foregroundStyle(expanded ? Ibis.amber : Ibis.primary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(tr(section.rawValue))
            .accessibilityAddTraits(expanded ? .isSelected : [])
            .accessibilityIdentifier("settings." + section.rawValue)
            if expanded { content() }
        }
    }
}

struct DustThresholdPicker: View {
    @Environment(\.locale) private var locale
    @Binding var limit: UInt64
    @State private var draft: String?
    @FocusState private var editing: Bool

    private var selection: Binding<UInt64> {
        Binding(get: {
            draft == nil && CoinPolicy.dustPresets.contains(limit) ? limit : 0
        }, set: { amount in
            if amount == 0 { draft = "" }
            else { limit = amount; draft = nil }
        })
    }

    var body: some View {
        LabeledPicker("Dust threshold", selection: selection) {
            ForEach(CoinPolicy.dustPresets, id: \.self) { value in
                Text(verbatim: "\(value) sats").tag(value)
            }
            Text(tr("Custom")).tag(UInt64.zero)
        }
        if selection.wrappedValue == 0 {
            let value = draft ?? String(limit)
            let amount = CoinPolicy.customDustLimit(value)
            HStack(alignment: .bottom) {
                let maximum = CoinPolicy.dustRange.upperBound.formatted(.number.locale(locale))
                Field("1–\(maximum) sats", Binding(get: { draft ?? String(limit) }, set: { draft = $0 }),
                      keyboard: .numberPad)
                    .focused($editing)
                    .accessibilityIdentifier("dust.value")
                Button(tr("Save")) {
                    if let amount { limit = amount; draft = nil; editing = false }
                }.disabled(amount == nil).frame(minHeight: 46).accessibilityIdentifier("dust.save")
            }
            if !value.isEmpty && amount == nil { Hint("Enter a valid amount.", color: Ibis.red) }
        }
    }
}
#endif
