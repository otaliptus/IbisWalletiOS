#if os(iOS)
import SwiftUI

struct ArkRecoveryReportView: View {
    @EnvironmentObject private var model: WalletModel
    let report: ArkRecovery

    var body: some View {
        Panel("Recovery report") {
            Hint(report.complete ? "Recovery complete" : "Recovery is incomplete",
                 color: report.complete ? Ibis.green : Ibis.amber)
            switch report.issue {
            case .notStarted: Hint(WalletError.arkMailbox.rawValue)
            case .notApplied: Hint("Mailbox recovered VTXOs but they did not appear. Try Full Sync again.")
            case .pending: Hint("Pending")
            case nil: EmptyView()
            }
            if let date = report.rescanned {
                LabeledContent(tr("Last mailbox rescan"), value: model.preferences.displayDate(date, time: true))
            }
            if report.approximateAmount != true {
                LabeledContent(tr("Recovered"), value: model.amount(report.recovered))
            }
            group("Failed", report.failed)
            group("Unmatched keys", report.foreign)
            group("Abandoned", report.abandoned)
            group("Missing", report.missing)
            group("Recovered", report.recoveredIDs)
            group("Skipped", report.skipped)
            group("Exited", report.exited)
        }
    }

    @ViewBuilder private func group(_ label: String, _ ids: [String]?) -> some View {
        if let ids, !ids.isEmpty {
            DisclosureGroup("\(tr(label)) (\(ids.count))") {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(ids, id: \.self) { CopyText(text: $0) }
                }.padding(.top, 8)
            }
        }
    }
}
#endif
