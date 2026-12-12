#if DEBUG && targetEnvironment(simulator)
import SwiftUI
@testable import IbisKit

/// Simulator-only fixture host. It cannot open the wallet app's vault.
@main
struct StoryboardApp: App {
    @StateObject private var book = ScreenBook()

    var body: some Scene {
        WindowGroup {
            ZStack {
                Ibis.background.ignoresSafeArea()
                book.page.id(book.frame)
            }
            .environmentObject(book.model)
            .foregroundStyle(Ibis.primary)
            .tint(Ibis.amber)
            .font(Ibis.font(16))
            .preferredColorScheme(.dark)
            .allowsHitTesting(false)
            .task { await book.render() }
        }
    }
}

private final class FixtureKeys: KeyStorage {
    private var values = [String: Data]()
    func get(_ id: String, reason: String?) throws -> Data? { values[id] }
    func put(_ bytes: Data, id: String, biometric: Bool) throws { values[id] = bytes }
    func delete(_ id: String?) throws {
        if let id { values[id] = nil } else { values.removeAll() }
    }
}

@MainActor
final class ScreenBook: ObservableObject {
    @Published private(set) var page = AnyView(EmptyView())
    @Published private(set) var frame = ""
    let model = WalletModel(vault: Vault(
        directory: URL.temporaryDirectory.appending(component: UUID().uuidString), keys: FixtureKeys()
    ))
    private let folder = URL.documentsDirectory.appending(component: "frames")
    private var started = false

    func render() async {
        guard !started else { return }
        started = true
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            await model.start()
            await model.finishWelcome()
            // Published BIP39 example, used only in this disposable process.
            let words = try RecoveryPhrase(String(repeating: "abandon ", count: 11) + "about")
            let wallet = try WalletRecord(name: "Test wallet", source: .fromWords(words, type: .segwit))
            try await model.add(wallet)
            try await basics(wallet)
            try await account(wallet)
            try await transactions()
            try await networks()
            try await node()
            try await coordinatorExample(words)
            try await biometricExample()
            try await model.vault.erase()
            try "complete".write(to: folder.appending(component: "status"), atomically: true, encoding: .utf8)
        } catch {
            try? "Capture failed on \(frame): \(error)".write(
                to: folder.appending(component: "status"), atomically: true, encoding: .utf8
            )
        }
    }

    /// Show secondary pages with the navigation bar and back button used by the app.
    func detail<V: View>(_ name: String, _ screen: V) async throws {
        let stack = NavigationStack(path: .constant([name])) {
            Color.clear.navigationDestination(for: String.self) { _ in screen }
        }
        try await show(name, stack)
    }

    func show<V: View>(_ name: String, _ screen: V) async throws {
        page = AnyView(screen)
        frame = name
        try await Task.sleep(for: .milliseconds(520))
        try await capture(name)
    }

    private func capture(_ name: String) async throws {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else {
            throw CocoaError(.fileNoSuchFile)
        }
        window.layoutIfNeeded()
        try writeFrame(name, in: window)
        // Capture below-the-fold controls as separate frames, preserving the
        // navigation bar and tab bar. Skip text editors and horizontal lists.
        guard let scroll = window.verticalPage else { return }
        let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        let stride = scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom
        guard stride > 180 else { return }
        for index in 2...6 where bottom - scroll.contentOffset.y > 18 {
            scroll.setContentOffset(.init(x: 0, y: min(bottom, scroll.contentOffset.y + stride - 36)), animated: false)
            try await Task.sleep(for: .milliseconds(130))
            try writeFrame(name + "-\(index)", in: window)
        }
    }

    private func writeFrame(_ name: String, in window: UIWindow) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        var rendered = false
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            rendered = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard rendered, let png = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: folder.appending(component: name + ".png"), options: .atomic)
    }
}

private extension UIView {
    var verticalPage: UIScrollView? {
        guard !isHidden, alpha > 0 else { return nil }
        if let page = self as? UIScrollView,
           page.bounds.height > 260, page.contentSize.height > page.bounds.height { return page }
        for subview in subviews.reversed() {
            if let result = subview.verticalPage { return result }
        }
        return nil
    }
}
#endif
