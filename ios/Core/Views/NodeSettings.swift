#if os(iOS)
import SwiftUI

struct NodeImportButton: View {
    @EnvironmentObject private var model: WalletModel

    var body: some View {
        Button { model.navigate(.node) } label: { Label(tr("Lightning node"), systemImage: "bolt.circle") }
            .buttonStyle(ActionStyle(filled: false)).accessibilityIdentifier("node.add")
    }
}

struct NodeSettings: View {
    @EnvironmentObject private var model: WalletModel
    let wallet: WalletRecord?
    @State private var name: String
    @State private var config: NodeConfiguration
    @State private var port: String
    @State private var connection = ""
    @State private var testing = false
    @State private var checked: NodeInfo?
    @State private var reveal = false

    init(wallet: WalletRecord? = nil) {
        self.wallet = wallet
        let config = wallet?.node ?? NodeConfiguration()
        _name = State(initialValue: wallet?.name ?? "")
        _config = State(initialValue: config)
        _port = State(initialValue: String(config.port))
    }

    var body: some View {
        Page("Lightning node") {
            Panel {
                Field("Wallet name", $name)
                LabeledPicker("Connection", selection: $config.type) {
                    ForEach(NodeConfiguration.Kind.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                Hint("Use credentials for your own node. The connection is saved in the encrypted wallet.")
                Field("Connection URL", $connection, secret: true)
                HStack {
                    ScanButton { apply(String(decoding: $0, as: UTF8.self)) }
                    Spacer()
                    Button(tr("Import")) { apply(connection) }.disabled(connection.isEmpty)
                }.frame(minHeight: 40)
            }
            Panel(config.type.name) {
                if config.type == .nwc {
                    Field("NWC URI", $config.nwcUri, secret: !reveal, multiline: true)
                    Hint("Nostr Wallet Connect supports Lightning payments only. The wallet service must support NIP-44.")
                } else {
                    Field("Host", $config.host, keyboard: .URL)
                    Field("Port", $port, keyboard: .numberPad)
                    if config.type == .lnd {
                        Field("Macaroon", $config.macaroonHex, secret: !reveal, multiline: true)
                    } else { Field("Rune", $config.rune, secret: !reveal, multiline: true) }
                    Toggle(tr("Use TLS"), isOn: $config.useTls)
                    if config.useTls {
                        Field("TLS certificate (optional)", $config.tlsCertPem, secret: !reveal, multiline: true)
                        Hint("Use the server certificate in PEM or base64 DER format. Leave blank for system trust.")
                    } else { Hint("Plain HTTP is limited to onion services and loopback.", color: Ibis.amber) }
                }
                Toggle(tr("Show credentials"), isOn: $reveal)
                Toggle(tr("Use Tor"), isOn: $config.useTor)
                if config.needsTor && !config.useTor { Hint("Onion addresses always use Tor.") }
            }
            if let checked {
                Panel("Connected") {
                    Text(checked.alias)
                    if !checked.id.isEmpty { CopyText(text: checked.id) }
                    if !checked.version.isEmpty { Hint(checked.version) }
                }
            }
            if testing { ProgressView() }
            if wallet?.nodeNeedsReview != true {
                Button(tr("Test connection")) { test() }.buttonStyle(ActionStyle(filled: false))
                    .disabled(!model.preferences.allows(.lightning))
            }
            Button(tr("Save")) { save() }.buttonStyle(ActionStyle()).disabled(name.trimmed.isEmpty)
                .accessibilityIdentifier("node.save")
        }
        .disabled(testing || model.committing || model.spending)
        .onChange(of: config.type) { old, new in
            if port == String(old.defaultPort) { port = String(new.defaultPort) }
        }
        .onChange(of: config) { checked = nil }
        .onChange(of: port) { checked = nil }
    }

    private func apply(_ value: String) {
        do {
            let parsed = try NodeConfiguration.parse(value)
            config = parsed
            port = String(parsed.port)
            connection = ""
            reveal = false
        } catch { model.report(error) }
    }

    private func settings() throws -> NodeConfiguration {
        var result = config
        if result.type != .nwc {
            guard let number = Int(port) else { throw WalletError.invalidAddress }
            result.port = number
            if !result.useTls { result.tlsCertPem = "" }
            _ = try result.pinnedCertificate()
            if !result.needsTor { try Route.direct.validate(result.baseURL()) }
        }
        return try result.normalized()
    }

    private func test() {
        testing = true
        let session = model.session?.id
        Task {
            let router = OnionRouter()
            defer { testing = false }
            do {
                let value = try settings()
                let route = try await router.route(tor: model.preferences.tor || value.needsTor)
                guard model.session?.id == session else { await router.stop(); return }
                let client = try NodeClient(configuration: value, route: route)
                let info = try await client.info()
                if model.session?.id == session { checked = info }
            } catch {
                if model.session?.id == session { model.report(error as? WalletError ?? WalletError.network) }
            }
            await router.stop()
        }
    }

    private func save() {
        Task {
            do {
                let value = try settings()
                guard let wallet else {
                    var record = WalletRecord(name: name.trimmed, source: .lightning)
                    record.node = value
                    try await model.add(record)
                    return
                }
                var next = model.profile
                guard !model.isLocked(wallet), let i = next.wallets.firstIndex(where: { $0.id == wallet.id }) else {
                    throw WalletError.locked
                }
                guard !next.wallets.contains(where: {
                    $0.id != wallet.id && ($0.name.caseInsensitiveCompare(name.trimmed) == .orderedSame || $0.node == value)
                }) else { throw WalletError.duplicate }
                if wallet.node != value {
                    next.wallets[i].nodeChain = nil
                    next.wallets[i].nodeReceiveAddress = nil
                    next.wallets[i].otherHistory = []
                    next.wallets[i].otherBalances = [:]
                    next.wallets[i].lastSync = nil
                }
                next.wallets[i].node = value
                next.wallets[i].name = name.trimmed
                try next.wallets[i].validate()
                try await model.commit(next)
                if model.current?.id == wallet.id { try model.activate() }
                model.home()
            } catch { model.report(error) }
        }
    }
}

private struct RestoredNodeReview: View {
    @EnvironmentObject private var model: WalletModel
    let record: WalletRecord
    let node: NodeConfiguration

    var body: some View {
        Hint("Check this restored connection before sending credentials to the node.", color: Ibis.amber)
        if node.type == .nwc, let connection = try? NWCConnection(node.nwcUri) {
            Hint("Public key")
            CopyText(text: connection.peer.hex)
            ForEach(connection.relays, id: \.self) { relay in
                if let host = relay.host { Text(verbatim: host) }
            }
        } else {
            LabeledContent(tr("Use TLS"), value: tr(node.useTls ? "Enabled" : "Disabled"))
            if let bytes = try? node.pinnedCertificate() {
                Hint("SHA-256")
                CopyText(text: Cryptography.sha256(bytes).hex)
            }
        }
        let tor = model.preferences.tor || node.needsTor
        LabeledContent(tr("Tor"), value: tr(tor ? "Enabled" : "Disabled"))
        Button(tr("Approve and connect")) {
            model.authorize {
                Task {
                    do {
                        try await model.approveRestoredNode(record)
                        if model.current?.id == record.id { model.connectNode() }
                    } catch { model.report(error) }
                }
            }
        }
        .buttonStyle(ActionStyle())
        .accessibilityIdentifier("node.restore.approve")
    }
}

struct NodeConnectionView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var editing = false

    var body: some View {
        Page("Lightning node") {
            if let record = model.current, let node = record.node, !model.lockedWallet {
                Panel(node.type.name) {
                    if node.type != .nwc { CopyText(text: "\(node.host):\(node.port)") }
                    LabeledContent(tr("Status"), value: tr(model.status.rawValue))
                    if let info = model.nodeInfo {
                        LabeledContent(tr("Name"), value: info.alias)
                        if !info.id.isEmpty { CopyText(text: info.id) }
                        if !info.version.isEmpty { Hint(info.version) }
                        if info.height > 0 { LabeledContent(tr("Block height"), value: String(info.height)) }
                        if !info.synced { Hint("Node is still syncing.", color: Ibis.amber) }
                        if !info.methods.isEmpty { Hint(info.methods.joined(separator: ", ")) }
                    }
                    if record.nodeNeedsReview == true {
                        RestoredNodeReview(record: record, node: node)
                    } else if model.status.active || model.status.working {
                        Button(tr("Disconnect")) { model.disconnect() }.buttonStyle(ActionStyle(filled: false))
                    } else {
                        Button(tr("Connect")) { model.connectNode() }.buttonStyle(ActionStyle())
                    }
                }
                if node.type != .nwc {
                    NavigationLink { NodeManagement() } label: { MenuRow(title: "Channels and peers", icon: "point.3.connected.trianglepath.dotted") }
                }
                Button { model.authorize { editing = true } } label: { MenuRow(title: "Edit connection", icon: "slider.horizontal.3") }
                if node.type != .nwc { ExplorerOptions(rail: .bitcoin) }
                MarketOptionsView()
            } else { Hint("Unlock your wallet to continue.") }
        }
        .disabled(model.spending)
        .navigationDestination(isPresented: $editing) {
            if let wallet = model.current, !model.lockedWallet { NodeSettings(wallet: wallet) }
        }
    }
}
#endif
