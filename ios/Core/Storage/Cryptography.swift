import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Errors safe to show in the UI. Never forward a library's input-containing error.
enum WalletError: String, LocalizedError {
    case sparkConnection = "Spark connection failed"
    case sparkRequest = "Spark request failed"
    case sparkUnavailable = "Spark service unavailable"
    case sparkSelfPayment = "Spark cannot send to this wallet’s own address. Choose a different recipient."
    case sparkBelowMinimum = "Amount below minimum"
    case sparkDepositTooSmall = "Deposit too small"
    case sparkBatchAddress = "Multiple mode supports Spark addresses only"
    case sparkBatchInterrupted = "A previous multi-send may have partially settled. Check history, then reset the send flow."
    case arkBatchAddress = "Multiple mode supports Ark addresses only"
    case accountBusy = "Finish or discard pending transactions, swaps and exit plans before changing the account."
    case arkExitPending = "Ark has a pending or claimable unilateral exit. Finish the exit claim before deleting this wallet - the seed alone cannot recover in-progress exits."
    case arkMailbox = "Mailbox recovery did not run. Try Full Sync again."
    case arkKeyRecovery = "Ark could not rebuild the receive keys. Restore a recent Ark database before retrying."
    case arkArchiveKey = "This Ark backup is damaged or was created with a different recovery phrase or passphrase."
    case arkArchiveMissing = "Connect Ark once before exporting a database backup."
    case arkArchiveFolder = "Choose a writable Ark backup folder and try again."
    case storage = "Could not read or save the encrypted wallet."
    case labelName = "Enter a label between 1 and 100 characters."
    case labelDuplicate = "That label name is already in use."
    case labelInUse = "This label still has unspent outputs."
    case labelLimit = "Up to 10 labeled addresses are supported."
    case payjoinUnavailable = "Enable Payjoin in Settings and connect your Bitcoin wallet."
    case payjoinPending = "Finish or cancel the open Payjoin session first."
    case payjoinReused = "This Payjoin request was already used. Ask for a new one."
    case payjoinProposal = "The Payjoin proposal could not be verified."
    case silentUnsupported = "This server does not advertise silent payment support."
    case nfcChecksum = "NFC checksum failed. Read the tag again."
    case nfcRead = "Could not read the NFC tag."
    case nfcWrite = "Could not write the NFC tag. Check that it is writable and has enough space."
    case invalidSeed = "Check your seed words, their order and the seed format."
    case invalidDice = "Enter at least 50 rolls for 12 words or 100 for 24 words. Use digits 1 to 6."
    case invalidKey = "Check the key, network and derivation path."
    case invalidPolicy = "Check the descriptor, threshold and cosigner keys."
    case invalidAddress = "Check the address and network."
    case invalidAmount = "Enter a valid amount."
    case sparkKey = "Add your Breez Spark API key in Layer 2 Options to connect."
    case expired = "This payment request has expired."
    case amountlessInvoice = "Amountless Lightning invoices are not supported"
    case offerNeedsCLN = "BOLT12 offers require a CLN connection"
    case nodeRejected = "The node declined the request. Check the connection, permissions and available balance."
    case paymentUnknown = "Payment status is unknown. Check the transaction history before trying again."
    case invalidRequest = "Invalid or unsupported payment request."
    case invalidFile = "Invalid or unsupported file."
    case wrongPassword = "Incorrect password or damaged backup."
    case locked = "Unlock your wallet to continue."
    case duplicate = "This wallet already exists."
    case unavailable = "This operation is unavailable for this wallet."
    case offline = "Connect to a server first."
    case reviewCertificate = "Connect in Server Settings to review the Electrum certificate first."
    case network = "Could not connect. Check the server and network settings."
    case cancelled = "Operation cancelled."
    case signerNeedsParents = "Export the PSBT again with Include previous transactions turned on."
    case signerWalletChanged = "Active wallet changed since import. Re-import the PSBT before signing."
    case signerRawTransaction = "Raw transaction hex detected"
    case signerLiquid = "Liquid PSETs cannot be signed here"
    case signerHighFee = "Signing rejected: the PSBT fee is abnormally high. Verify the transaction before signing."
    case signerPreviousOutput = "Signing rejected: the PSBT's previous-transaction data does not match the input being spent."
    case signerSighash = "Signing rejected: this PSBT requests an unsafe sighash. Only SIGHASH_ALL or SIGHASH_DEFAULT is allowed."
    case invalidTransaction = "Could not verify the transaction."
    case invalidBirthday = "Enter a height above zero and at or below the chain tip."
    case noNewSignatures = "No new signatures in this file"
    case feeTooLow = "New fee rate must be higher than the current transaction fee."
    case notReplaceable = "This transaction cannot be replaced. It may not signal RBF or was already replaced in the mempool."
    case insufficientFunds = "Insufficient spendable funds for this amount and fee."
    case stale = "The wallet changed. Review the transaction again."
    case spentInputs = "Inputs already spent. Syncing - try again."
    case coinSelection = "Select spendable coins first."
    case signing = "Could not sign with this wallet."
    case declined = "Authentication failed."
    case invalidPin = "Use different PINs with 4 to 12 digits."
    case walletRequired = "Add a wallet first"
    case invalidName = "Enter a wallet name."
    var errorDescription: String? { rawValue }
}

enum Cryptography {
    static func random(_ size: Int) throws -> Data {
        guard size > 0 else { throw WalletError.storage }
        var bytes = [UInt8](repeating: 0, count: size)
        guard SecRandomCopyBytes(kSecRandomDefault, size, &bytes) == errSecSuccess else {
            throw WalletError.storage
        }
        return Data(bytes)
    }

    static func sha256(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }

    static func hmac512(key: String, data: Data) -> Data {
        Data(HMAC<SHA512>.authenticationCode(for: data, using: SymmetricKey(data: Data(key.utf8))))
    }

    static func derive(_ password: String, salt: Data, rounds: UInt32, seed: Bool = false) throws -> Data {
        let count = seed ? 64 : 32
        let function = CCPseudoRandomAlgorithm(seed ? kCCPRFHmacAlgSHA512 : kCCPRFHmacAlgSHA256)
        var bytes = [UInt8](repeating: 0, count: count)
        defer { _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let status = password.utf8CString.withUnsafeBufferPointer { input in
            salt.withUnsafeBytes { saltBuffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), input.baseAddress, input.count - 1,
                    saltBuffer.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    function, rounds, &bytes, count
                )
            }
        }
        guard status == kCCSuccess else { throw WalletError.storage }
        return Data(bytes)
    }

    static func seal(_ data: Data, with key: Data, context: String = "") throws -> Data {
        let box = try AES.GCM.seal(data, using: SymmetricKey(data: key), authenticating: Data(context.utf8))
        guard let combined = box.combined else { throw WalletError.storage }
        return combined
    }

    static func open(_ data: Data, with key: Data, context: String = "") throws -> Data {
        let box = try AES.GCM.SealedBox(combined: data)
        return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data(context.utf8))
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        let characters = Array(hex.utf8)
        guard characters.count.isMultiple(of: 2), !characters.isEmpty else { return nil }
        func nibble(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: byte - 48
            case 65...70: byte - 55
            case 97...102: byte - 87
            default: nil
            }
        }
        self.init(capacity: characters.count / 2)
        for i in stride(from: 0, to: characters.count, by: 2) {
            guard let high = nibble(characters[i]), let low = nibble(characters[i + 1]) else { return nil }
            append(high * 16 + low)
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var removingWhitespace: String { filter { !$0.isWhitespace } }
    var nonempty: String? { isEmpty ? nil : self }
    var isASCIIDigits: Bool { !isEmpty && utf8.allSatisfy { (48...57).contains($0) } }
}
