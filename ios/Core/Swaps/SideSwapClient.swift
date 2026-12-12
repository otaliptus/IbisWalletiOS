import Foundation

/// A short-lived connection for a single quote or order operation. Subscriptions
/// share a socket with server_status so the initial updates cannot be missed.
struct SideSwapClient {
    typealias Transport = ([Request], Set<String>) async throws -> Response

    struct Request {
        let method: String
        var params: JSONObject?

        func encode(id: Int) throws -> String {
            let body: JSONObject = ["id": id, "method": method, "params": params as Any]
            return try String(decoding: JSON.encode(body), as: UTF8.self)
        }
    }

    struct Response {
        var results = [Int: JSONObject]()
        var values = JSONObject()

        mutating func receive(_ data: Data, requests: [Request]) throws {
            let message = try JSON.parse(data)
            if let number = message.unsigned("id"), let id = Int(exactly: number) {
                guard requests.indices.contains(id - 1), results[id] == nil,
                      message.string("method", requests[id - 1].method) == requests[id - 1].method,
                      message["error"] == nil || message["error"] is NSNull,
                      let payload = message["result"] as? JSONObject else { throw WalletError.invalidRequest }
                results[id] = payload
            } else if message["method"] as? String == "subscribed_value",
                      let params = message["params"] as? JSONObject, let value = params["value"] as? JSONObject {
                values.merge(value) { _, latest in latest }
            }
        }
    }

    private let send: Transport

    init(send: @escaping Transport) { self.send = send }

    init(route: Route, mode: SideSwapRoute, open: @escaping WalletSocket.Factory = WalletSocket.init) throws {
        guard mode != .disabled, (mode == .tor) == (route.proxy != nil) else { throw WalletError.offline }
        self.send = { requests, updates in
            guard let url = URL(string: "wss://api.sideswap.io/json-rpc-ws") else { throw WalletError.network }
            let socket = try open(url, route)
            return try await socket.run(limit: 4_000_000, timeout: .seconds(route.proxy == nil ? 30 : 90)) {
                var response = Response()
                for (offset, request) in requests.enumerated() {
                    try await socket.send(request.encode(id: offset + 1))
                }
                while response.results.count < requests.count || !updates.isSubset(of: Set(response.values.keys)) {
                    let payload = try await socket.receive()
                    try response.receive(payload, requests: requests)
                }
                return response
            }
        }
    }

    func terms(_ direction: SwapDirection) async throws -> SideSwapTerms {
        let keys = [direction.subscription + "MinAmount", direction.subscription + "WalletBalance"]
        let status = Request(method: "server_status")
        let requests = [status] + keys.map { Request(method: "subscribe_value", params: ["value": $0]) }
        let response: Response
        do { response = try await send(requests, Set(keys)) }
        catch {
            // Some provider versions lack subscriptions. Retry the read-only status call on the same route.
            try Task.checkCancellation()
            response = try await send([status], [])
        }
        guard let status = response.results[1] else { throw WalletError.invalidRequest }
        return try SideSwapTerms(direction: direction, status: status, values: response.values)
    }

    func create(_ quote: SideSwapQuote, destination: String) async throws -> SideSwapOrder {
        let params: JSONObject = ["peg_in": quote.direction == .pegIn, "recv_addr": destination]
        let reply = try await send([Request(method: "peg", params: params)], [])
        guard let result = reply.results[1] else { throw WalletError.invalidRequest }
        let order = try SideSwapOrder(response: result, quote: quote, destination: destination)
        // Verify the payout address before the user is offered a funding action.
        let confirmed = try await status(order)
        guard confirmed.canFund else { throw WalletError.stale }
        return confirmed
    }

    func status(_ order: SideSwapOrder) async throws -> SideSwapOrder {
        let params: JSONObject = ["peg_in": order.direction == .pegIn, "order_id": order.id]
        let reply = try await send([Request(method: "peg_status", params: params)], [])
        guard let result = reply.results[1] else { throw WalletError.invalidRequest }
        var updated = order
        try updated.update(result)
        return updated
    }
}
