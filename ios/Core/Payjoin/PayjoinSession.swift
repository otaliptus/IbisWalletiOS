import BitcoinDevKit
import Foundation

/// Only persisted inside the encrypted profile. Never include event logs,
/// private mailboxes or signed fallback transactions in portable backups.
struct PayjoinSession: Identifiable, Codable {
    let id: UUID
    let sender: Bool
    let uri: String
    let relay: String
    let tor: Bool
    let expires: Date
    let created: Date
    let receiver: Data
    let required: Bool
    private(set) var phase: PayjoinPhase
    private(set) var events: String
    private(set) var fallback: Data?
    private(set) var proposal: String?
    private(set) var reserved: Set<String>
    var original: String?
    var rate: Double?
    var amount: UInt64?
    var label: String?
    var substitute: Data?
    // Persist the exact approved bytes before broadcasting. If the connection
    // drops, an explicit retry can only resubmit that same transaction.
    var finalTransaction: Data?
    var broadcastingFallback = false
    var finalID: String?
    var dismissed = false

    init(request: PaymentRequest, relay: PayjoinEndpoint, tor: Bool, update: PayjoinUpdate,
         original: TransactionReview? = nil, now: Date = Date()) throws {
        let invitation = try PayjoinProtocol.inspect(request)
        let isSender = original != nil
        guard update.phase == (isSender ? .postingOriginal : .awaitingOriginal),
              let host = URL(string: invitation.endpoint)?.host?.lowercased(), host != relay.host,
              !relay.onion || tor, !host.hasSuffix(".onion") || tor else { throw WalletError.invalidRequest }
        if let original {
            guard update.fallback == original.raw, original.finalized, update.receiver == invitation.receiver else {
                throw WalletError.invalidTransaction
            }
        }
        id = UUID()
        sender = isSender
        uri = request.uri
        amount = request.amount
        label = request.label
        self.relay = relay.url.absoluteString
        self.tor = tor
        expires = try invitation.expiry()
        created = now
        receiver = invitation.receiver
        required = request.payjoinRequired
        phase = update.phase
        events = update.events
        fallback = update.fallback
        self.original = original?.psbt
        rate = original?.requestedRate
        reserved = Set(original?.inputs ?? [])
    }

    var request: PaymentRequest? { try? PaymentRequest.parse(uri) }
    var fallbackID: String? {
        guard let fallback else { return nil }
        return try? Transaction(transactionBytes: fallback).computeTxid().description
    }

    var canFallback: Bool {
        guard fallback != nil, !required, finalID == nil, finalTransaction == nil,
              sender || proposal != nil else { return false }
        return ![.cancelled, .completed, .fallback, .conflicted, .postingError].contains(phase)
    }

    var active: Bool { !phase.terminal || canFallback || finalTransaction != nil }

    var deadline: Date? { phase.terminal || finalTransaction != nil ? nil : expires }

    var needsWorker: Bool {
        guard active, !phase.terminal, finalTransaction == nil else { return false }
        return phase.polling || phase == .checkingOriginal || phase == .monitoring
    }

    mutating func apply(_ update: PayjoinUpdate) throws {
        let allowed: [PayjoinPhase]
        switch phase {
        case .postingOriginal: allowed = [.awaitingProposal]
        case .awaitingProposal: allowed = [.awaitingProposal, .reviewSender]
        case .awaitingOriginal: allowed = [.awaitingOriginal, .checkingOriginal]
        case .checkingOriginal: allowed = [.reviewReceiver, .postingError]
        case .reviewReceiver: allowed = [.postingProposal]
        case .postingProposal: allowed = [.monitoring]
        case .postingError: allowed = [.failed]
        default: throw WalletError.stale
        }
        guard allowed.contains(update.phase), !update.events.isEmpty else { throw WalletError.stale }
        if let raw = update.fallback {
            guard !sender, phase == .awaitingOriginal else { throw WalletError.invalidTransaction }
            let tx = try TransactionReview(transaction: Transaction(transactionBytes: raw), wallet: nil)
            guard tx.finalized else { throw WalletError.invalidTransaction }
            fallback = raw
        }
        if update.phase == .reviewReceiver {
            guard let coin = update.reserved, let sats = update.amount, sats > 0 else {
                throw WalletError.invalidTransaction
            }
            reserved = [coin]
            amount = sats
        }
        if let psbt = update.psbt { proposal = psbt }
        phase = update.phase
        events = update.events
    }

    mutating func end(_ status: PayjoinPhase, txid: String? = nil) {
        guard status.terminal else { return }
        phase = status
        finalID = txid
        if let txid, !txid.isEmpty { finalTransaction = nil }
        if status == .cancelled { finalTransaction = nil }
        if !active {
            reserved = []
            events = ""
            original = nil
            proposal = nil
            finalTransaction = nil
        }
    }
}

extension WalletRecord {
    var nextPayjoinDeadline: Date? { payjoins?.compactMap(\.deadline).min() }

    mutating func expirePayjoins(at date: Date) -> [UUID] {
        guard var sessions = payjoins else { return [] }
        var expired = [UUID]()
        for index in sessions.indices {
            guard let deadline = sessions[index].deadline, deadline <= date else { continue }
            expired.append(sessions[index].id)
            sessions[index].end(.expired)
        }
        if !expired.isEmpty { payjoins = sessions }
        return expired
    }

    var payjoinReservations: Set<String> {
        Set((payjoins ?? []).filter(\.active).flatMap(\.reserved))
    }
}
