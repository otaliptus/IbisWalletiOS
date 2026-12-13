import Foundation

/// A short-lived socket for one provider exchange. The connection uses the
/// same redirect and Tor rules as WalletHTTP, with a bound on each reply.
struct WalletSocket {
    typealias Factory = (URL, Route) throws -> WalletSocket
    private let session: URLSession
    private let task: URLSessionWebSocketTask

    init(_ url: URL, _ route: Route) throws {
        try route.validate(url, websocket: true)
        session = URLSession(configuration: try route.sessionConfiguration(),
                             delegate: WalletHTTP(route: route), delegateQueue: nil)
        task = session.webSocketTask(with: url)
    }

    func run<Output>(limit: Int, timeout: Duration, _ exchange: () async throws -> Output) async throws -> Output {
        defer {
            task.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }
        try Task.checkCancellation()
        task.maximumMessageSize = limit
        task.resume()
        let deadline = Task {
            try await Task.sleep(for: timeout)
            task.cancel(with: .goingAway, reason: nil)
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler(operation: exchange) {
            task.cancel(with: .goingAway, reason: nil)
        }
    }

    func send(_ text: String) async throws {
        try Task.checkCancellation()
        try await task.send(.string(text))
    }

    func receive() async throws -> Data {
        try Task.checkCancellation()
        switch try await task.receive() {
        case .data(let data): return data
        case .string(let text): return Data(text.utf8)
        @unknown default: throw WalletError.invalidRequest
        }
    }
}
