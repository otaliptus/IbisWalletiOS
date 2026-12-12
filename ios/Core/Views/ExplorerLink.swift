#if os(iOS)
import Network
import SwiftUI
import WebKit

/// No explorer request is made until the user sees the destination and confirms.
struct ExplorerLink: View {
    @EnvironmentObject private var model: WalletModel
    let reference: String
    let rail: PaymentRail
    var address = false
    @State private var confirm = false
    @State private var showing = false

    var body: some View {
        if let url = model.preferences.link(reference, rail: rail, address: address) {
            let tor = model.serviceUsesTor || url.host?.lowercased().hasSuffix(".onion") == true
            Button { confirm = true } label: {
                Label(tr("View in explorer"), systemImage: "safari")
            }.frame(minHeight: 40)
            .confirmationDialog(tr("Open explorer?"), isPresented: $confirm, titleVisibility: .visible) {
                Button(tr(tor ? "Open via Tor" : "Open")) { showing = true }
                Button(tr("Copy link")) { IbisClipboard.copy(url.absoluteString, sensitive: true) }
                Button(tr("Cancel"), role: .cancel) {}
            } message: {
                Text(tr("The explorer will see this identifier.") + "\n" + url.absoluteString)
            }
            .sheet(isPresented: $showing) { ExplorerPage(url: url, tor: tor) }
        }
    }
}

struct ExplorerPage: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL
    let tor: Bool
    @State private var router = OnionRouter()
    @State private var configuration: WKWebViewConfiguration?
    @State private var error = false
    @State private var loading = true
    @State private var attempt = UUID()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if error {
                    Spacer()
                    Hint("Unable to load explorer.", color: Ibis.amber)
                    CopyText(text: url.absoluteString, sensitive: true).padding()
                    Button(tr("Retry")) { error = false; loading = true; attempt = UUID() }
                    Spacer()
                } else if let configuration {
                    if loading { ProgressView().controlSize(.small).padding() }
                    ExplorerWebView(url: url, configuration: configuration, loading: $loading, error: $error)
                        .id(attempt)
                } else { ProgressView(tr(tor ? "Connecting to Tor" : "Loading")) }
            }
            .navigationTitle(url.host ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr("Close")) { dismiss() } }
        }
        .task(id: attempt) {
            configuration = nil
            do {
                let route = try await router.route(tor: tor)
                try Task.checkCancellation()
                try route.validate(url)
                let config = WKWebViewConfiguration()
                let store = WKWebsiteDataStore.nonPersistent()
                if tor {
                    guard let proxy = try route.proxyConfiguration() else { throw WalletError.network }
                    store.proxyConfigurations = [proxy]
                }
                config.websiteDataStore = store
                config.preferences.javaScriptCanOpenWindowsAutomatically = false
                configuration = config
            } catch { if !Task.isCancelled { self.error = true } }
        }
        .onDisappear {
            configuration = nil
            Task { await router.stop() }
        }
    }
}

private struct ExplorerWebView: UIViewRepresentable {
    let url: URL
    let configuration: WKWebViewConfiguration
    @Binding var loading: Bool
    @Binding var error: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsLinkPreview = false
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.navigationDelegate = nil
        uiView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let page: ExplorerWebView
        init(_ page: ExplorerWebView) { self.page = page }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let next = action.request.url, next.scheme == page.url.scheme, next.host == page.url.host,
                  next.port == page.url.port, next.user == nil, next.password == nil, !action.shouldPerformDownload else {
                if action.targetFrame?.isMainFrame == true && page.loading { page.error = true }
                return .cancel
            }
            return .allow
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { page.loading = false }

        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            page.error = true
        }

        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            page.error = true
        }

        func webViewWebContentProcessDidTerminate(_ view: WKWebView) { page.error = true }
    }
}
#endif
