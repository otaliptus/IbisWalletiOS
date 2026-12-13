import Darwin
import Foundation
import Tor
import libtor

/// The wallet, connection probes and explorer can overlap. libtor permits only
/// one running instance, so each router keeps a lease until it disconnects.
actor TorPool {
    static let shared = TorPool(
        connect: { try await EmbeddedTor.shared.value.connect() },
        pause: { try? await EmbeddedTor.shared.value.pause() }
    )
    private let connect: @Sendable () async throws -> Route
    private let pause: @Sendable () async -> Void
    private var leases = Set<UUID>()
    private var readyRoute: Route?
    private var bootstrap: Task<Route, Error>?
    private var pausing: Task<Void, Never>?
    private var waiters = [UUID: (lease: UUID, reply: CheckedContinuation<Route, Error>)]()

    init(connect: @escaping @Sendable () async throws -> Route, pause: @escaping @Sendable () async -> Void) {
        self.connect = connect
        self.pause = pause
    }

    func route(for id: UUID) async throws -> Route {
        try Task.checkCancellation()
        leases.insert(id)
        if let readyRoute { return readyRoute }
        if bootstrap == nil {
            let task = Task { [pausing, connect] in
                await pausing?.value
                try Task.checkCancellation()
                return try await connect()
            }
            bootstrap = task
            Task {
                let result = await task.result
                self.finishBootstrap(task: task, result: result)
            }
        }
        let waitID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard leases.contains(id) else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let readyRoute {
                    continuation.resume(returning: readyRoute)
                    return
                }
                waiters[waitID] = (id, continuation)
            }
        } onCancel: {
            Task { await self.cancelWaiter(waitID) }
        }
    }

    private func finishBootstrap(task: Task<Route, Error>, result: Result<Route, Error>) {
        guard bootstrap == task else { return }
        let pending = waiters
        waiters.removeAll()
        switch result {
        case .success(let route):
            if leases.isEmpty {
                bootstrap = nil
                readyRoute = nil
                for entry in pending.values { entry.reply.resume(throwing: CancellationError()) }
            } else {
                readyRoute = route
                for entry in pending.values {
                    if leases.contains(entry.lease) { entry.reply.resume(returning: route) }
                    else { entry.reply.resume(throwing: CancellationError()) }
                }
            }
        case .failure(let error):
            bootstrap = nil
            readyRoute = nil
            for entry in pending.values { entry.reply.resume(throwing: error) }
        }
    }

    private func cancelWaiter(_ waitID: UUID) {
        guard let entry = waiters.removeValue(forKey: waitID) else { return }
        entry.reply.resume(throwing: CancellationError())
    }

    func release(_ id: UUID) async {
        for (waitID, entry) in waiters where entry.lease == id {
            waiters.removeValue(forKey: waitID)
            entry.reply.resume(throwing: CancellationError())
        }
        guard leases.remove(id) != nil, leases.isEmpty else { return }
        readyRoute = nil
        guard let pending = bootstrap else { return }
        bootstrap = nil
        pending.cancel()
        let prior = pausing
        let stop = Task { [pause] in
            await prior?.value
            _ = await pending.result
            await pause()
        }
        pausing = stop
        await stop.value
    }
}

/// Keep the entire argument vector alive while Tor uses it. swift-tor 0.1.1's
/// TorClient leaves the Swift buffer scope before tor_run_main reads argv.
final class EmbeddedTor: Sendable {
    // Re-entering tor_run_main can crash in native worker cleanup (Tor #23847).
    // Start once, initially offline. DisableNetwork closes all connections on idle.
    static let shared = Task { try await start() }
    private static let queue = DispatchQueue(label: "ibis.tor")
    let control: TorControlClient
    private let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
        control = TorControlClient(fileDescriptor: descriptor, preAuthenticated: true)
    }

    deinit { close(descriptor) }

    private static func start() async throws -> EmbeddedTor {
        try await withCheckedThrowingContinuation { ready in
            queue.async {
                let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: directory) }
                let args = ["tor", "--DataDirectory", directory.path, "--SocksPort", "auto",
                            "--DisableNetwork", "1", "--AvoidDiskWrites", "1"]
                var argv = args.map { strdup($0) }
                defer { argv.forEach { free($0) } }
                argv.withUnsafeMutableBufferPointer { buffer in
                    guard !buffer.contains(nil), let config = tor_main_configuration_new() else {
                        ready.resume(throwing: WalletError.network)
                        return
                    }
                    defer { tor_main_configuration_free(config) }
                    guard tor_main_configuration_set_command_line(config, Int32(buffer.count), buffer.baseAddress) == 0 else {
                        ready.resume(throwing: WalletError.network)
                        return
                    }
                    let fd = tor_main_configuration_setup_control_socket(config)
                    guard fd >= 0 else {
                        ready.resume(throwing: WalletError.network)
                        return
                    }
                    var enabled: Int32 = 1
                    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
                    ready.resume(returning: EmbeddedTor(descriptor: fd))
                    _ = tor_run_main(config)
                }
            }
        }
    }

    func connect() async throws -> Route {
        try await control.setConf(["DisableNetwork": "0"])
        let deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if try await control.getBootstrapStatus()?.isComplete == true {
                guard let listener = try await control.getInfo("net/listeners/socks") else { throw WalletError.network }
                let parts = listener.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).split(separator: ":")
                guard parts.count == 2, parts[0] == "127.0.0.1", let port = UInt16(parts[1]), port > 0 else {
                    throw WalletError.network
                }
                return Route(proxy: "127.0.0.1:\(port)")
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw WalletError.network
    }

    func pause() async throws {
        try await control.setConf(["DisableNetwork": "1"])
    }
}
