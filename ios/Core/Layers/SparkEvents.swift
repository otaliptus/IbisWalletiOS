import BreezSdkSpark

/// Avoid re-entering the SDK on its native callback stack. Callers enqueue a
/// coalesced cache refresh and discard callbacks from old wallet connections.
final class SparkEvents: EventListener {
    private let changed: @Sendable () -> Void

    init(changed: @escaping @Sendable () -> Void) { self.changed = changed }

    func onEvent(event: SdkEvent) async {
        if case .autoOptimization = event { return }
        changed()
    }
}
