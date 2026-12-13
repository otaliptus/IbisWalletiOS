import Foundation

/// Serializes all vault reads, unlock attempts, writes and erasure. Secret state is never placed
/// in UserDefaults, the launch screen, an app-group container, or an iCloud-synced Keychain.
actor Vault {
    /// Signals that the caller must discard the locked UI and any pending links.
    struct Erased: Error {}

    struct Session {
        let id = UUID()
        fileprivate let key: Data
        let decoy: Bool
    }

    struct Opened {
        let profile: Profile
        let session: Session
    }

    struct Configuration {
        var hasPIN: Bool
        var biometrics: Bool
        var hasDuress: Bool
        var hasWipe: Bool
        var autoWipe: Int
        var cloak: Bool
        var lockSeconds: Int
        var clipboardMode: ClipboardMode
        var randomizePINPad: Bool
        var appearance: LockAppearance

        var acceptsUnlockPIN: Bool { hasPIN || hasDuress }
        var promptsForBiometrics: Bool { biometrics && !hasDuress }
        var biometricsOnClear: Bool { biometrics && hasDuress }
        var canRemoveAppPIN: Bool { (!hasDuress || biometrics) && !hasWipe && autoWipe == 0 }
    }

    enum Change {
        case pin(String?)
        case biometrics(Bool)
        indirect case addDuress(pin: String, wallet: DuressWallet)
        case removeDuress
        case wipe(String?)
        case threshold(Int)
        case cloak(String?)
        case timing(Int)
        case clipboard(ClipboardMode)
        case randomizePINPad(Bool)
    }

    private let directory: URL
    private let keys: KeyStorage
    private let policyID = "policy"
    private var currentID: UUID?
    private var lastAppearance = LockAppearance()

    init(directory: URL, keys: KeyStorage = DeviceKeychain()) {
        self.directory = directory
        self.keys = keys
    }

    static var location: URL {
        URL.applicationSupportDirectory.appending(path: "Ibis", directoryHint: .isDirectory)
    }

    private func file(decoy: Bool) -> URL {
        directory.appendingPathComponent(decoy ? "secondary.ibis" : "primary.ibis")
    }

    private var sentinel: URL { directory.appendingPathComponent(".installed") }

    private func markInstalled() {
        let manager = FileManager.default
        if !manager.fileExists(atPath: sentinel.path) {
            var folder = directory
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            try? Data("1".utf8).write(to: sentinel, options: .atomic)
        }
    }

    private func loadPolicy() throws -> AccessPolicy {
        let manager = FileManager.default
        let hasVaultFiles = manager.fileExists(atPath: file(decoy: false).path)
            || manager.fileExists(atPath: file(decoy: true).path)
            || manager.fileExists(atPath: sentinel.path)
        if let data = try keys.get(policyID, reason: nil) {
            if hasVaultFiles {
                markInstalled()
                let policy = try JSONDecoder().decode(AccessPolicy.self, from: data)
                lastAppearance = policy.appearance ?? LockAppearance()
                return policy
            }
            // Keychain items outlive app deletion on iOS. An empty sandbox with
            // no vault files or sentinel means the app was freshly reinstalled.
            try keys.delete(nil)
        }
        // Never overwrite an existing encrypted wallet on an unexpected missing-key result.
        guard !manager.fileExists(atPath: file(decoy: false).path) else { throw WalletError.storage }
        let policy = try AccessPolicy(unprotectedKey: Cryptography.random(32))
        try store(policy)
        return policy
    }

    private func store(_ policy: AccessPolicy) throws {
        try keys.put(JSONEncoder().encode(policy), id: policyID, biometric: false)
        markInstalled()
        lastAppearance = policy.appearance ?? LockAppearance()
    }

    func configuration() throws -> Configuration {
        let policy = try loadPolicy()
        return Configuration(hasPIN: policy.pin != nil, biometrics: policy.biometricID != nil,
                             hasDuress: policy.duress != nil, hasWipe: policy.wipe != nil,
                             autoWipe: policy.autoWipe, cloak: policy.cloak != nil,
                             lockSeconds: policy.lockSeconds, clipboardMode: policy.effectiveClipboardMode,
                             randomizePINPad: policy.randomizePINPad ?? false,
                             appearance: lastAppearance)
    }

    func openAutomatic() throws -> Opened? {
        let policy = try loadPolicy()
        guard let key = policy.unprotectedKey, policy.pin == nil, policy.biometricID == nil else { return nil }
        return try open(key, decoy: false)
    }

    func openBiometric(reason: String) async throws -> Opened {
        let initial = try loadPolicy()
        guard !initial.failures.locked(), let id = initial.biometricID else { throw WalletError.declined }
        let key: Data?
        if let device = keys as? DeviceKeychain {
            key = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { continuation.resume(returning: try device.get(id, reason: reason)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } else {
            key = try keys.get(id, reason: reason)
        }
        var policy = try loadPolicy()
        guard !policy.failures.locked(), policy.biometricID == id, let key else { throw WalletError.declined }
        let result = try open(key, decoy: false)
        policy.failures = FailureCounter()
        try store(policy)
        return result
    }

    func openPIN(_ pin: String) throws -> Opened {
        var policy = try loadPolicy()
        let outcome = policy.decide(pin)
        switch outcome {
        case .erase:
            try erase()
            throw Erased()
        case .deny:
            try store(policy)
            throw WalletError.declined
        case .owner(let key), .decoy(let key):
            try store(policy)
            return try open(key, decoy: outcome == .decoy(key))
        }
    }

    func checkCloak(_ value: String) throws -> Bool {
        var policy = try loadPolicy()
        guard currentID == nil, value.isASCIIDigits, (4...12).contains(value.count),
              let cloak = policy.cloak else { return false }
        // Android checks the wipe code before the calculator code, with the
        // main PIN's lockout. Ordinary calculations never count as app unlocks.
        let wipe = PINEnvelope.probe(policy.wipe, pin: value)
        if wipe != nil, !policy.failures.locked() {
            try erase()
            throw Erased()
        }
        guard !policy.cloakFailures.locked() else { return false }
        let accepted = cloak.unwrap(value) != nil
        if accepted { policy.cloakFailures = FailureCounter() }
        else { policy.cloakFailures.record() }
        try store(policy)
        return accepted
    }

    private func open(_ key: Data, decoy: Bool) throws -> Opened {
        let session = Session(key: key, decoy: decoy)
        let profile = try read(key: key, decoy: decoy)
        currentID = session.id
        return Opened(profile: profile, session: session)
    }

    private func read(key: Data, decoy: Bool) throws -> Profile {
        let url = file(decoy: decoy)
        var profile = Profile()
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Cryptography.open(Data(contentsOf: url), with: key, context: url.lastPathComponent)
            profile = try JSONDecoder().decode(Profile.self, from: data)
        } else if decoy {
            profile.welcomed = true
        }
        return profile
    }

    func save(_ profile: Profile, session: Session) throws {
        guard session.id == currentID else { throw WalletError.locked }
        let appearance = LockAppearance(profile.preferences)
        if !session.decoy, lastAppearance != appearance {
            var policy = try loadPolicy()
            policy.appearance = appearance
            try store(policy)
        }
        try write(profile, key: session.key, decoy: session.decoy)
    }

    private func write(_ profile: Profile, key: Data, decoy: Bool) throws {
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let url = file(decoy: decoy)
        let data = try Cryptography.seal(JSONEncoder().encode(profile), with: key, context: url.lastPathComponent)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    // Native SDKs require a writable directory for SQLite and WAL files. Keep them
    // inside the vault's device-only directory, segregated by profile and wallet.
    private func providerRoot(decoy: Bool) -> URL {
        directory.appending(path: decoy ? "secondary" : "primary", directoryHint: .isDirectory)
    }

    func providerDirectory(for wallet: UUID, rail: PaymentRail, session: Session) throws -> URL {
        guard session.id == currentID else { throw WalletError.locked }
        guard rail == .ark || rail == .spark else { throw WalletError.unavailable }
        var folder = providerRoot(decoy: session.decoy)
            .appending(path: wallet.uuidString, directoryHint: .isDirectory)
            .appending(path: rail.rawValue, directoryHint: .isDirectory)
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder
    }

    func removeProviderData(for wallet: WalletRecord, session: Session) throws {
        guard session.id == currentID else { throw WalletError.locked }
        try wallet.requireSettledExits()
        let folder = providerRoot(decoy: session.decoy).appending(path: wallet.id.uuidString, directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    func lock() { currentID = nil }

    func verifyOwner(session: Session, pin: String?) throws -> Bool {
        guard session.id == currentID else { throw WalletError.locked }
        var policy = try loadPolicy()
        if policy.pin == nil && !session.decoy { return policy.biometricID == nil }
        var failures = (session.decoy ? policy.decoyConfirmationFailures : policy.confirmationFailures) ?? FailureCounter()
        guard !failures.locked(), let pin else { return false }
        let wrapped = session.decoy ? policy.duress : policy.pin
        let accepted = wrapped?.unwrap(pin) == session.key
        if accepted {
            if session.decoy { policy.decoyConfirmationFailures = nil }
            else { policy.confirmationFailures = nil }
        } else {
            failures.record()
            if session.decoy { policy.decoyConfirmationFailures = failures }
            else { policy.confirmationFailures = failures }
        }
        try store(policy)
        return accepted
    }

    func verifySpendPIN(_ pin: String, expected: PINEnvelope, session: Session) throws -> Bool {
        guard session.id == currentID else { throw WalletError.locked }
        var policy = try loadPolicy()
        var failures = policy.spendFailures ?? FailureCounter()
        guard !failures.locked() else { return false }
        let accepted = expected.unwrap(pin) != nil
        if accepted { policy.spendFailures = nil }
        else {
            failures.record()
            policy.spendFailures = failures
        }
        try store(policy)
        return accepted
    }

    func verifyWalletPIN(_ pin: String, walletID: UUID, expected: PINEnvelope, session: Session) throws -> Bool {
        guard session.id == currentID else { throw WalletError.locked }
        var policy = try loadPolicy()
        var table = policy.walletFailures ?? [:]
        var failures = table[walletID] ?? FailureCounter()
        guard !failures.locked() else { return false }
        let accepted = expected.unwrap(pin) != nil
        if accepted { table[walletID] = nil }
        else {
            failures.record()
            table[walletID] = failures
        }
        policy.walletFailures = table.isEmpty ? nil : table
        try store(policy)
        return accepted
    }

    func configure(_ change: Change, session: Session) throws {
        guard currentID == session.id, !session.decoy else { throw WalletError.locked }
        var policy = try loadPolicy()
        let oldBio = policy.biometricID
        let oldDuress = policy.duress
        switch change {
        case let .pin(value):
            if let value {
                guard policy.duress?.unwrap(value) == nil, policy.wipe?.unwrap(value) == nil else {
                    throw WalletError.invalidPin
                }
                policy.pin = try PINEnvelope(pin: value, key: session.key)
            } else { policy.pin = nil }
            policy.failures = FailureCounter()
            policy.confirmationFailures = nil
        case let .biometrics(enabled):
            if enabled && oldBio == nil {
                let id = UUID().uuidString
                try keys.put(session.key, id: id, biometric: true)
                policy.biometricID = id
            } else if !enabled { policy.biometricID = nil }
        case let .addDuress(pin, wallet):
            guard policy.pin != nil || policy.biometricID != nil, policy.pin?.unwrap(pin) == nil,
                  policy.wipe?.unwrap(pin) == nil, policy.duress == nil else { throw WalletError.invalidPin }
            let owner = try read(key: session.key, decoy: false)
            let secondary = try wallet.profile(for: owner)
            let key = try Cryptography.random(32)
            policy.duress = try PINEnvelope(pin: pin, key: key)
            // The new PIN is only usable once its independently encrypted wallet exists.
            try write(secondary, key: key, decoy: true)
        case .removeDuress:
            policy.duress = nil
        case let .wipe(value):
            if let value {
                guard policy.pin?.unwrap(value) == nil, policy.duress?.unwrap(value) == nil,
                      policy.cloak?.unwrap(value) == nil else {
                    throw WalletError.invalidPin
                }
                policy.wipe = try .verifier(value)
            } else { policy.wipe = nil }
        case let .threshold(number):
            guard [0, 1, 3, 5, 10].contains(number) else { throw WalletError.invalidPin }
            policy.autoWipe = number
        case let .cloak(value):
            if let value, policy.wipe?.unwrap(value) != nil { throw WalletError.invalidPin }
            policy.cloak = try value.map(PINEnvelope.verifier)
            policy.cloakFailures = FailureCounter()
        case let .timing(seconds):
            guard [-2, -1, 0, 60, 300].contains(seconds) else { throw WalletError.invalidRequest }
            policy.lockSeconds = seconds
        case let .clipboard(mode):
            policy.clipboardMode = mode
            policy.clearClipboard = nil
        case let .randomizePINPad(enabled):
            policy.randomizePINPad = enabled
        }
        if policy.pin == nil && (policy.wipe != nil || policy.autoWipe != 0) {
            throw WalletError.invalidPin
        }
        if policy.pin == nil && policy.biometricID == nil {
            guard policy.duress == nil else { throw WalletError.invalidPin }
            policy.unprotectedKey = session.key
            if policy.cloak == nil && policy.lockSeconds == -1 { policy.lockSeconds = 0 }
        } else { policy.unprotectedKey = nil }
        do { try store(policy) }
        catch {
            if oldDuress == nil && policy.duress != nil { try? FileManager.default.removeItem(at: file(decoy: true)) }
            if let added = policy.biometricID, added != oldBio { try? keys.delete(added) }
            throw error
        }
        if let oldBio, policy.biometricID != oldBio { try keys.delete(oldBio) }
        if oldDuress != nil && policy.duress == nil {
            for url in [file(decoy: true), providerRoot(decoy: true)] where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    func erase() throws {
        currentID = nil
        try keys.delete(nil)
        lastAppearance = LockAppearance()
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }
}
