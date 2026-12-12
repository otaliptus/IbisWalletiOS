#if os(iOS)
import SwiftUI

struct ServerSettings: View {
    @EnvironmentObject private var model: WalletModel
    @State private var edit: ElectrumServer?
    @State private var liquid = false
    var body: some View {
        Page("Server Settings") {
            Picker(tr("Network"), selection: $liquid) {
                Text("Bitcoin").tag(false)
                Text("Liquid").tag(true)
            }.pickerStyle(.segmented)
            if (liquid && model.rail == .liquid) || (!liquid && model.rail == .bitcoin) {
                Panel {
                    HStack {
                        if model.status.working { ProgressView() }
                        Text(tr(model.status.rawValue)).foregroundStyle(model.status.active ? Ibis.green : Ibis.muted)
                        Spacer()
                        if model.status.active || model.status.working {
                            Button(tr("Disconnect")) { model.disconnect() }
                        }
                    }
                    if !liquid {
                        Toggle(tr("Use Tor"), isOn: model.preference(\.tor)).tint(Ibis.orange)
                            .onChange(of: model.preferences.tor) { model.disconnect() }
                    }
                    if model.status == .online {
                        Button(tr("Full sync")) { model.sync(full: true) }.buttonStyle(ActionStyle(filled: false))
                    }
                }
            }
            if liquid {
                Toggle(tr("Use Tor"), isOn: model.preference(\.liquidTor)).tint(PaymentRail.liquid.tint)
                    .onChange(of: model.preferences.liquidTor) { if model.rail == .liquid { model.disconnect() } }
            } else if model.rail != .bitcoin {
                Toggle(tr("Use Tor"), isOn: model.preference(\.tor)).tint(Ibis.orange)
            }
            Panel("Electrum Servers") {
                ForEach(liquid ? model.preferences.liquidServers : model.preferences.bitcoinServers) { server in
                    HStack {
                        Button {
                            if liquid {
                                if model.rail == .liquid { model.connectLiquid(server) }
                                else { model.profile.preferences.liquidServerID = server.id; model.save() }
                            } else if model.rail == .bitcoin { model.connect(server) }
                            else { model.profile.preferences.bitcoinServerID = server.id; model.save() }
                        } label: {
                            HStack {
                                Image(systemName: selected(server) ? "checkmark.circle.fill" : "circle")
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(server.name.nonempty ?? server.host).foregroundStyle(Ibis.primary)
                                    Hint("\(server.host):\(server.port) · \(server.useSsl ? "TLS" : "TCP")\(server.useTor || server.onion ? " · Tor" : "")")
                                        .lineLimit(2)
                                }
                                Spacer()
                            }.frame(minHeight: 52).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("server.connect.\(server.host).\(server.port)")
                        .disabled(model.status.working || model.spending)
                        Button { edit = server } label: { Image(systemName: "pencil").frame(width: 36, height: 44) }
                            .accessibilityLabel(tr("Edit")).disabled(model.status.working || model.spending)
                    }
                }
                Button { edit = ElectrumServer(name: "", url: "", port: liquid ? 995 : 50002) } label: {
                    Label(tr("Add server"), systemImage: "plus")
                }.buttonStyle(ActionStyle(filled: false))
                if !liquid && model.rail == .bitcoin { Hint("Tap a server to connect and sync. No server is contacted on first launch.") }
                Toggle(tr("Switch servers automatically"),
                       isOn: liquid ? model.preference(\.automaticLiquid) : model.preference(\.automaticBitcoin))
                    .disabled(model.status.working)
                if liquid ? model.preferences.automaticLiquid : model.preferences.automaticBitcoin {
                    Hint("If a sync fails, other saved servers may see wallet activity. Tor and TLS requirements stay in effect.")
                }
            }
            ExplorerOptions(rail: liquid ? .liquid : .bitcoin)
            MarketOptionsView(bitcoinFees: !liquid)
        }
        .onAppear { liquid = model.rail == .liquid }
        .sheet(item: $edit) { server in ServerEditor(server: server, liquid: liquid) }
    }

    private func selected(_ item: ElectrumServer) -> Bool {
        liquid ? model.preferences.liquidServerID == item.id : model.preferences.bitcoinServerID == item.id
    }
}

struct ServerEditor: View {
    @EnvironmentObject private var model: WalletModel
    @Environment(\.dismiss) private var dismiss
    @State var server: ElectrumServer
    let liquid: Bool
    @State private var port = ""
    @State private var failure = false
    @State private var testID: UUID?
    @State private var testResult: ElectrumConnectionTest?

    private var forceTor: Bool { liquid ? model.preferences.liquidTor : model.preferences.tor }

    private func checkedServer() throws -> ElectrumServer {
        var edited = server
        edited.port = Int(port) ?? 0
        return try ServerInput(server.url).applying(to: edited)
    }

    var body: some View {
        NavigationStack {
            Page("Electrum") {
                Panel {
                    Field("Name", $server.name)
                    Field("Host", $server.url, keyboard: .URL)
                    ScanButton { data in
                        do {
                            guard let text = String(data: data, encoding: .utf8), text.utf8.count <= 512 else {
                                throw WalletError.invalidRequest
                            }
                            let scanned = ServerInput(text)
                            server = try scanned.applying(to: server)
                            if let number = scanned.port { port = String(number) }
                            failure = false
                        } catch { failure = true }
                    }
                    Field("Port", $port, keyboard: .numberPad)
                    Toggle("TLS", isOn: $server.useSsl)
                    Toggle(tr("Use Tor"), isOn: $server.useTor).disabled(server.onion)
                    if server.onion { Hint("Onion addresses always use Tor.") }
                    if let certificate = server.certificate, certificate.belongs(to: server), Int(port) == certificate.port {
                        DisclosureGroup(tr("TLS certificate")) { CopyText(text: certificate.fingerprint) }
                    }
                    if failure { Hint("Check the host and port.", color: Ibis.red) }
                }
                Button(tr("Save")) {
                    guard let checked = try? checkedServer() else {
                        failure = true
                        return
                    }
                    server = checked
                    server.url = checked.host
                    apply(removing: false)
                }.buttonStyle(ActionStyle())
                connectionTest
                if (liquid ? model.preferences.liquidServers : model.preferences.bitcoinServers).contains(where: { $0.id == server.id }) {
                    Button(tr("Delete server"), role: .destructive) { apply(removing: true) }
                        .buttonStyle(ActionStyle(filled: false, destructive: true))
                }
            }
            .toolbar { Button(tr("Cancel")) { dismiss() } }
        }
        .onAppear { port = String(server.port) }
        .onChange(of: server) { resetTest() }
        .onChange(of: port) { resetTest() }
        .onChange(of: forceTor) { resetTest() }
        .task(id: testID) {
            guard let id = testID else { return }
            guard let candidate = try? checkedServer() else { failure = true; testID = nil; return }
            let result = await ElectrumConnectionTest.run(candidate, forceTor: forceTor)
            guard !Task.isCancelled, testID == id else { return }
            testResult = result
            testID = nil
        }
    }

    private func resetTest() {
        testID = nil
        testResult = nil
        failure = false
    }

    @ViewBuilder private var connectionTest: some View {
        if testID != nil {
            HStack {
                ProgressView()
                Text(tr("Testing..."))
                Spacer()
                Button(tr("Cancel")) { resetTest() }
            }
        } else {
            Button(tr("Test connection")) {
                resetTest()
                testID = UUID()
            }
            .buttonStyle(ActionStyle(filled: false))
            .accessibilityIdentifier("server.test")
        }
        if let testResult {
            Panel {
                switch testResult {
                case let .connected(version, height):
                    Label(tr("Connected"), systemImage: "checkmark.circle").foregroundStyle(Ibis.green)
                    if let version { Text(verbatim: version) }
                    if let height { LabeledContent(tr("Block height"), value: String(height)) }
                case .needsTrust: Hint(WalletError.reviewCertificate.rawValue, color: Ibis.amber)
                case .certificateChanged: Hint("Certificate changed - review before connecting", color: Ibis.red)
                case let .failed(detail):
                    Hint("Connection failed", color: Ibis.red)
                    if let detail { Text(verbatim: detail) }
                }
            }
        }
    }

    private func apply(removing: Bool) {
        let path: WritableKeyPath<Preferences, [ElectrumServer]> = liquid ? \.liquidServers : \.bitcoinServers
        let current: WritableKeyPath<Preferences, String?> = liquid ? \.liquidServerID : \.bitcoinServerID
        var prefs = model.preferences
        var servers = prefs[keyPath: path]
        let index = servers.firstIndex { $0.id == server.id }
        if let index { servers.remove(at: index) }
        if !removing { servers.insert(server, at: index ?? servers.endIndex) }
        if prefs[keyPath: current] == server.id {
            if removing { prefs[keyPath: current] = nil }
            model.disconnect()
        }
        prefs[keyPath: path] = servers
        model.profile.preferences = prefs
        model.save()
        dismiss()
    }
}
#endif
