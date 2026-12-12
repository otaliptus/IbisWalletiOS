import Network
import XCTest
@testable import IbisKit

final class ElectrumFixture: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ibis.test.electrum")
    private let listener: NWListener
    private let transactionHex: String
    private let txid: String
    private let liquid: Bool
    private let chain: ElectrumChain?
    enum LabelSupport { case accept, reject, omit }
    private let labelSupport: LabelSupport
    private let silent: (address: String, tweak: String)?
    private let hash: String
    private var transactionHeight: Int? = 0
    private var broadcastFailure: String?
    private var feeRate = 0.00002
    func setFeeRate(_ rate: Double) { queue.sync { feeRate = rate } }
    private var versionString: String?
    private var versionError: String?
    private var headerError = false
    private var methods = [String]()

    var receivedMethods: [String] { queue.sync { methods } }

    func setHandshake(version: String? = nil, rejection: String? = nil, rejectHeaders: Bool = false) {
        queue.sync {
            versionString = version
            versionError = rejection
            headerError = rejectHeaders
        }
    }

    func rejectBroadcasts(_ reason: String?) {
        queue.sync { broadcastFailure = reason }
    }
    private var subscriptionCount = 0
    var silentSubscriptions: Int { queue.sync { subscriptionCount } }

    func reportHeight(_ height: Int?) {
        queue.sync { transactionHeight = height }
    }

    private let genesis: String
    private let header = "01000000" + String(repeating: "00", count: 32) +
        "3ba3edfd7a7b12b27ac72c3e67768f617fc81bc3888a51323a9fb8aa4b1e5e4a29ab5f49ffff001d1dac2b7c"

    convenience init(chain: ElectrumChain) throws {
        try self.init(transactionHex: chain.funding.serialize().hex, txid: chain.funding.computeTxid().description,
                      hash: AddressHistory.scriptHash(chain.address), chain: chain)
    }

    init(transactionHex: String, txid: String, hash: String, liquid: Bool = false,
         silent: (address: String, tweak: String)? = nil, chain: ElectrumChain? = nil,
         tls: NWProtocolTLS.Options? = nil, genesis: String = BitcoinServer.mainnetGenesis,
         labelSupport: LabelSupport = .accept) throws {
        self.labelSupport = labelSupport
        self.genesis = genesis
        self.chain = chain
        self.silent = silent
        self.transactionHex = transactionHex
        self.txid = txid
        self.liquid = liquid
        self.hash = hash
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    var port: Int? { listener.port.map { Int($0.rawValue) } }

    func start(onReady: @escaping () -> Void) {
        listener.stateUpdateHandler = { state in
            if case .ready = state { onReady() }
            if case .failed(let error) = state { XCTFail("Listener failed \(error)") }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            self.receive(connection, rest: Data())
        }
        listener.start(queue: queue)
    }

    func close() { listener.cancel() }

    private func receive(_ connection: NWConnection, rest: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self, let data, error == nil else { connection.cancel(); return }
            var buffer = rest + data
            do {
                while let newline = buffer.firstIndex(of: 10) {
                    let request = try JSONSerialization.jsonObject(with: Data(buffer[..<newline])) as? [String: Any]
                    buffer.removeSubrange(...newline)
                    guard let request, let id = request["id"], let method = request["method"] as? String else {
                        throw WalletError.invalidRequest
                    }
                    let params = request["params"] as? [Any] ?? []
                    self.methods.append(method)
                    var rejection: JSONObject?
                    if method == "server.version", let reason = self.versionError {
                        rejection = ["code": -32602, "message": reason]
                    } else if method == "blockchain.headers.subscribe", self.headerError {
                        rejection = ["code": -32601, "message": "Method not supported"]
                    } else if method == "blockchain.transaction.broadcast", let reason = self.broadcastFailure {
                        rejection = ["code": -32603, "message": reason]
                    } else if method == "blockchain.silentpayments.subscribe", params.count == 4, self.labelSupport == .reject {
                        rejection = ["code": -32602, "message": "Unsupported label argument"]
                    }
                    if let error = rejection {
                        let response: JSONObject = ["jsonrpc": "2.0", "id": id, "error": error]
                        var data = try JSON.encode(response)
                        data.append(10)
                        connection.send(content: data, completion: .contentProcessed { _ in })
                        continue
                    }
                    let result = try self.respond(method, parameters: params)
                    var reply = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])
                    reply.append(10)
                    if self.chain == nil, method == "blockchain.scripthash.subscribe", params.first as? String == self.hash {
                        let update: JSONObject = ["method": method, "params": [self.hash, self.txid]]
                        reply += try JSON.encode(update)
                        reply.append(10)
                    }
                    if method == "blockchain.silentpayments.subscribe", let silent = self.silent {
                        let item: JSONObject = ["tx_hash": self.txid, "tweak_key": silent.tweak, "height": 0]
                        let update: JSONObject = ["method": method, "params": [result, 1.0, [item]] as [Any]]
                        reply += try JSON.encode(update)
                        reply.append(10)
                    }
                    connection.send(content: reply, completion: .contentProcessed { _ in })
                }
                if done { connection.cancel() } else { self.receive(connection, rest: buffer) }
            } catch {
                XCTFail("Incorrect local RPC request (\(error))")
                connection.cancel()
            }
        }
    }

    private func respond(_ method: String, parameters: [Any]) throws -> Any {
        let elementsTip = "01000000" + String(repeating: "00", count: 64) + "01000000010000000000"
        switch method {
        case "server.ping": return NSNull()
        case "blockchain.block.header": return liquid ? elementsTip : header
        case "blockchain.block.headers": return ["count": 1, "hex": header, "max": 2016] as JSONObject
        case "server.version":
            if let versionString { return versionString }
            return ["Ibis fixture", "1.4"]
        case "server.features":
            var features: JSONObject = ["server_version": "fixture", "genesis_hash": genesis,
                                        "protocol_min": "1.4", "protocol_max": "1.4"]
            if silent != nil { features["silent_payments"] = [0] }
            return features
        case "blockchain.silentpayments.subscribe":
            subscriptionCount += 1
            guard let silent, (3...4).contains(parameters.count), (parameters[0] as? String)?.count == 64,
                  (parameters[1] as? String)?.count == 66, let start = parameters[2] as? UInt32 else {
                throw WalletError.invalidRequest
            }
            var result: JSONObject = ["address": silent.address, "start_height": start]
            if parameters.count == 4 {
                guard let labels = parameters[3] as? [UInt32] else { throw WalletError.invalidRequest }
                if labelSupport == .accept { result["labels"] = [0] + labels }
            }
            return result
        case "blockchain.headers.subscribe": return ["height": liquid ? 1 : 0, "hex": liquid ? elementsTip : header] as [String: Any]
        case "blockchain.estimatefee": return feeRate
        case "blockchain.relayfee": return 0.00001
        case "blockchain.scripthash.subscribe": return NSNull()
        case "blockchain.scripthash.get_history":
            if let chain, let script = parameters.first as? String { return chain.history(script) }
            guard parameters.first as? String == hash, let transactionHeight else { return [Any]() }
            return [["tx_hash": txid, "height": transactionHeight] as [String: Any]]
        case "blockchain.transaction.broadcast":
            guard let chain, let raw = parameters.first as? String else { throw WalletError.invalidTransaction }
            return try chain.broadcast(raw)
        case "blockchain.transaction.get":
            if let chain, let id = parameters.first as? String { return try chain.transaction(id) }
            guard parameters.first as? String == txid else { throw WalletError.invalidTransaction }
            return transactionHex
        default:
            XCTFail("Unhandled fixture method \(method)")
            throw WalletError.unavailable
        }
    }
}
