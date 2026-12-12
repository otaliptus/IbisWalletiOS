import Network
import XCTest
@testable import IbisKit

/// A loopback-only server to exercise the real URLSession transports. All
/// handlers run on the same queue. Nothing is bound to the LAN.
final class LocalService: @unchecked Sendable {
    struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data

        init?(_ bytes: Data) throws {
            let divider = Data("\r\n\r\n".utf8)
            guard let end = bytes.range(of: divider) else { return nil }
            let lines = String(decoding: bytes[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let command = lines[0].split(separator: " ")
            guard command.count == 3 else { throw WalletError.invalidRequest }
            method = String(command[0])
            path = String(command[1])
            var fields = [String: String]()
            for line in lines.dropFirst() {
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { throw WalletError.invalidRequest }
                fields[parts[0].lowercased()] = String(parts[1]).trimmed
            }
            headers = fields
            guard let count = Int(fields["content-length"] ?? "0"), (0...128_000).contains(count) else {
                throw WalletError.invalidRequest
            }
            guard bytes.count - end.upperBound >= count else { return nil }
            body = Data(bytes[end.upperBound...].prefix(count))
        }
    }

    struct Reply {
        var status = "200 OK"
        var headers = [String: String]()
        var data = Data()

        static func json(_ value: JSONObject) throws -> Self { try Self(data: JSON.encode(value)) }

        var bytes: Data {
            var text = "HTTP/1.1 \(status)\r\nContent-Length: \(data.count)\r\nConnection: close\r\nContent-Type: application/json\r\n"
            for (name, value) in headers { text += "\(name): \(value)\r\n" }
            return Data((text + "\r\n").utf8) + data
        }
    }

    enum Handler {
        case http((Request) throws -> Reply)
        case webSocket((Data) throws -> [Data])
    }

    private let queue = DispatchQueue(label: "ibis.test.local.transport")
    private let listener: NWListener
    private let handler: Handler
    private var connections = [NWConnection]()

    init(_ handler: Handler) throws {
        self.handler = handler
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        if case .webSocket = handler {
            let options = NWProtocolWebSocket.Options()
            options.autoReplyPing = true
            options.setClientRequestHandler(queue) { _, _ in .init(status: .accept, subprotocol: nil) }
            parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        }
        listener = try NWListener(using: parameters)
    }

    func start(on test: XCTestCase) async throws -> Int {
        let ready = test.expectation(description: "Loopback port ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
            if case .failed(let error) = state { XCTFail("Local server failed \(error)") }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.connections.append(connection)
            connection.start(queue: self.queue)
            switch self.handler {
            case .http: self.readHTTP(connection, buffer: Data())
            case .webSocket: self.readSocket(connection)
            }
        }
        listener.start(queue: queue)
        await test.fulfillment(of: [ready], timeout: 5)
        return try XCTUnwrap(listener.port.map { Int($0.rawValue) })
    }

    func close() {
        listener.cancel()
        queue.sync {
            connections.forEach { $0.cancel() }
            connections.removeAll()
        }
    }

    private func readHTTP(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] bytes, _, done, error in
            guard let self, case .http(let handle) = self.handler, let bytes, error == nil else {
                connection.cancel()
                return
            }
            do {
                let packet = buffer + bytes
                guard packet.count <= 256_000 else { throw WalletError.invalidRequest }
                if let request = try Request(packet) {
                    let reply = try handle(request)
                    connection.send(content: reply.bytes, completion: .contentProcessed { _ in connection.cancel() })
                } else if !done {
                    self.readHTTP(connection, buffer: packet)
                } else { throw WalletError.invalidRequest }
            } catch {
                XCTFail("Unexpected request to local HTTP fixture")
                connection.cancel()
            }
        }
    }

    private func readSocket(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] bytes, context, _, error in
            guard let self, case .webSocket(let handle) = self.handler, let bytes, error == nil,
                  let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                    as? NWProtocolWebSocket.Metadata, metadata.opcode == .text else {
                connection.cancel()
                return
            }
            do {
                for reply in try handle(bytes) {
                    let frame = NWProtocolWebSocket.Metadata(opcode: .text)
                    let context = NWConnection.ContentContext(identifier: UUID().uuidString, metadata: [frame])
                    connection.send(content: reply, contentContext: context, isComplete: true,
                                    completion: .contentProcessed { error in
                                        if error != nil { connection.cancel() }
                                    })
                }
                self.readSocket(connection)
            } catch {
                XCTFail("Unexpected request to local WebSocket fixture")
                connection.cancel()
            }
        }
    }
}
