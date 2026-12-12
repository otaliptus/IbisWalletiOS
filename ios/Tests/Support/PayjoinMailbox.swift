#if os(macOS)
import Foundation
import XCTest
@testable import IbisKit

final class PayjoinMailbox {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    init() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let binary = root.appending(path: ".build/payjoin-rust/debug/examples/mailbox")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw XCTSkip("Build the offline mailbox with the command in PayjoinKit/README.md.")
        }
        process.executableURL = binary
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }

    deinit {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    func read() throws -> Data {
        var line = Data()
        while line.count < 90_000 {
            let buffer = output.fileHandleForReading.availableData
            guard !buffer.isEmpty else { throw WalletError.network }
            line.append(buffer)
            if line.last == 10 { return try XCTUnwrap(Data(base64Encoded: line.dropLast())) }
        }
        throw WalletError.invalidRequest
    }

    func advance(_ session: inout PayjoinSession) throws {
        // Simulate process termination and recovery between all requests.
        let restored = try JSONDecoder().decode(PayjoinSession.self, from: JSONEncoder().encode(session))
        let exchange = try PayjoinExchange(sender: restored.sender, events: restored.events, relay: restored.relay)
        let packet = exchange.packet.body.base64EncodedData() + Data([10])
        try input.fileHandleForWriting.write(contentsOf: packet)
        let update = try exchange.finish(read())
        try session.apply(update)
    }
}
#endif
