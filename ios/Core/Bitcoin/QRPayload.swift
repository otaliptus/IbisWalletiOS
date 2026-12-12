import CoreImage
import Foundation
import ImageIO
import Vision

/// Preserve binary CompactSeedQR entropy. Text conversion can replace zero
/// bytes and invalid UTF-8 before the mnemonic checksum is reconstructed.
struct QRPayload {
    let text: String?
    let bytes: Data?

    init(_ observation: VNBarcodeObservation) {
        text = observation.payloadStringValue
        let descriptor = observation.barcodeDescriptor as? CIQRCodeDescriptor
        bytes = descriptor.flatMap(Self.compactPayload) ?? observation.payloadData
    }

    private init(_ feature: CIQRCodeFeature) {
        text = feature.messageString
        bytes = feature.symbolDescriptor.flatMap(Self.compactPayload)
    }

    /// Vision can expose a truncated or empty text representation of binary
    /// entropy. CompactSeedQR uses one byte-mode segment with an 8-bit length.
    /// The length is offset by four bits, as is each following payload byte.
    private static func compactPayload(_ descriptor: CIQRCodeDescriptor) -> Data? {
        let data = descriptor.errorCorrectedPayload
        guard (1...9).contains(descriptor.symbolVersion), data.count >= 2, data[0] >> 4 == 4 else {
            return nil
        }
        let count = Int((data[0] << 4) | (data[1] >> 4))
        guard count == 16 || count == 32, data.count >= count + 2,
              data[count + 1] & 15 == 0 else { return nil }
        return Data((1...count).map { (data[$0] << 4) | (data[$0 + 1] >> 4) })
    }

    static func readImage(_ data: Data) throws -> Self {
        guard data.count <= 25_000_000, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw WalletError.invalidFile
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw WalletError.invalidFile
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            // Vision can be unable to create its inference context, notably
            // on simulators. Use the same one-code policy on the CPU path.
            let context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
            guard let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: context,
                                            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else {
                throw WalletError.invalidFile
            }
            let results = detector.features(in: CIImage(cgImage: image))
            guard results.count == 1, let code = results.first as? CIQRCodeFeature else {
                throw WalletError.invalidFile
            }
            return Self(code)
        }
        guard let results = request.results, results.count == 1, let observation = results.first else {
            throw WalletError.invalidFile
        }
        return Self(observation)
    }

    func transfer(using scanner: QRTransfer, account: URAccount?) throws -> Data? {
        if case .wallet = account, let bytes, [16, 32].contains(bytes.count),
           bytes.contains(where: { !(32...126).contains($0) }) {
            return bytes
        }
        guard let text = text ?? bytes.flatMap({ String(data: $0, encoding: .utf8) }) else {
            throw WalletError.invalidFile
        }
        return try scanner.accept(text, account: account)
    }
}
