#if os(iOS)
import SwiftUI

struct NodeManagement: View {
    @EnvironmentObject private var model: WalletModel
    @State private var channels = [NodeChannel]()
    @State private var peers = [NodePeer]()
    @State private var showingPeers = false
    @State private var refreshing = false
    @State private var unavailable = false
    @State private var reload = UUID()

    var body: some View {
        Page("Channels and peers") {
            if !model.status.active { ConnectNodeButton() }
            else {
                Picker(tr("Display"), selection: $showingPeers) {
                    Text(tr("Channels")).tag(false)
                    Text(tr("Peers")).tag(true)
                }.pickerStyle(.segmented)
                NavigationLink {
                    PeerEditor(opening: !showingPeers) { reload = UUID() }
                } label: {
                    Label(tr(showingPeers ? "Connect peer" : "Open channel"), systemImage: "plus")
                }.buttonStyle(ActionStyle())
                if refreshing { ProgressView() }
                else if unavailable { Hint("The node could not return these details. Check access permissions.") }
                else if showingPeers { peerList }
                else { channelList }
            }
        }
        .toolbar {
            Button { reload = UUID() } label: { Image(systemName: "arrow.clockwise") }
                .disabled(refreshing).accessibilityLabel(tr("Refresh"))
        }
        .task(id: reload) { await refresh() }
        .onChange(of: model.status.active) { reload = UUID() }
        .onChange(of: showingPeers) { reload = UUID() }
    }

    @ViewBuilder private var peerList: some View {
        if peers.isEmpty { Hint("No peers") }
        ForEach(peers) { peer in
            Panel {
                Text(peer.address.nonempty ?? tr("Peer")).font(Ibis.font(16, .semibold))
                CopyText(text: peer.id)
                LabeledContent(tr("Status"), value: tr(peer.connected ? "Connected" : "Disconnected"))
                LabeledContent(tr("Channels"), value: String(peer.channels))
                if let sent = peer.sent { LabeledContent(tr("Sent"), value: model.amount(sent)) }
                if let received = peer.received { LabeledContent(tr("Received"), value: model.amount(received)) }
                NavigationLink {
                    PeerEditor(opening: true, peer: peer) { reload = UUID() }
                } label: { MenuRow(title: "Open channel", icon: "plus.circle") }
                if peer.connected {
                    NavigationLink {
                        DisconnectPeer(peer: peer) { reload = UUID() }
                    } label: { MenuRow(title: "Disconnect peer", icon: "minus.circle") }
                } else {
                    NavigationLink {
                        PeerEditor(opening: false, peer: peer) { reload = UUID() }
                    } label: { MenuRow(title: "Connect peer", icon: "link") }
                }
            }
        }
    }

    @ViewBuilder private var channelList: some View {
        if channels.isEmpty { Hint("No channels") }
        ForEach(channels) { channel in
            Panel {
                HStack {
                    Circle().fill(channel.active ? Ibis.green : Ibis.muted).frame(width: 8, height: 8)
                    Text(channel.name.nonempty ?? String(channel.peer.prefix(16))).font(Ibis.font(16, .semibold))
                    Spacer()
                    if channel.isPrivate { Image(systemName: "lock") }
                }
                Hint(channel.status)
                if !model.preferences.hidden {
                    ProgressView(value: Double(min(channel.local, channel.capacity)), total: Double(max(1, channel.capacity)))
                        .tint(Ibis.orange)
                }
                LabeledContent(tr("Capacity"), value: model.amount(channel.capacity))
                LabeledContent(tr("Local balance"), value: model.amount(channel.local))
                LabeledContent(tr("Remote balance"), value: model.amount(channel.remote))
                CopyText(text: channel.id)
                if !channel.pending {
                    NavigationLink {
                        ChannelEditor(channel: channel) { reload = UUID() }
                    } label: { MenuRow(title: "Manage channel", icon: "slider.horizontal.3") }
                }
            }
        }
    }

    private func refresh() async {
        guard let client = model.nodeClient, model.status.active else { return }
        let epoch = model.networkID
        refreshing = true
        do {
            if showingPeers {
                let peers = try await client.peers()
                guard epoch == model.networkID, !Task.isCancelled else { return }
                self.peers = peers
            } else {
                let channels = try await client.channels()
                guard epoch == model.networkID, !Task.isCancelled else { return }
                self.channels = channels
            }
            unavailable = false
        } catch { if !Task.isCancelled { unavailable = true } }
        if !Task.isCancelled { refreshing = false }
    }
}

private struct PeerEditor: View {
    @EnvironmentObject private var model: WalletModel
    @Environment(\.dismiss) private var dismiss
    let opening: Bool
    let reload: () -> Void
    @State private var key: String
    @State private var host: String
    @State private var amount = ""
    @State private var push = ""
    @State private var rate = ""
    @State private var destination = ""
    @State private var isPrivate = false
    @State private var funding: ChannelFunding?
    @State private var epoch = UUID()

    init(opening: Bool, peer: NodePeer? = nil, reload: @escaping () -> Void) {
        self.opening = opening
        self.reload = reload
        _key = State(initialValue: peer?.id ?? "")
        _host = State(initialValue: peer?.connected == true ? "" : peer?.address ?? "")
    }

    var body: some View {
        Page(opening ? "Open channel" : "Connect peer") {
            Panel("Peer") {
                Field("Public key", $key, multiline: true)
                Field("Host and port", $host)
                ScanButton { apply(String(decoding: $0, as: UTF8.self)) }
                Hint("Enter a compressed public key or scan a public key followed by @host:port.")
            }
            if opening {
                Panel("Channel") {
                    Field("Capacity (sats)", $amount, keyboard: .numberPad)
                    Field("Push to peer (sats)", $push, keyboard: .numberPad)
                    if !push.isEmpty { Hint("Pushed funds belong to the peer.", color: Ibis.amber) }
                    Field("Fee rate (sat/vB)", $rate, keyboard: .decimalPad)
                    Field("Closing address (optional)", $destination, multiline: true)
                    Toggle(tr("Private channel"), isOn: $isPrivate)
                }
            }
            Button(tr(opening ? "Review" : "Connect peer")) { submit() }.buttonStyle(ActionStyle())
            if model.spending { ProgressView() }
        }
        .disabled(model.spending || !model.status.active)
        .alert(tr("Open channel?"), isPresented: Binding(get: { funding != nil }, set: { if !$0 { funding = nil } }),
               presenting: funding) { value in
            Button(tr("Open channel"), role: .destructive) {
                model.authorize(spend: true) {
                    model.performNodeAction(epoch: epoch) { try await $0.openChannel(value) }
                    completed: { reload(); dismiss() }
                }
            }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { value in
            Text("\(value.peer)\n\(tr("Capacity")) · \(value.amount) sats\n\(tr("Push to peer")) · \(value.push) sats\n\(tr("Fee rate")) · \(value.rate.map { "\($0) sat/vB" } ?? tr("Automatic"))")
        }
    }

    private func apply(_ value: String) {
        let parts = value.trimmed.components(separatedBy: "@")
        key = parts.first ?? ""
        if parts.count == 2 { host = parts[1] }
    }

    private func submit() {
        do {
            if key.contains("@") { apply(key) }
            let peer = key.trimmed
            let address = host.trimmed
            try NodeClient.validatePeer(peer, host: address)
            epoch = model.networkID
            if !opening {
                model.authorize {
                    model.performNodeAction(epoch: epoch) { try await $0.connectPeer(peer, host: address) }
                    completed: { reload(); dismiss() }
                }
                return
            }
            let value = try ChannelFunding(peer: peer, host: address, amount: AmountUnit.sats.parse(amount),
                                           push: push.isEmpty ? 0 : AmountUnit.sats.parse(push, allowZero: true),
                                           privateChannel: isPrivate, rate: rate.optionalFeeRate(), closeTo: destination.trimmed.nonempty)
            try value.validate()
            funding = value
        } catch { model.report(error) }
    }
}

private struct DisconnectPeer: View {
    @EnvironmentObject private var model: WalletModel
    @Environment(\.dismiss) private var dismiss
    let peer: NodePeer
    let reload: () -> Void
    @State private var force = false
    @State private var confirm = false

    var body: some View {
        Page("Disconnect peer") {
            Panel("Peer") {
                CopyText(text: peer.id)
                Hint(peer.address)
                if model.nodeClient?.kind == .cln { Toggle(tr("Force disconnect"), isOn: $force) }
            }
            Button(tr("Disconnect"), role: .destructive) { confirm = true }
                .buttonStyle(ActionStyle(destructive: true)).disabled(model.spending)
        }
        .confirmationDialog(tr("Disconnect peer?"), isPresented: $confirm, titleVisibility: .visible) {
            Button(tr("Disconnect"), role: .destructive) {
                let epoch = model.networkID
                let forced = force
                model.authorize {
                    model.performNodeAction(epoch: epoch) { try await $0.disconnectPeer(peer.id, force: forced) }
                    completed: { reload(); dismiss() }
                }
            }
        }
    }
}

private struct ChannelEditor: View {
    @EnvironmentObject private var model: WalletModel
    @Environment(\.dismiss) private var dismiss
    let channel: NodeChannel
    let reload: () -> Void
    @State private var base = ""
    @State private var ppm = ""
    @State private var delta = "40"
    @State private var rate = ""
    @State private var destination = ""
    @State private var force = false
    @State private var confirmClose = false
    @State private var confirmPolicy = false

    var body: some View {
        Page("Manage channel") {
            Panel("Channel") {
                CopyText(text: channel.id)
                CopyText(text: channel.peer)
                LabeledContent(tr("Local balance"), value: model.amount(channel.local))
                LabeledContent(tr("Remote balance"), value: model.amount(channel.remote))
            }
            Panel("Routing fees") {
                Field("Base fee (msat)", $base, keyboard: .numberPad)
                Field("Fee rate (ppm)", $ppm, keyboard: .numberPad)
                if model.nodeClient?.kind == .lnd { Field("CLTV delta", $delta, keyboard: .numberPad) }
                Button(tr("Update fees")) { confirmPolicy = true }.buttonStyle(ActionStyle(filled: false))
            }
            Panel("Close channel") {
                Toggle(tr("Force close"), isOn: $force)
                if force { Hint("A force close can delay access to funds and increase fees.", color: Ibis.amber) }
                else {
                    Field("Closing address (optional)", $destination, multiline: true)
                    Field("Fee rate (sat/vB)", $rate, keyboard: .decimalPad)
                }
                Button(tr("Close channel"), role: .destructive) { confirmClose = true }
                    .buttonStyle(ActionStyle(destructive: true))
            }
        }
        .disabled(model.spending || !model.status.active)
        .confirmationDialog(tr("Update this channel’s routing fees?"), isPresented: $confirmPolicy, titleVisibility: .visible) {
            Button(tr("Update fees")) { updatePolicy() }
        } message: { Text("\(base) msat · \(ppm) ppm") }
        .alert(tr(force ? "Force close channel?" : "Close channel?"), isPresented: $confirmClose) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Close channel"), role: .destructive) { close() }
        } message: { Text(channel.id + (force ? "" : "\n" + destination.trimmed)) }
    }

    private func updatePolicy() {
        guard let value = UInt64(base), let fee = UInt32(ppm), let delay = UInt32(delta) else {
            model.report(WalletError.invalidAmount)
            return
        }
        let epoch = model.networkID
        model.authorize(spend: true) {
            model.performNodeAction(epoch: epoch) { client in
                try await client.applyPolicy(channel, baseMsat: value, ppm: fee, delta: delay)
            } completed: { reload(); dismiss() }
        }
    }

    private func close() {
        do {
            let epoch = model.networkID
            let forced = force
            let address = forced ? nil : destination.trimmed.nonempty
            let fee = forced ? nil : try rate.optionalFeeRate()
            try NodeClient.validateOptions(rate: fee, address: address)
            model.authorize(spend: true) {
                model.performNodeAction(epoch: epoch) { client in
                    try await client.closeChannel(channel, force: forced, rate: fee, destination: address)
                } completed: { reload(); dismiss() }
            }
        } catch { model.report(error) }
    }
}
#endif
