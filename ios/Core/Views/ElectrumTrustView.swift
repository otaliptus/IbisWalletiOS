#if os(iOS)
import SwiftUI

struct ElectrumTrustView: View {
    @EnvironmentObject private var model: WalletModel
    let request: ElectrumTrustRequest
    @State private var replacing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Page("TLS certificate") {
                Panel(request.liquid ? "Liquid" : "Bitcoin") {
                    Text(verbatim: "\(request.server.host):\(request.server.port)")
                    if request.tor { Label(tr("Tor"), systemImage: "network") }
                    if let previous = request.server.certificate {
                        Hint("Certificate changed - review before connecting", color: Ibis.red)
                        Hint("Previous SHA-256")
                        CopyText(text: previous.fingerprint)
                    }
                    Hint("SHA-256")
                    CopyText(text: request.presented.fingerprint)
                    Hint("Compare this fingerprint with the one from your server operator before trusting it.", color: Ibis.amber)
                }
                if let error { Hint(error, color: Ibis.red) }
                Button(tr("Trust and connect")) {
                    if request.server.certificate == nil { accept() }
                    else { replacing = true }
                }
                .buttonStyle(ActionStyle())
                .disabled(model.committing)
                .accessibilityIdentifier("server.trust")
            }
            .toolbar { Button(tr("Cancel")) { model.dismissCertificateReview(request) } }
            .confirmationDialog(tr("Replace the saved certificate?"), isPresented: $replacing, titleVisibility: .visible) {
                Button(tr("Trust and connect"), role: .destructive) { accept() }
                Button(tr("Cancel"), role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(model.committing)
    }

    private func accept() {
        Task {
            do { try await model.approveCertificate(request) }
            catch { self.error = tr((error as? WalletError ?? .storage).rawValue) }
        }
    }
}
#endif
