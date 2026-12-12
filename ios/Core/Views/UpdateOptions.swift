#if os(iOS)
import SwiftUI

struct UpdateOptions: View {
    @EnvironmentObject private var model: WalletModel
    @State private var browse = false

    var body: some View {
        if model.session?.decoy == false {
            Panel("App updates") {
                LabeledContent(tr("Installed version"), value: AppRelease.installed)
                Toggle(tr("Check GitHub for app updates"), isOn: model.preference(\.checkUpdates))
                Hint("Checks the Ibis Wallet releases on GitHub for new iOS versions.")
                switch model.updateStatus {
                case .idle: EmptyView()
                case .checking: ProgressView()
                case .current: Hint("No newer iOS release found.")
                case .failed: Hint("Unable to check for updates.", color: Ibis.amber)
                case .available(let release):
                    LabeledContent(tr("Available version"), value: release.tag)
                    if !release.notes.isEmpty {
                        DisclosureGroup(tr("Release notes")) {
                            Text(verbatim: release.notes).font(Ibis.font(14)).textSelection(.enabled)
                        }
                    }
                    Button(tr("View release on GitHub")) { browse = true }
                        .buttonStyle(ActionStyle(filled: false))
                        .sheet(isPresented: $browse) {
                            ExplorerPage(url: release.page, tor: model.serviceUsesTor)
                        }
                    if model.newRelease != nil {
                        Button(tr("Dismiss update")) { model.acknowledgeRelease(release.tag) }
                    }
                }
                Button(tr("Check now")) { Task { await model.checkVersion(automatic: false) } }
                    .buttonStyle(ActionStyle(filled: false))
                    .disabled(model.updateStatus == .checking)
            }
        }
    }
}
#endif
