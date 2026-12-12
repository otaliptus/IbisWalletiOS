import Foundation

/// A snapshot of the active network, excluding addresses and network names.
enum SparkRoute: Equatable, Sendable {
    case unavailable
    case connected(interfaces: Set<Int>, expensive: Bool, constrained: Bool)
}

/// Only a change to an already loaded connection triggers automatic recovery.
/// Use monotonic time so clock corrections cannot reset the throttle.
struct SparkReconnectPolicy {
    typealias Instant = ContinuousClock.Instant

    private var route: SparkRoute?
    private(set) var deadline: Instant?
    private(set) var lastAttempt: Instant?
    private(set) var misses = 0

    init(lastAttempt: Instant? = nil) {
        self.lastAttempt = lastAttempt
    }

    private func ready(at now: Instant) -> Bool {
        guard let lastAttempt else { return true }
        return now >= lastAttempt + .seconds(5)
    }

    mutating func update(_ next: SparkRoute, at now: Instant) {
        guard next != route else { return }
        let initial = route == nil
        route = next
        deadline = nil
        if !initial, next != .unavailable, ready(at: now) {
            deadline = now + .seconds(2)
        }
    }

    mutating func begin(forced: Bool, at now: Instant) -> Bool {
        guard route != .unavailable, ready(at: now) else { return false }
        if !forced {
            guard let deadline, now >= deadline else { return false }
        }
        deadline = nil
        lastAttempt = now
        return true
    }

    /// An explicit refresh gets one recovery attempt. A quiet wallet gets
    /// three chances to catch up without replacing its native SDK handle.
    mutating func refreshed(success: Bool, explicit: Bool) -> Bool {
        if success { misses = 0; return false }
        misses = min(misses + 1, 3)
        return explicit || misses >= 3
    }

    var heartbeat: Duration { .seconds(misses == 0 ? 60 : 15) }
}
