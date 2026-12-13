import Foundation
import LocalAuthentication
import Security

/// PINs wrap random encryption keys. A PIN verifier never goes into a portable backup.
struct PINEnvelope: Codable, Equatable {
    private let salt: Data
    private let wrapped: Data

    init(pin: String, key: Data) throws {
        guard pin.isASCIIDigits, (4...12).contains(pin.count), key.count == 32 else { throw WalletError.invalidPin }
        salt = try Cryptography.random(16)
        let derived = try Cryptography.derive(pin, salt: salt, rounds: 150_000)
        wrapped = try Cryptography.seal(key, with: derived, context: "Ibis.PIN.v1")
    }

    static func verifier(_ pin: String) throws -> Self {
        try Self(pin: pin, key: Cryptography.random(32))
    }

    func unwrap(_ pin: String) -> Data? {
        guard let key = try? Cryptography.derive(pin, salt: salt, rounds: 150_000) else { return nil }
        return try? Cryptography.open(wrapped, with: key, context: "Ibis.PIN.v1")
    }

    static func probe(_ envelope: PINEnvelope?, pin: String) -> Data? {
        if let envelope { return envelope.unwrap(pin) }
        // Keep the number of costly derivations constant regardless of enabled PIN types.
        _ = try? Cryptography.derive(pin, salt: Data(repeating: 0, count: 16), rounds: 150_000)
        return nil
    }
}

struct FailureCounter: Codable {
    private(set) var attempts = 0
    private var until: Date?
    private var start: TimeInterval?
    private var duration: TimeInterval = 0

    func locked(now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let until, let start else { return false }
        let elapsed = uptime - start
        return now < until || (elapsed >= 0 && elapsed < duration)
    }

    mutating func record(now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !locked(now: now, uptime: uptime) else { return }
        attempts += 1
        guard attempts >= 5 else { return }
        duration = TimeInterval(30 << min(6, attempts - 5))
        until = now.addingTimeInterval(duration)
        start = uptime
    }
}

enum ClipboardMode: String, Codable, CaseIterable {
    case disabled = "Disabled"
    case onLock = "On lock"
    case onClose = "On app close"
    case onLockAndClose = "On lock and app close"
    case whenMinimized = "When minimized"

    var clearsOnLock: Bool { self == .onLock || self == .onLockAndClose || self == .whenMinimized }
    var clearsOnClose: Bool { self == .onClose || self == .onLockAndClose || self == .whenMinimized }
    var clearsInBackground: Bool { self == .whenMinimized }
}

struct AccessPolicy: Codable {
    enum Decision: Equatable {
        case owner(Data), decoy(Data), erase, deny
    }

    var unprotectedKey: Data?
    var pin: PINEnvelope?
    var duress: PINEnvelope?
    var wipe: PINEnvelope?
    var biometricID: String?
    var autoWipe = 0
    var failures = FailureCounter()
    // In-session confirmation uses a separate backoff. Only a failed unlock
    // should contribute to the automatic erase threshold.
    var confirmationFailures: FailureCounter?
    var decoyConfirmationFailures: FailureCounter?
    var spendFailures: FailureCounter?
    var walletFailures: [UUID: FailureCounter]?
    var cloak: PINEnvelope?
    var cloakFailures = FailureCounter()
    var appearance: LockAppearance?
    var lockSeconds = 0
    var randomizePINPad: Bool?
    var clipboardMode: ClipboardMode?
    // Older iOS builds used one switch for both locking and minimizing.
    var clearClipboard: Bool?

    var effectiveClipboardMode: ClipboardMode {
        if let clipboardMode { return clipboardMode }
        if let clearClipboard { return clearClipboard ? .whenMinimized : .disabled }
        return .onClose
    }

    mutating func decide(_ input: String, now: Date = Date(),
                         uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Decision {
        let real = PINEnvelope.probe(pin, pin: input)
        let decoy = PINEnvelope.probe(duress, pin: input)
        let erased = PINEnvelope.probe(wipe, pin: input)
        guard !failures.locked(now: now, uptime: uptime) else { return .deny }
        if let real { failures = FailureCounter(); return .owner(real) }
        if let decoy { failures = FailureCounter(); return .decoy(decoy) }
        if erased != nil { return .erase }
        failures.record(now: now, uptime: uptime)
        return autoWipe > 0 && failures.attempts >= autoWipe ? .erase : .deny
    }
}

protocol KeyStorage {
    func get(_ id: String, reason: String?) throws -> Data?
    func put(_ bytes: Data, id: String, biometric: Bool) throws
    func delete(_ id: String?) throws
}

struct DeviceKeychain: KeyStorage, Sendable {
    private let service: String

    init(namespace: String = "vault.v1") {
        service = (Bundle.main.bundleIdentifier ?? "github.aeonbtc.ibiswallet") + "." + namespace
    }

    private func query(_ id: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false,
        ]
        if let id { query[kSecAttrAccount as String] = id }
        return query
    }

    func get(_ id: String, reason: String?) throws -> Data? {
        var request = query(id)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext()
        if let reason { context.localizedReason = reason }
        else { context.interactionNotAllowed = true }
        request[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data else {
            throw reason == nil ? WalletError.storage : WalletError.declined
        }
        return bytes
    }

    func put(_ bytes: Data, id: String, biometric: Bool) throws {
        let match = query(id)
        var item = match
        item[kSecValueData as String] = bytes
        if biometric {
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                                .biometryCurrentSet, &error) else {
                throw WalletError.unavailable
            }
            item[kSecAttrAccessControl as String] = access
        } else {
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem && !biometric {
            status = SecItemUpdate(match as CFDictionary, [kSecValueData as String: bytes] as CFDictionary)
        }
        guard status == errSecSuccess else { throw WalletError.storage }
    }

    func delete(_ id: String?) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw WalletError.storage }
    }
}
