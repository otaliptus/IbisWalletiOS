#if os(iOS)
import SwiftUI
import UIKit

/// Cover the whole application scene, including modals, before iOS takes its switcher snapshot.
@MainActor
final class PrivacyScreen: ObservableObject {
    private var cover: UIWindow?

    func update(active: Bool) {
        if active {
            cover?.isHidden = true
            cover = nil
            return
        }
        guard cover == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState != .unattached }) else { return }
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view.backgroundColor = .black
        controller.view.accessibilityElementsHidden = true
        window.windowLevel = .alert + 1
        window.rootViewController = controller
        window.isUserInteractionEnabled = false
        window.isHidden = false
        cover = window
    }
}
#endif
