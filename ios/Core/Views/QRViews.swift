#if os(iOS)
import AVFoundation
import CoreImage.CIFilterBuiltins
import PhotosUI
import SwiftUI
import VisionKit

struct QRCodeView: View {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private let frames: [String]
    private let dimension: CGFloat
    private let delay: Int
    private let brightness: CGFloat?

    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fullscreen = false
    @State private var index = 0
    @State private var paused = false
    @State private var started = false
    @State private var originalBrightness: CGFloat?

    init(content: String, dimension: CGFloat = 240) {
        frames = [content]
        self.dimension = dimension
        delay = 0
        brightness = nil
    }

    init(frames: [String], delay: Int, brightness: CGFloat) {
        self.frames = frames
        dimension = 330
        self.delay = delay
        self.brightness = min(1, max(0.2, brightness))
    }

    static func render(_ payload: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage else { return nil }
        return context.createCGImage(output, from: output.extent)
    }

    var body: some View {
        player(enlarged: false)
            .fullScreenCover(isPresented: $fullscreen) {
                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        Button(tr("Close")) { fullscreen = false }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("qr.close")
                    }
                    Spacer()
                    player(enlarged: true)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .background(.black)
                .preferredColorScheme(.dark)
            }
    }

    private func player(enlarged: Bool) -> some View {
        let visible = enlarged == fullscreen && phase == .active
        let playing = visible && frames.count > 1 && !paused
        return VStack(spacing: 12) {
            if frames.indices.contains(index), let image = Self.render(frames[index]) {
                Button { fullscreen.toggle() } label: {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none).resizable().scaledToFit()
                        .padding(18).background(.white, in: RoundedRectangle(cornerRadius: 10))
                        .frame(maxWidth: enlarged ? .infinity : dimension, maxHeight: enlarged ? .infinity : dimension)
                        .aspectRatio(1, contentMode: .fit)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr(enlarged ? "Enlarged QR Code" : "QR Code - Tap to enlarge"))
                .accessibilityIdentifier(enlarged ? "qr.enlarged" : "qr.expand")
                .privacySensitive()
                if frames.count > 1 { controls }
            } else { Hint("Data too large for a QR code", color: Ibis.red) }
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            if !started {
                paused = reduceMotion
                started = true
            }
            updateBrightness(visible)
        }
        .onChange(of: visible) { updateBrightness(visible) }
        .onDisappear {
            if enlarged == fullscreen { updateBrightness(false) }
        }
        .task(id: playing) {
            guard playing else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                if !paused && enlarged == fullscreen { advance(1) }
            }
        }
    }

    private var controls: some View {
        HStack {
            Button { paused = true; advance(-1) } label: {
                Image(systemName: "backward.frame").frame(width: 44, height: 44)
            }
            .accessibilityLabel(tr("Previous frame"))
            Spacer()
            Button { paused.toggle() } label: {
                Label("\(index + 1) / \(frames.count)", systemImage: paused ? "play" : "pause")
                    .monospacedDigit().frame(minHeight: 44)
            }
            .accessibilityLabel(tr(paused ? "Resume animation" : "Pause animation"))
            .accessibilityValue("\(index + 1) / \(frames.count)")
            .accessibilityIdentifier("qr.playback")
            Spacer()
            Button { paused = true; advance(1) } label: {
                Image(systemName: "forward.frame").frame(width: 44, height: 44)
            }
            .accessibilityLabel(tr("Next frame"))
        }
        .frame(maxWidth: 420)
    }

    private func updateBrightness(_ visible: Bool) {
        guard let brightness else { return }
        if visible {
            if originalBrightness == nil { originalBrightness = UIScreen.main.brightness }
            UIScreen.main.brightness = brightness
        } else if let originalBrightness {
            UIScreen.main.brightness = originalBrightness
            self.originalBrightness = nil
        }
    }

    private func advance(_ direction: Int) {
        guard !frames.isEmpty else { return }
        index = (index + direction + frames.count) % frames.count
    }
}

struct AnimatedTransfer: View {
    @EnvironmentObject private var model: WalletModel
    let data: Data
    var type = "crypto-psbt"

    private struct FrameSource: Hashable {
        let format: QRFormat
        let type: String
        let data: Data
        let length: Int
    }

    @State private var format = QRFormat.ur
    @State private var frames = [String]()

    var body: some View {
        let density = model.preferences.density
        let length = density.fragmentLength(count: data.count, liquid: type == "bytes")
        let source = FrameSource(format: format, type: type, data: data, length: length)
        VStack(spacing: 12) {
            Picker(tr("Format"), selection: $format) {
                ForEach(QRFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if frames.isEmpty { Hint("Data too large for this format") }
            else {
                QRCodeView(frames: frames, delay: density.delay, brightness: model.preferences.qrBrightness)
                    .id(source)
            }
        }
        .task(id: source) {
            frames = (try? QRTransfer.frames(data, format: format, density: length, type: type)) ?? []
        }
    }
}

struct ScanButton: View {
    var title = "Scan QR"
    var nfc = false
    var account: URAccount?
    let receive: (Data) -> Void
    @State private var presented = false
    @State private var result: Data?

    var body: some View {
        if nfc { NFCReadButton(receive: receive) }
        Button { presented = true } label: { Label(tr(title), systemImage: "qrcode.viewfinder") }
            .sheet(isPresented: $presented, onDismiss: {
                guard let result else { return }
                self.result = nil
                receive(result)
            }) {
                ScanSheet(account: account) { data in
                    result = data
                    presented = false
                }
            }
    }
}

private struct ScanSheet: View {
    let account: URAccount?
    let receive: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scanner = QRTransfer()
    @State private var progress = 0.0
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var failed = false
    @State private var complete = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var cameraReady = false
    @State private var cameraDenied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if cameraReady {
                    CameraReader(found: accept, unavailable: { cameraReady = false })
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                } else {
                    Spacer()
                    Image(systemName: "qrcode.viewfinder").font(.system(size: 80)).foregroundStyle(Ibis.muted)
                    Hint("Camera unavailable")
                    if cameraDenied, let settings = URL(string: UIApplication.openSettingsURLString) {
                        Button(tr("Open Settings")) { openURL(settings) }
                    } else if DataScannerViewController.isSupported {
                        Button(tr("Retry")) { Task { await checkCamera() } }
                    }
                    Spacer()
                }
                if progress > 0 {
                    ProgressView(value: progress)
                        .accessibilityLabel(tr("Scan QR"))
                    Button(tr("Restart")) {
                        scanner = QRTransfer()
                        progress = 0
                        failed = false
                    }
                }
                if failed { Hint("Invalid QR code", color: Ibis.red) }
                let photoTitle = tr("Import image")
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label(photoTitle, systemImage: "photo")
                }
                .onChange(of: selectedPhoto) {
                    Task {
                        defer { selectedPhoto = nil }
                        guard let data = try? await selectedPhoto?.loadTransferable(type: Data.self),
                              let payload = try? await Task.detached(operation: {
                                  try QRPayload.readImage(data)
                              }).value else { failed = true; return }
                        accept(payload)
                    }
                }
            }.padding()
            .task(id: scenePhase) {
                guard scenePhase == .active else { cameraReady = false; return }
                await checkCamera()
            }
            .navigationTitle(tr("Scan QR"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr("Cancel")) { dismiss() } }
        }
    }

    private func checkCamera() async {
        guard DataScannerViewController.isSupported else { return }
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        guard !Task.isCancelled, scenePhase == .active else { return }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        cameraDenied = status == .denied
        cameraReady = status == .authorized && DataScannerViewController.isAvailable
    }

    private func accept(_ payload: QRPayload) {
        guard !complete else { return }
        do {
            if let data = try payload.transfer(using: scanner, account: account) { complete = true; receive(data) }
            progress = scanner.progress
            failed = false
        } catch { scanner = QRTransfer(); progress = 0; failed = true }
    }
}

private struct CameraReader: UIViewControllerRepresentable {
    let found: (QRPayload) -> Void
    let unavailable: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(found: found, unavailable: unavailable) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let view = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                             qualityLevel: .accurate, recognizesMultipleItems: false,
                                             isHighFrameRateTrackingEnabled: true)
        view.delegate = context.coordinator
        do { try view.startScanning() }
        catch { Task { @MainActor in unavailable() } }
        return view
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (QRPayload) -> Void
        let unavailable: () -> Void
        init(found: @escaping (QRPayload) -> Void, unavailable: @escaping () -> Void) {
            self.found = found
            self.unavailable = unavailable
        }
        func dataScanner(_ scanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            unavailable()
        }
        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            read(items)
        }
        func dataScanner(_ scanner: DataScannerViewController, didUpdate items: [RecognizedItem], allItems: [RecognizedItem]) {
            read(items)
        }
        private func read(_ items: [RecognizedItem]) {
            for case .barcode(let code) in items {
                found(QRPayload(code.observation))
            }
        }
    }
}
#endif
