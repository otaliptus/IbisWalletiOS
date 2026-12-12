#if os(iOS)
@preconcurrency import CoreNFC
import SwiftUI

@MainActor
final class NFCSession: NSObject, ObservableObject, @preconcurrency NFCNDEFReaderSessionDelegate {
    static var available: Bool {
        // Development profiles without NFC can still test QR and file transfers.
        #if targetEnvironment(simulator) || IBIS_NO_NFC
        false
        #else
        NFCNDEFReaderSession.readingAvailable
        #endif
    }

    private var reader: NFCNDEFReaderSession?
    private var output: NFCNDEFMessage?
    private var onRead: ((NFCTransfer.Receipt) -> Void)?
    private var task: Task<Void, Never>?

    func read(_ receive: @escaping (NFCTransfer.Receipt) -> Void) throws {
        guard reader == nil else { throw WalletError.unavailable }
        onRead = receive
        try begin()
    }

    func write(_ content: NFCTransfer.Content) throws {
        guard reader == nil else { throw WalletError.unavailable }
        let items = try NFCTransfer.records(for: content).map { record in
            NFCNDEFPayload(format: record.format == .external ? .nfcExternal : .nfcWellKnown,
                           type: Data(record.type.utf8), identifier: Data(), payload: record.payload)
        }
        output = NFCNDEFMessage(records: items)
        try begin()
    }

    private func begin() throws {
        guard Self.available else { clear(); throw WalletError.unavailable }
        let session = NFCNDEFReaderSession(delegate: self, queue: .main, invalidateAfterFirstRead: false)
        session.alertMessage = tr(output == nil ? "Hold the top of your iPhone near the NFC tag." :
            "Hold the top of your iPhone near the writable NFC tag.")
        reader = session
        session.begin()
    }

    func cancel() {
        reader?.invalidate()
        clear()
    }

    private func clear() {
        task?.cancel()
        task = nil
        reader = nil
        output = nil
        onRead = nil
    }

    func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        if session === reader { clear() }
    }

    func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {
        guard session === reader, output == nil, messages.count == 1, let message = messages.first else { return }
        finishRead(message, session: session)
    }

    func readerSession(_ session: NFCNDEFReaderSession, didDetect tags: [NFCNDEFTag]) {
        guard session === reader, task == nil else { return }
        guard tags.count == 1, let tag = tags.first else {
            session.alertMessage = tr("Move other tags away and try again.")
            session.restartPolling()
            return
        }
        task = Task {
            do {
                try await session.connect(to: tag)
                try Task.checkCancellation()
                let (status, capacity) = try await tag.queryNDEFStatus()
                try Task.checkCancellation()
                guard session === reader else { return }
                if let output {
                    guard status == .readWrite, output.length <= capacity else { throw WalletError.nfcWrite }
                    try await tag.writeNDEF(output)
                    guard session === reader else { return }
                    session.alertMessage = tr("NFC tag written")
                    session.invalidate()
                    clear()
                } else {
                    guard status == .readOnly || status == .readWrite else { throw WalletError.nfcRead }
                    let message = try await tag.readNDEF()
                    finishRead(message, session: session)
                }
            } catch {
                guard session === reader else { return }
                let fallback: WalletError = output == nil ? .nfcRead : .nfcWrite
                session.invalidate(errorMessage: tr((error as? WalletError ?? fallback).rawValue))
                clear()
            }
        }
    }

    private func finishRead(_ message: NFCNDEFMessage, session: NFCNDEFReaderSession) {
        guard session === reader else { return }
        do {
            let records = message.records.compactMap { record -> TagRecord? in
                guard let format = TagRecord.Format(rawValue: record.typeNameFormat.rawValue),
                      let type = String(data: record.type, encoding: .utf8) else { return nil }
                return TagRecord(format: format, type: type, payload: record.payload)
            }
            let receipt = try NFCTransfer.parse(records)
            let receive = onRead
            session.alertMessage = tr(receipt.verified ? "Checksum verified" : "NFC tag read")
            session.invalidate()
            clear()
            receive?(receipt)
        } catch {
            session.invalidate(errorMessage: tr((error as? WalletError ?? .nfcRead).rawValue))
            clear()
        }
    }
}

struct NFCReadButton: View {
    @EnvironmentObject private var model: WalletModel
    @StateObject private var session = NFCSession()
    let receive: (Data) -> Void
    @State private var pending: String?

    var body: some View {
        if model.preferences.nfc && NFCSession.available {
            Button {
                let wallet = model.current?.id
                let rail = model.rail
                do {
                    try session.read { receipt in
                        guard model.phase == .wallet, !model.lockedWallet,
                              model.current?.id == wallet, model.rail == rail else { return }
                        if case .request(let request) = receipt.content {
                            pending = request
                        } else { receive(receipt.data) }
                    }
                } catch { model.report(error) }
            } label: { Label(tr("Read NFC"), systemImage: "wave.3.right.circle").labelStyle(.iconOnly) }
                .frame(minWidth: 42, minHeight: 44)
                .alert(tr("Received via NFC"), isPresented: Binding(
                    get: { pending != nil }, set: { if !$0 { pending = nil } }
                ), presenting: pending) { request in
                    Button(tr("Cancel"), role: .cancel) {}
                    Button(tr("Continue")) {
                        guard model.phase == .wallet, !model.lockedWallet else { return }
                        receive(Data(request.utf8))
                    }
                } message: { request in
                    Text(verbatim: tr("Verify the recipient before sending.") + "\n\n" + request)
                }
                .onDisappear { pending = nil; session.cancel() }
        }
    }
}

struct NFCWriteButton: View {
    @EnvironmentObject private var model: WalletModel
    @StateObject private var session = NFCSession()
    @State private var confirm = false
    let content: NFCTransfer.Content

    var body: some View {
        if model.preferences.nfc && NFCSession.available {
            if case .psbt(let data) = content, data.count > NFCTransfer.maxBytes {
                Hint("This PSBT is too large for NFC. Use QR or file export.")
            } else {
                Button { confirm = true } label: { Label(tr("Write NFC"), systemImage: "wave.3.right.circle") }
                    .confirmationDialog(tr("Overwrite the NFC tag?"), isPresented: $confirm, titleVisibility: .visible) {
                        Button(tr("Write NFC"), role: .destructive) {
                            do { try session.write(content) } catch { model.report(error) }
                        }
                    } message: { Text(tr("The tag will contain unencrypted data. Anyone with the tag can read it.")) }
                    .onDisappear { session.cancel() }
            }
        }
    }
}
#endif
