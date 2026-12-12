#if os(iOS)
import SwiftUI

struct CalculatorView: View {
    @EnvironmentObject private var model: WalletModel
    @Environment(\.scenePhase) private var scene
    @State private var calculator = Calculator()
    @State private var revision = UUID()
    private let keys = [["AC", "±", "%", "÷"], ["7", "8", "9", "×"], ["4", "5", "6", "−"],
                        ["1", "2", "3", "+"], ["0", ".", "="]]

    var body: some View {
        GeometryReader { proxy in
            let spacing: CGFloat = proxy.size.height < 500 ? 6 : 12
            let width = min(90, (proxy.size.width - 5 * spacing) / 4)
            let height = min(width, (proxy.size.height - 64 - 6 * spacing) / 5)
            VStack(spacing: spacing) {
                Spacer(minLength: 0)
                Text(verbatim: calculator.display())
                    .font(.system(size: min(78, height), weight: .light))
                    .lineLimit(1).minimumScaleFactor(0.35)
                    .frame(width: 4 * width + 2 * spacing, alignment: .trailing)
                    .accessibilityIdentifier("calculator.result")
                ForEach(keys, id: \.self) { row in
                    HStack(spacing: spacing) {
                        ForEach(row, id: \.self) { key in
                            let top = row.first == "AC" && key != "÷"
                            let active = key == calculator.highlighted
                            let color = top ? Color.gray : row.last == key ? .orange : .white.opacity(0.2)
                            Button { tap(key) } label: {
                                Text(verbatim: key == "." ? Locale.current.decimalSeparator ?? "." : key)
                                    .font(.system(size: min(34, height * 0.52), weight: .medium))
                                    .frame(width: key == "0" ? 2 * width + spacing : width, height: height)
                                    .foregroundStyle(active ? Color.orange : top ? .black : .white)
                                    .background(active ? .white : color, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("calculator." + key)
                        }
                    }
                }
            }
            .padding(.bottom, spacing)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .onChange(of: scene) { _, value in
            if value == .background {
                revision = UUID()
                calculator = Calculator()
            }
        }
    }

    private func tap(_ key: String) {
        revision = UUID()
        guard let candidate = calculator.press(key) else { return }
        let request = revision
        Task {
            do {
                let accepted = try await model.vault.checkCloak(candidate)
                guard accepted, revision == request, scene == .active, model.phase == .calculator else { return }
                await model.start(skipCloak: true)
            } catch is Vault.Erased {
                await model.afterErase()
            } catch {
                // Storage errors leave the calculator usable and the vault closed.
            }
        }
    }
}
#endif
