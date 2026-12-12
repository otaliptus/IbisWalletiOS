import Bark
import Foundation

/// A mailbox scan covers the whole wallet. A targeted retry only describes the
/// requested VTXOs, so it must never replace unrelated recovery results.
struct ArkRecovery: Codable, Equatable {
    enum Issue: String, Codable {
        case notStarted, pending, notApplied
    }

    private(set) var recovered: UInt64 = 0
    private(set) var missing: [String] = []
    private(set) var failed: [String] = []
    private(set) var complete = false
    // Older encrypted profiles contain only the four fields above.
    private(set) var recoveredIDs: [String]?
    private(set) var foreign: [String]?
    private(set) var abandoned: [String]?
    private(set) var skipped: [String]?
    private(set) var exited: [String]?
    private(set) var approximateAmount: Bool?
    private(set) var issue: Issue?
    private(set) var rescanned: Date?

    var retryIDs: [String] { Self.unique(failed + (foreign ?? []) + (abandoned ?? [])) }

    init(_ report: RecoveryReport, issue: Issue? = nil, rescanned: Date? = nil) {
        recovered = report.recovered.totalSats
        recoveredIDs = Self.unique(report.recovered.vtxoIds)
        missing = Self.unique(report.notFound.vtxoIds)
        failed = Self.unique(report.failed.vtxoIds)
        foreign = Self.unique(report.foreign.vtxoIds)
        abandoned = Self.unique(report.abandoned.vtxoIds)
        skipped = Self.unique(report.skipped.vtxoIds)
        exited = Self.unique(report.exited.vtxoIds)
        self.issue = issue
        self.rescanned = rescanned
        complete = report.isComplete && retryIDs.isEmpty && issue == nil
    }

    private init(issue: Issue) { self.issue = issue }

    static func opened(_ status: RecoveryStatus, expected: Bool, prior: Self?) -> Self? {
        switch status {
        case .notRun: return expected ? Self(issue: .notStarted) : prior
        case .failed: return Self(issue: .notStarted)
        case .inProgress(let report): return Self(report, issue: .pending)
        case .completed(let report): return Self(report)
        }
    }

    /// The SDK's initial recovery status never changes after open. Only use its
    /// live pending report while a scan is in progress.
    mutating func updatePending(_ pending: RecoveryReport?) {
        guard issue == .pending else { return }
        if let pending {
            self = Self(pending, issue: .pending)
        } else {
            issue = nil
            // Bark can finish a resumed scan without returning a final report.
            // Keep undecided IDs visible until a targeted retry resolves them.
            complete = retryIDs.isEmpty
        }
    }

    mutating func checkImport(hasLiveFunds: Bool) {
        guard issue == nil || issue == .notApplied, recoveredIDs?.isEmpty == false else { return }
        if !hasLiveFunds {
            issue = .notApplied
            complete = false
        } else if issue == .notApplied {
            issue = nil
            complete = retryIDs.isEmpty
        }
    }

    mutating func checkRescan(held: Set<String>) {
        let absent = (recoveredIDs ?? []).filter { !held.contains($0) }
        guard !absent.isEmpty else { return }
        failed = Self.unique(failed + absent)
        recoveredIDs = recoveredIDs?.filter { held.contains($0) }
        approximateAmount = true
        complete = false
        issue = .notApplied
    }

    func merging(_ report: RecoveryReport, retried ids: [String]) -> Self {
        let retry = Self(report)
        let requested = Set(Self.unique(ids))
        guard !requested.isEmpty else { return self }
        // Keep IDs omitted from a partial response in their old buckets.
        let decided = Set(retry.allIDs)
        func merge(_ original: [String]?, _ next: [String]?) -> [String] {
            Self.unique((original ?? []).filter { !decided.contains($0) } + (next ?? []))
        }

        var result = self
        let old = Set(recoveredIDs ?? [])
        let kept = old.subtracting(decided)
        result.recoveredIDs = merge(recoveredIDs, retry.recoveredIDs)
        if kept.isEmpty && recoveredIDs != nil {
            result.recovered = retry.recovered
            result.approximateAmount = false
        } else if kept == old, recovered <= AmountUnit.maxMoney,
                  retry.recovered <= AmountUnit.maxMoney - recovered {
            result.recovered = recovered + retry.recovered
        } else {
            // The SDK exposes one sum per bucket, with no per-id amounts.
            result.approximateAmount = true
        }
        result.missing = merge(missing, retry.missing)
        result.failed = merge(failed, retry.failed)
        result.foreign = merge(foreign, retry.foreign)
        result.abandoned = merge(abandoned, retry.abandoned)
        result.skipped = merge(skipped, retry.skipped)
        result.exited = merge(exited, retry.exited)
        let unanswered = requested.subtracting(decided).subtracting(allIDs)
        result.failed.append(contentsOf: unanswered.sorted())
        if result.issue == .notApplied && result.failed.isEmpty { result.issue = nil }
        result.complete = result.issue == nil && result.retryIDs.isEmpty && report.isComplete
        return result
    }

    private var allIDs: [String] {
        let handled = (recoveredIDs ?? []) + (skipped ?? []) + (exited ?? [])
        return handled + retryIDs + missing
    }

    static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.map(\.trimmed).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

extension ArkKeyHistory {
    var recoveryGap: UInt32 {
        guard let highest else { return 1_024 }
        return max(250, min(highest, 1_016) + 8)
    }
}
