import Foundation

enum WalletFile {
    static func read(_ url: URL, maximum: Int) throws -> Data {
        guard url.isFileURL, (1...ArkArchive.maxBytes).contains(maximum) else { throw WalletError.invalidFile }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var result = Data()
        while let chunk = try handle.read(upToCount: min(65_536, maximum + 1 - result.count)), !chunk.isEmpty {
            result.append(chunk)
            guard result.count <= maximum else { throw WalletError.invalidFile }
        }
        guard !result.isEmpty else { throw WalletError.invalidFile }
        return result
    }
}

#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct ExportDocument: FileDocument, Identifiable {
    static let readableContentTypes: [UTType] = [.data]
    let id = UUID()
    var bytes: Data
    var name: String
    init(_ bytes: Data, name: String) {
        self.bytes = bytes
        self.name = name
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw WalletError.invalidFile }
        bytes = data
        name = configuration.file.preferredFilename ?? "Ibis"
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

private struct WalletExport: ViewModifier {
    @EnvironmentObject private var model: WalletModel
    @Binding var document: ExportDocument?

    func body(content: Content) -> some View {
        let presented = Binding(get: { document != nil }, set: { if !$0 { document = nil } })
        return content.fileExporter(isPresented: presented, document: document, contentType: .data,
                                    defaultFilename: document?.name) { result in
            document = nil
            if case .failure(let error) = result, !error.isUserCancelled {
                model.report(WalletError.storage)
            }
        }
    }
}

extension View {
    func walletExport(_ document: Binding<ExportDocument?>) -> some View {
        modifier(WalletExport(document: document))
    }
}

extension Error {
    var isUserCancelled: Bool {
        if self is CancellationError { return true }
        let error = self as NSError
        return error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError
    }
}
#endif
