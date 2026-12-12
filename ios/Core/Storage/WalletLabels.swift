import Foundation

struct WalletLabels: Codable, Equatable {
    struct Section: Codable, Equatable {
        var addresses = [String: String]()
        var transactions = [String: String]()
    }

    private struct Record: Codable {
        let type: String
        let ref: String
        var label: String?
        var network: String?
        var origin: String?
        var spendable: Bool?
    }

    private var sections = [String: Section]()

    subscript(rail: PaymentRail) -> Section {
        get { sections[rail.rawValue] ?? Section() }
        set { sections[rail.rawValue] = newValue == Section() ? nil : newValue }
    }

    func export(frozen: Set<String>, origin: String? = nil) throws -> Data {
        var records = [Record]()
        for rail in PaymentRail.allCases {
            let network = rail.rawValue.lowercased()
            let section = self[rail]
            for (type, items) in [("tx", section.transactions), ("addr", section.addresses)] {
                for (id, label) in items.sorted(by: { $0.key < $1.key }) where !label.trimmed.isEmpty {
                    records.append(Record(type: type, ref: id, label: label, network: network,
                                          origin: rail == .bitcoin ? origin : nil))
                }
            }
        }
        records += frozen.sorted().map { Record(type: "output", ref: $0, network: "bitcoin", spendable: false) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var result = Data()
        for record in records {
            result.append(try encoder.encode(record))
            result.append(10)
        }
        return result
    }

    struct ImportResult {
        var imported = 0
        var skipped = 0
        var spendable = [String: Bool]()
    }

    /// The scope limits both the preview and the applied changes. Untagged
    /// transactions inherit the selected network or default to Bitcoin.
    mutating func merge(_ file: Data, defaultRail: PaymentRail = .bitcoin,
                        scope: PaymentRail? = nil) throws -> ImportResult {
        guard file.count <= 16_777_216, let text = String(data: file, encoding: .utf8) else {
            throw WalletError.invalidFile
        }
        let decoder = JSONDecoder()
        var result = ImportResult()
        for row in text.split(whereSeparator: \.isNewline) {
            let line = String(row).trimmed
            guard !line.isEmpty else { continue }
            let parsed = line.first == "{" ? try? decoder.decode(Record.self, from: Data(line.utf8)) : Self.csv(line)
            guard let record = parsed,
                  let rail = Self.network(for: record, fallback: defaultRail),
                  scope == nil || rail == scope else {
                result.skipped += 1
                continue
            }
            let ref = record.ref.trimmed
            guard !ref.isEmpty, ref.utf8.count <= 1024, !ref.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            }) else {
                result.skipped += 1
                continue
            }
            let label = record.label.flatMap(Self.sanitize)
            switch record.type.lowercased() {
            case "addr" where label != nil:
                self[rail].addresses[ref] = label
            case "tx" where label != nil:
                let onchain = rail == .bitcoin || rail == .liquid
                guard !onchain || Self.isTxid(ref) else { result.skipped += 1; continue }
                self[rail].transactions[onchain ? ref.lowercased() : ref] = label
            case "output" where rail == .bitcoin:
                let parts = ref.components(separatedBy: ":")
                guard parts.count == 2, Self.isTxid(parts[0]), parts[1].isASCIIDigits,
                      let vout = UInt32(parts[1]), let spendable = record.spendable else {
                    result.skipped += 1
                    continue
                }
                result.spendable["\(parts[0].lowercased()):\(vout)"] = spendable
            default: result.skipped += 1; continue
            }
            result.imported += 1
        }
        return result
    }

    private static func isTxid(_ text: String) -> Bool {
        text.utf8.count == 64 && Data(hex: text)?.count == 32
    }

    static func sanitize(_ text: String) -> String? {
        guard text != "null" else { return nil }
        let delimiters = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        return text.components(separatedBy: delimiters).filter { !$0.isEmpty }.joined(separator: " ").nonempty
    }

    private static func network(for record: Record, fallback: PaymentRail) -> PaymentRail? {
        if let network = record.network?.trimmed.nonempty {
            return PaymentRail.allCases.first { $0.rawValue.caseInsensitiveCompare(network) == .orderedSame }
        }
        guard record.type.lowercased() == "addr" else { return fallback }
        let address = record.ref.trimmed.lowercased()
        if ["lq1", "ex1", "vj", "ct", "liquidnetwork:"].contains(where: address.hasPrefix) { return .liquid }
        if address.hasPrefix("spark") { return .spark }
        if address.hasPrefix("ark1") { return .ark }
        if ["bc1", "sp1", "bitcoin:", "1", "3"].contains(where: address.hasPrefix) { return .bitcoin }
        return fallback
    }

    private static func csv(_ line: String) -> Record? {
        var cells = [String]()
        var cell = ""
        var quoted = false
        var iterator = line.makeIterator()
        while let char = iterator.next() {
            if char == "\"" {
                if quoted {
                    var copy = iterator
                    if copy.next() == "\"" { cell.append(char); iterator = copy; continue }
                }
                quoted.toggle()
            } else if char == "," && !quoted {
                cells.append(cell.trimmed)
                cell = ""
            } else { cell.append(char) }
        }
        cells.append(cell.trimmed)
        guard !quoted, let index = cells.firstIndex(where: isTxid), index + 1 < cells.count,
              cells[index + 1].lowercased() != "label" else { return nil }
        return Record(type: "tx", ref: cells[index], label: cells[index + 1])
    }
}

extension WalletRecord {
    func exportLabels(scope: PaymentRail?) throws -> Data {
        var selected = labels
        if let scope {
            for other in PaymentRail.allCases where other != scope { selected[other] = .init() }
        }
        let bitcoin = scope == nil || scope == .bitcoin
        return try selected.export(frozen: bitcoin ? frozen : [], origin: bitcoin ? source.labelOrigin() : nil)
    }
}

extension WalletSource {
    /// BIP 329's abbreviated origin must never include a key.
    func labelOrigin() throws -> String? {
        switch self {
        case let .mnemonic(phrase, type, path):
            return try type.descriptor(phrase.account(path: path).origin)
        case let .extendedKey(key, type, fingerprint, path):
            guard Data(hex: fingerprint)?.count == 4 else { return nil }
            let account = try AccountKey.originPath(path, key: key)
            return type.descriptor("[\(fingerprint.lowercased())\(account.dropFirst())]")
        default: return nil
        }
    }
}
