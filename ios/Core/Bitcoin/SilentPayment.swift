import BitcoinDevKit
import Foundation

/// BIP 352 addresses describe two public keys. They are never placed directly
/// into a transaction. The sender derives a one-time Taproot output per payment.
struct SilentAddress: Hashable {
    let value: String
    let scan: Data
    let spend: Data

    init(_ input: String, curve: Curve) throws {
        let address = input.trimmed
        guard address.utf8.count <= 1023 else { throw WalletError.invalidAddress }
        let decoded = try Bech32.decode(address, checksum: .modified)
        guard decoded.prefix == "sp", let version = decoded.words.first, version <= 30 else {
            throw WalletError.invalidAddress
        }
        let payload = try Bech32.bytes(Array(decoded.words.dropFirst()))
        guard payload.count >= 66, version > 0 || payload.count == 66 else { throw WalletError.invalidAddress }
        scan = Data(payload.prefix(33))
        spend = payload.subdata(in: 33..<66)
        _ = try curve.point(scan)
        _ = try curve.point(spend)
        value = address.lowercased()
    }

    init(scan: Data, spend: Data, curve: Curve) throws {
        guard scan.count == 33, spend.count == 33 else { throw WalletError.invalidKey }
        _ = try curve.point(scan)
        _ = try curve.point(spend)
        self.scan = scan
        self.spend = spend
        value = try Bech32.encode("sp", words: [0] + Bech32.words(scan + spend), checksum: .modified)
    }
}

enum SilentPayment {
    static let maxGroup = 2323
    static let taprootPrefix = Data([0x51, 0x20])

    struct Input {
        let secret: Data
        let taproot: Bool
    }

    struct Output: Equatable {
        let index: Int
        let recipient: String
        let key: Data
        var script: Data { taprootPrefix + key }

        func address() throws -> String {
            try Address.fromScript(script: Script(rawOutputScript: script), network: .bitcoin).description
        }
    }

    static func serializedOutpoint(_ id: String) throws -> Data {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let hash = Data(hex: String(parts[0])), hash.count == 32,
              let vout = UInt32(parts[1]) else { throw WalletError.invalidTransaction }
        return Data(hash.reversed()) + BitcoinEncoding.little(vout)
    }

    static func taggedScalar(_ tag: String, _ bytes: Data) throws -> Data {
        let scalar = BitcoinEncoding.tagged("BIP0352/" + tag, bytes)
        guard scalar.contains(where: { $0 != 0 }) else { throw WalletError.invalidKey }
        // The secp256k1 operation consuming the scalar checks the upper bound.
        return scalar
    }

    static func inputHash(_ outpoints: [String], sum: Data) throws -> Data {
        guard let lowest = try outpoints.map(serializedOutpoint).min(by: { $0.lexicographicallyPrecedes($1) }) else {
            throw WalletError.invalidTransaction
        }
        return try taggedScalar("Inputs", lowest + sum)
    }

    static func scalar(_ secret: Data, _ counter: UInt32, label: Bool = false) throws -> Data {
        let suffix = withUnsafeBytes(of: counter.bigEndian) { Data($0) }
        return try taggedScalar(label ? "Label" : "SharedSecret", secret + suffix)
    }

    static func tweakKey(publicKeys: [Data], outpoints: [String], curve: Curve) throws -> Data {
        let sum = try curve.combine(publicKeys)
        return try curve.multiply(sum, by: inputHash(outpoints, sum: sum))
    }

    static func create(inputs: [Input], outpoints: [String], recipients: [String], curve: Curve) throws -> [Output] {
        guard !recipients.isEmpty, !inputs.isEmpty, inputs.count <= outpoints.count else {
            throw WalletError.invalidTransaction
        }
        let scalars = try inputs.map { try $0.taproot ? curve.evenSecret($0.secret) : $0.secret }
        let sum = try curve.sumSecrets(scalars)
        let hash = try inputHash(outpoints, sum: curve.publicKey(sum))
        let factor = try curve.multipliedSecret(sum, by: hash)
        var counters = [Data: UInt32]()
        var shared = [Data: Data]()
        var addresses = [String: SilentAddress]()
        return try recipients.enumerated().map { index, text in
            try Task.checkCancellation()
            let address = try addresses[text] ?? SilentAddress(text, curve: curve)
            addresses[text] = address
            let counter = counters[address.scan] ?? 0
            guard counter < maxGroup else { throw WalletError.invalidAmount }
            let secret = try shared[address.scan] ?? curve.multiply(address.scan, by: factor)
            shared[address.scan] = secret
            let tweak = try scalar(secret, counter)
            let key = try curve.addPublicTweak(tweak, to: address.spend)
            counters[address.scan] = counter + 1
            return Output(index: index, recipient: address.value, key: Data(key.dropFirst()))
        }
    }

    /// Reconstruct original BIP 352 k-order for outputs sharing a scan key even
    /// after transaction outputs were shuffled.
    static func match(inputs: [Input], outpoints: [String],
                      expected: [(address: String, recipient: String)], curve: Curve) throws -> [(address: String, recipient: String)] {
        guard !expected.isEmpty, !inputs.isEmpty, inputs.count <= outpoints.count else {
            throw WalletError.invalidTransaction
        }
        let scalars = try inputs.map { try $0.taproot ? curve.evenSecret($0.secret) : $0.secret }
        let sum = try curve.sumSecrets(scalars)
        let hash = try inputHash(outpoints, sum: curve.publicKey(sum))
        let factor = try curve.multipliedSecret(sum, by: hash)

        struct Candidate {
            let outputAddress: String
            let xOnly: Data
            let silent: SilentAddress
        }
        var grouped = [Data: [Candidate]]()
        var scanOrder = [Data]()
        for item in expected {
            let script = try Address(address: item.address, network: .bitcoin).scriptPubkey().toBytes()
            guard ScriptKind(script) == .p2tr else { throw WalletError.invalidTransaction }
            let silent = try SilentAddress(item.recipient, curve: curve)
            if grouped[silent.scan] == nil { scanOrder.append(silent.scan) }
            grouped[silent.scan, default: []].append(
                Candidate(outputAddress: item.address, xOnly: Data(script.dropFirst(2)), silent: silent)
            )
        }

        var ordered = [(address: String, recipient: String)]()
        for scan in scanOrder {
            var remaining = grouped[scan] ?? []
            guard remaining.count <= maxGroup else { throw WalletError.invalidAmount }
            let shared = try curve.multiply(scan, by: factor)
            for counter in 0..<UInt32(remaining.count) {
                try Task.checkCancellation()
                let tweak = try scalar(shared, counter)
                guard let matchIndex = try remaining.firstIndex(where: { candidate in
                    let derived = try curve.addPublicTweak(tweak, to: candidate.silent.spend)
                    return Data(derived.dropFirst()) == candidate.xOnly
                }) else { throw WalletError.invalidTransaction }
                let matched = remaining.remove(at: matchIndex)
                ordered.append((matched.outputAddress, matched.silent.value))
            }
        }
        return ordered
    }

    static func script(for key: Data, type: AddressType) throws -> Data {
        let descriptor = try Descriptor(descriptor: type.descriptor(key.hex), networkKind: .main)
        return try descriptor.deriveAddress(index: 0, network: .bitcoin).scriptPubkey().toBytes()
    }

    /// Extract the public key from a validated transaction. Legacy scriptSigs
    /// can contain extra pushes, so match their key hash against the prevout.
    static func publicInput(prevout: Data, scriptSig: Data, witness: [Data], curve: Curve) throws -> Data? {
        switch ScriptKind(prevout) {
        case .p2tr:
            var stack = witness
            if stack.count > 1, stack.last?.first == 0x50 { stack.removeLast() }
            if stack.count > 1, let control = stack.last, control.count >= 33,
               control.dropFirst().prefix(32).hex == "50929b74c1a04954b78b4b6035e97a5e078a5a0f28ec96d547bfee9ace803ac0" {
                return nil
            }
            let point = Data([2]) + prevout.dropFirst(2)
            _ = try curve.point(point)
            return point
        case .p2wpkh, .p2sh:
            if ScriptKind(prevout) == .p2sh {
                guard scriptSig.count == 23, scriptSig.starts(with: [0x16, 0, 20]) else { return nil }
            }
            guard let key = witness.last, key.count == 33, key.first == 2 || key.first == 3 else { return nil }
            _ = try curve.point(key)
            return key
        case .p2pkh:
            guard scriptSig.count >= 33 else { return nil }
            for start in stride(from: scriptSig.count - 33, through: 0, by: -1) {
                guard scriptSig[start] == 2 || scriptSig[start] == 3 else { continue }
                let candidate = scriptSig.subdata(in: start..<(start + 33))
                if (try? script(for: candidate, type: .legacy)) == prevout { return candidate }
            }
            return nil
        default: return nil
        }
    }

    /// Check the key against the actual prevout, including BIP 86's TapTweak.
    static func input(_ key: SigningKey, prevout: Data, curve: Curve) throws -> Input {
        guard key.compressed else { throw WalletError.invalidKey }
        let pubkey = try curve.publicKey(key.secret)
        let expected: Data
        switch ScriptKind(prevout) {
        case .p2pkh: expected = try script(for: pubkey, type: .legacy)
        case .p2wpkh: expected = try script(for: pubkey, type: .segwit)
        case .p2sh: expected = try script(for: pubkey, type: .nested)
        case .p2tr:
            let secret = try curve.taprootSecret(key.secret)
            guard try taprootPrefix + curve.publicKey(secret).dropFirst() == prevout else { throw WalletError.invalidKey }
            return Input(secret: secret, taproot: true)
        default: throw WalletError.unavailable
        }
        guard expected == prevout else { throw WalletError.invalidKey }
        return Input(secret: key.secret, taproot: false)
    }
}

struct SilentReceiver {
    struct Match {
        let index: Int
        let output: Data
        let counter: UInt32
        let label: UInt32?
        let secret: Data
        var isChange: Bool { label == 0 }
    }

    private struct SpendKey {
        let label: UInt32?
        let secret: Data
        let publicKey: Data
    }

    let address: SilentAddress
    private let scanSecret: Data
    private let spendSecret: Data
    private let curve: Curve

    init(phrase: RecoveryPhrase) throws {
        let root = try SeedPhrase.root(seed: phrase.seed())
        func key(_ branch: UInt32) throws -> Data {
            // Derive the final leaf explicitly. Account-key normalization
            // deliberately strips a trailing receive or change branch.
            let path = try DerivationPath(path: "m/352'/0'/0'/\(branch)'/0")
            return try root.derive(path: path).secretBytes()
        }
        try self.init(scan: key(1), spend: key(0))
    }

    init(scan: Data, spend: Data) throws {
        let curve = try Curve()
        self.curve = curve
        scanSecret = scan
        spendSecret = spend
        address = try SilentAddress(scan: curve.publicKey(scan), spend: curve.publicKey(spend), curve: curve)
    }

    private func spendKey(_ label: UInt32?) throws -> SpendKey {
        guard let label else { return SpendKey(label: nil, secret: spendSecret, publicKey: address.spend) }
        let tweak = try SilentPayment.scalar(scanSecret, label, label: true)
        let secret = try curve.add(tweak, to: spendSecret)
        return try SpendKey(label: label, secret: secret, publicKey: curve.publicKey(secret))
    }

    func labeled(_ label: UInt32) throws -> SilentAddress {
        try SilentAddress(scan: address.scan, spend: spendKey(label).publicKey, curve: curve)
    }

    /// The caller must verify the user's per-server approval and the server's
    /// network and version before handing these arguments to the RPC socket.
    func subscriptionArguments(start: UInt32, labels: Set<UInt32>) throws -> [Any] {
        guard labels.count <= SilentLedger.maxLabels, !labels.contains(0), start >= SilentLedger.activation else {
            throw WalletError.invalidRequest
        }
        var values: [Any] = [scanSecret.hex, address.spend.hex, start]
        if !labels.isEmpty { values.append(labels.sorted()) }
        return values
    }

    func spendingKey(for coin: SilentCoin) throws -> Data {
        guard coin.counter < SilentPayment.maxGroup else { throw WalletError.invalidKey }
        let shared = try curve.multiply(coin.tweak, by: scanSecret)
        let key = try spendKey(coin.label)
        let offset = try SilentPayment.scalar(shared, coin.counter)
        let secret = try curve.add(offset, to: key.secret)
        let pubkey = try curve.publicKey(secret)
        guard SilentPayment.taprootPrefix + pubkey.dropFirst() == coin.script else { throw WalletError.invalidKey }
        return try curve.evenSecret(secret)
    }

    func scan(tweak: Data, outputs: [Data], labels: Set<UInt32> = []) throws -> [Match] {
        var remaining = [Data: [Int]]()
        for (index, script) in outputs.enumerated().reversed() where ScriptKind(script) == .p2tr {
            remaining[Data(script.dropFirst(2)), default: []].append(index)
        }
        guard !remaining.isEmpty else { return [] }
        let shared = try curve.multiply(tweak, by: scanSecret)
        let choices = try [spendKey(nil), spendKey(0)] + labels.filter { $0 != 0 }.sorted().map { try spendKey($0) }
        var result = [Match]()
        // All labels sharing a scan key share the same k sequence. Stop at
        // the first unmatched k, even when other unrelated outputs remain.
        for counter in 0..<SilentPayment.maxGroup {
            try Task.checkCancellation()
            let offset = try SilentPayment.scalar(shared, UInt32(counter))
            var found = false
            for key in choices {
                let point = try curve.addPublicTweak(offset, to: key.publicKey)
                let output = Data(point.dropFirst())
                guard let index = remaining[output]?.popLast() else { continue }
                if remaining[output]?.isEmpty == true { remaining[output] = nil }
                let secret = try curve.add(offset, to: key.secret)
                result.append(Match(index: index, output: output, counter: UInt32(counter), label: key.label, secret: secret))
                found = true
                break
            }
            if remaining.isEmpty || !found { break }
        }
        return result.sorted { $0.index < $1.index }
    }
}
