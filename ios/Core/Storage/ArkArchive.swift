import CryptoKit
import Foundation
import ZIPFoundation

/// Android's IBARKENC v1 is a seed-bound AES-GCM envelope around a ZIP archive.
/// Neither the seed nor the derived encryption key goes into the ZIP.
struct ArkArchive {
    struct Manifest: Codable, Equatable {
        var version = 1
        var seedFingerprint: String
        var walletId: String
        var movementCount: Int
        var maxMovementId: UInt32
        var spendableSats: UInt64
        var chainTipHeight: UInt32
        var createdAtMs: Int64

        var date: Date { Date(timeIntervalSince1970: Double(createdAtMs) / 1000) }
    }

    struct Contents {
        let manifest: Manifest
        let encrypted: Bool
        let database: Data
        let wal: Data?
        let sidecars: [String: Data]
    }

    static let maxBytes = 128 * 1024 * 1024
    static let historyName = "ibis-ark-history.json"
    private static let manifestName = "ibis-ark-manifest.json"
    private static let sidecars = [historyName, "ibis-ark-claims.json", "ibis-ark-recovery.json"]
    private static let magic = Data("IBARKENC".utf8)
    private let key: SymmetricKey
    let fingerprint: String

    init(phrase: RecoveryPhrase) throws {
        guard phrase.format == .bip39 else { throw WalletError.invalidSeed }
        var seed = try phrase.seed()
        defer { seed.resetBytes(in: 0..<seed.count) }
        fingerprint = Cryptography.sha256(seed).prefix(8).hex
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: seed),
                                     salt: Data("ibis-ark-backup".utf8), info: Data("ibis-ark-backup-v1".utf8),
                                     outputByteCount: 32)
    }

    func seal(_ zip: Data) throws -> Data {
        guard !zip.isEmpty, zip.count <= Self.maxBytes - 37,
              let sealed = try AES.GCM.seal(zip, using: key).combined else { throw WalletError.invalidFile }
        return Self.magic + Data([1]) + sealed
    }

    func open(_ bytes: Data) throws -> Data {
        guard bytes.count <= Self.maxBytes, bytes.count > 37, bytes.starts(with: Self.magic),
              bytes[bytes.startIndex + 8] == 1 else { throw WalletError.invalidFile }
        let box = try AES.GCM.SealedBox(combined: bytes.dropFirst(9))
        do { return try AES.GCM.open(box, using: key) }
        catch { throw WalletError.arkArchiveKey }
    }

    func encode(database: Data, wallet: UUID, snapshot: ArkSnapshot, sidecars: [String: Data],
                now: Date = Date()) throws -> Data {
        try Self.checkHeader(database)
        let manifest = Manifest(seedFingerprint: fingerprint, walletId: wallet.uuidString,
                                movementCount: snapshot.history.count,
                                maxMovementId: snapshot.history.compactMap { UInt32($0.id) }.max() ?? 0,
                                spendableSats: snapshot.available, chainTipHeight: snapshot.tip,
                                createdAtMs: Int64(now.timeIntervalSince1970 * 1000))
        let zip = try Archive(data: Data(), accessMode: .create)
        var remaining = Self.maxBytes
        func add(_ name: String, _ bytes: Data) throws {
            guard bytes.count <= remaining, name == "db.sqlite" || bytes.count <= 16 * 1024 * 1024 else {
                throw WalletError.invalidFile
            }
            remaining -= bytes.count
            try zip.addEntry(with: name, type: .file, uncompressedSize: Int64(bytes.count),
                             compressionMethod: .deflate) { position, size in
                let start = Int(position)
                return bytes.subdata(in: start..<min(bytes.count, start + size))
            }
        }
        try add(Self.manifestName, JSONEncoder().encode(manifest))
        for name in Self.sidecars {
            if let data = sidecars[name], !data.isEmpty { try add(name, data) }
        }
        try add("db.sqlite", database)
        guard let payload = zip.data else { throw WalletError.invalidFile }
        return try seal(payload)
    }

    func decode(_ file: Data) throws -> Contents {
        guard file.count <= Self.maxBytes else { throw WalletError.invalidFile }
        let encrypted = file.starts(with: Self.magic)
        let payload = try encrypted ? open(file) : file
        guard payload.starts(with: [0x50, 0x4b, 3, 4]) else { throw WalletError.invalidFile }
        let archive = try Archive(data: payload, accessMode: .read)
        var entries = [String: Data]()
        var paths = Set<String>()
        var remaining = Self.maxBytes
        for item in archive {
            try Task.checkCancellation()
            let name = item.path
            guard paths.count < 4096, paths.insert(name).inserted, !name.hasPrefix("/"),
                  !name.contains("\\"), !name.split(separator: "/").contains(".."), item.type != .symlink else {
                throw WalletError.invalidFile
            }
            // Never use an archive path as a destination on disk. Bark's on-chain
            // wallet is a separate store and is reconstructed from the recovery phrase.
            let db = name == "db.sqlite" || name == "db.sqlite-wal"
            guard db || name == Self.manifestName || Self.sidecars.contains(name) else { continue }
            let limit = db ? remaining : min(remaining, 16 * 1024 * 1024)
            guard item.type == .file, item.uncompressedSize <= UInt64(limit) else { throw WalletError.invalidFile }
            var bytes = Data()
            let crc = try archive.extract(item) { chunk in
                guard chunk.count <= limit - bytes.count else { throw WalletError.invalidFile }
                bytes.append(chunk)
            }
            guard bytes.count == item.uncompressedSize, crc == item.checksum else { throw WalletError.invalidFile }
            entries[name] = bytes
            remaining -= bytes.count
        }
        guard let raw = entries.removeValue(forKey: Self.manifestName),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: raw),
              manifest.version == 1, manifest.createdAtMs > 0, manifest.movementCount >= 0,
              let database = entries.removeValue(forKey: "db.sqlite") else { throw WalletError.invalidFile }
        guard manifest.seedFingerprint == fingerprint else { throw WalletError.arkArchiveKey }
        try Self.checkHeader(database)
        let wal = entries.removeValue(forKey: "db.sqlite-wal")
        return Contents(manifest: manifest, encrypted: encrypted, database: database, wal: wal, sidecars: entries)
    }

    private static func checkHeader(_ db: Data) throws {
        guard db.count >= 100, db.count <= maxBytes, db.starts(with: Data("SQLite format 3\0".utf8)) else {
            throw WalletError.invalidFile
        }
    }
}
