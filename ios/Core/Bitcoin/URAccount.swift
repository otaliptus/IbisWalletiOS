import Foundation
import URKit

/// The scanner only decodes account data when an import screen explicitly
/// asks for it. A transaction scanner must never accept a public key as a PSBT.
enum URAccount {
    case wallet(AddressType)
    case cosigner(MultisigScript)
    case configuration

    func decode(_ resource: UR) throws -> String {
        switch resource.type {
        case "hdkey", "crypto-hdkey":
            let key = try URPublicKey(resource.cbor)
            switch self {
            case .wallet(let type): return try checked(type.descriptor(key.expression))
            case .cosigner: return key.identity
            case .configuration: throw WalletError.invalidPolicy
            }
        case "output-descriptor", "crypto-output":
            let item = try Output(resource.cbor, legacy: resource.type == "crypto-output")
            return try material(item)
        case "account-descriptor", "crypto-account":
            let map = try resource.cbor.urMap(tags: [311, 40311])
            guard let master = try map.urNumber(1), case .array(let values) = map.get(2),
                  (1...64).contains(values.count) else { throw WalletError.invalidKey }
            return try account(values, legacy: resource.type == "crypto-account", master: master)
        default: throw WalletError.invalidFile
        }
    }

    /// Choose a script before decoding keys. Some signers include extra
    /// scripts this wallet cannot use, alongside a supported receive account.
    /// A broken key in the selected script must still fail the import.
    private func account(_ values: [CBOR], legacy: Bool, master: UInt32) throws -> String {
        let options = values.compactMap { value -> (kind: OutputKind, value: CBOR)? in
            guard let kind = OutputKind(value, legacy: legacy) else { return nil }
            return (kind, value)
        }
        let selected: (kind: OutputKind, value: CBOR)?
        switch self {
        case .wallet(let type):
            let single = options.first { $0.kind.isSingle }
            let policy = options.first { $0.kind == .policy }
            // Android's v2 account importer prefers a complete policy when
            // the requested singlesig script is missing.
            selected = options.first { $0.kind == .single(type) }
                ?? (legacy ? single ?? policy : policy ?? single)
        case .cosigner(let script):
            selected = options.first { $0.kind == .cosigner(script) }
        case .configuration:
            selected = options.first { $0.kind == .policy }
        }
        guard let selected else { throw WalletError.invalidPolicy }
        // A complete multisig descriptor includes keys from different masters.
        // Each cosigner must supply its own origin in that case.
        let fingerprint = selected.kind == .policy ? nil : master
        let output = try Output(selected.value, legacy: legacy, master: fingerprint)
        guard OutputKind(output.descriptor) == selected.kind else { throw WalletError.invalidPolicy }
        return try material(output)
    }

    private func material(_ output: Output) throws -> String {
        switch self {
        case .wallet, .configuration:
            if output.cosignerScript != nil { throw WalletError.invalidPolicy }
            return try checked(output.descriptor)
        case .cosigner(let script):
            if let specific = output.cosignerScript, specific != script { throw WalletError.invalidPolicy }
            if output.keys.count == 1 { return output.keys[0].identity }
            return try checked(output.descriptor)
        }
    }

    private func checked(_ descriptor: String) throws -> String {
        if case .wallet = self, !descriptor.contains("multi") {
            _ = try DescriptorPair.imported(descriptor)
        } else {
            _ = try MultisigImport.parse(descriptor)
        }
        return descriptor
    }
}

private extension URAccount {
    enum OutputKind: Equatable {
        case single(AddressType)
        case cosigner(MultisigScript)
        case policy

        var isSingle: Bool {
            if case .single = self { return true }
            return false
        }

        static let scripts: [UInt64: String] = [
            400: "sh", 401: "wsh", 402: "pk", 403: "pkh", 404: "wpkh",
            406: "multi", 407: "sortedmulti", 409: "tr", 410: "cosigner",
        ]

        init?(_ value: CBOR, legacy: Bool) {
            if legacy {
                var cursor = value
                var functions = [String]()
                if case .tagged(let tag, let inner) = cursor, tag.value == 308 { cursor = inner }
                while case .tagged(let tag, let inner) = cursor, let name = Self.scripts[tag.value] {
                    guard functions.count < 6 else { return nil }
                    functions.append(name)
                    cursor = inner
                }
                self.init(functions.joined(separator: "(") + "(")
            } else {
                guard let fields = try? value.urMap(tags: [40308]),
                      case .text(let source) = fields.get(1) else { return nil }
                self.init(source)
            }
        }

        init?(_ descriptor: String) {
            if descriptor.contains("multi(") || descriptor.contains("multi_a(") { self = .policy }
            else if descriptor.hasPrefix("wsh(cosigner(") { self = .cosigner(.native) }
            else if descriptor.hasPrefix("sh(wsh(cosigner(") { self = .cosigner(.nested) }
            else if descriptor.hasPrefix("sh(cosigner(") { self = .cosigner(.legacy) }
            else if descriptor.hasPrefix("tr(cosigner(") { self = .cosigner(.taproot) }
            else if descriptor.hasPrefix("pkh(") { self = .single(.legacy) }
            else if descriptor.hasPrefix("wpkh(") { self = .single(.segwit) }
            else if descriptor.hasPrefix("sh(wpkh(") { self = .single(.nested) }
            else if descriptor.hasPrefix("tr(") { self = .single(.taproot) }
            else { return nil }
        }
    }

    struct Output {
        let descriptor: String
        let keys: [URPublicKey]

        var cosignerScript: MultisigScript? {
            guard case .cosigner(let script) = OutputKind(descriptor) else { return nil }
            return script
        }

        init(_ value: CBOR, legacy: Bool, master: UInt32? = nil) throws {
            if legacy {
                var keys = [URPublicKey]()
                descriptor = try Self.legacy(value, master: master, keys: &keys, depth: 0)
                self.keys = keys
            } else {
                let map = try value.urMap(tags: [40308])
                guard case .text(let source) = map.get(1), !source.isEmpty, source.utf8.count <= 16_384,
                      source.rangeOfCharacter(from: .controlCharacters) == nil else { throw WalletError.invalidPolicy }
                if let list = map.get(2) {
                    guard case .array(let values) = list, (1...15).contains(values.count) else {
                        throw WalletError.invalidPolicy
                    }
                    keys = try values.map { try URPublicKey($0, fingerprint: master) }
                } else { keys = [] }
                descriptor = try Self.substitute(source, keys: keys)
            }
        }

        /// BCR-2023-010 uses indexed placeholders. Parse the entire number so
        /// @1 never consumes the first two characters of @10.
        private static func substitute(_ source: String, keys: [URPublicKey]) throws -> String {
            var rest = source[...]
            var used = Set<Int>()
            var result = ""
            while let placeholder = rest.firstIndex(of: "@") {
                result += rest[..<placeholder]
                rest = rest[rest.index(after: placeholder)...]
                let digits = rest.prefix { $0.isASCII && $0.isNumber }
                guard let index = Int(digits), digits == String(index), keys.indices.contains(index),
                      used.insert(index).inserted else { throw WalletError.invalidPolicy }
                rest = rest.dropFirst(digits.count)
                let key = keys[index]
                if rest.hasPrefix("/") {
                    guard key.children == nil else { throw WalletError.invalidPolicy }
                    result += key.identity
                } else { result += key.expression }
            }
            guard used.count == keys.count else { throw WalletError.invalidPolicy }
            return result + rest
        }

        /// BCR-2020-010 encodes the descriptor as nested CBOR expression tags.
        private static func legacy(_ value: CBOR, master: UInt32?, keys: inout [URPublicKey], depth: Int) throws -> String {
            guard depth <= 6, case .tagged(let tag, let body) = value else { throw WalletError.invalidPolicy }
            func expression(_ inner: CBOR) throws -> String {
                try legacy(inner, master: master, keys: &keys, depth: depth + 1)
            }
            switch tag.value {
            case 308 where depth == 0: return try expression(body)
            case 303, 40303:
                guard keys.count < 15 else { throw WalletError.invalidPolicy }
                let key = try URPublicKey(value, fingerprint: master)
                keys.append(key)
                return key.expression
            case 406, 407:
                guard case .map(let fields) = body, let required = try fields.urNumber(1),
                      case .array(let members) = fields.get(2), (2...15).contains(members.count),
                      (1...members.count).contains(Int(required)) else { throw WalletError.invalidPolicy }
                let items = try members.map(expression)
                let function = tag.value == 407 ? "sortedmulti" : "multi"
                return "\(function)(\(required)," + items.joined(separator: ",") + ")"
            default:
                guard let function = OutputKind.scripts[tag.value] else { throw WalletError.invalidPolicy }
                return try function + "(" + expression(body) + ")"
            }
        }
    }
}
