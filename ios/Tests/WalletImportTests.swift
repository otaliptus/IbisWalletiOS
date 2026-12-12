import CoreImage.CIFilterBuiltins
import XCTest
@testable import IbisKit

final class WalletImportTests: XCTestCase {
    func testColdcardSpecterAndKeyOrigin() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        for type in AddressType.allCases {
            let key = try phrase.account(path: type.path)
            let fields: [AddressType: String] = [.legacy: "p2pkh", .nested: "p2sh_p2wpkh", .segwit: "p2wpkh", .taproot: "p2tr"]
            let field = try XCTUnwrap(fields[type])
            let coldcard = try JSONSerialization.data(withJSONObject: [
                "xfp": key.fingerprint.uppercased(), field: key.xpub, field + "_deriv": key.path
            ])
            let specter = try JSONSerialization.data(withJSONObject: [
                "MasterFingerprint": key.fingerprint, "ExtPubKey": key.xpub,
                "AccountKeyPath": key.path.replacingOccurrences(of: "'", with: "h")
            ])
            for data in [coldcard, specter, Data((key.origin + key.xpub).utf8)] {
                let item = try WalletImport.decode(data, preferred: type)
                guard case let .account(xpub, script, fingerprint, path) = item else { return XCTFail() }
                XCTAssertEqual(script, type)
                XCTAssertEqual(xpub, key.xpub)
                XCTAssertEqual(fingerprint, key.fingerprint)
                XCTAssertEqual(path, key.path)
            }
            let other: AddressType = type == .segwit ? .legacy : .segwit
            XCTAssertThrowsError(try WalletImport.decode(coldcard, preferred: other))
            for invalid in [
                ["xfp": "12345678]", field: key.xpub],
                ["xfp": "12345678", field: key.xpub, field + "_deriv": "m/0']xpub"],
                ["xfp": key.fingerprint, field: try XCTUnwrap(key.xprv)],
            ] {
                let malformed = try JSONSerialization.data(withJSONObject: invalid)
                XCTAssertThrowsError(try WalletImport.decode(malformed, preferred: type))
            }
        }
    }

    func testTextAndNumericSeedQR() throws {
        let phrase = SeedPhraseTests.mnemonic
        let formats = [phrase, try SeedPhrase.seedQR(phrase), String(repeating: "aban ", count: 11) + "abou"]
        for text in formats {
            guard case .words(let words, .bip39) = try WalletImport.decode(Data(text.utf8), preferred: .segwit) else {
                return XCTFail()
            }
            XCTAssertEqual(words, phrase)
        }
        let electrum = "wild father tree among universe such mobile favorite target dynamic credit identify"
        guard case .words(let imported, let type) = try WalletImport.decode(Data(electrum.utf8), preferred: .segwit) else {
            return XCTFail()
        }
        XCTAssertEqual(electrum, imported)
        XCTAssertNotEqual(type, .bip39)
        XCTAssertThrowsError(try WalletImport.decode(Data(repeating: 0, count: 16), preferred: .segwit))
    }

    func testImageReaderPreservesCompactSeedAndText() throws {
        let expected = ["bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu", "bitcoin:1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"]
        for text in expected {
            let image = try png(Data(text.utf8))
            let payload = try QRPayload.readImage(image)
            XCTAssertEqual(try payload.transfer(using: QRTransfer(), account: nil), Data(text.utf8))
        }
        for entropy in [Data(repeating: 0, count: 16), Data(0..<32)] {
            let payload = try QRPayload.readImage(png(entropy))
            let result = try XCTUnwrap(payload.transfer(using: QRTransfer(), account: .wallet(.segwit)))
            XCTAssertEqual(result, entropy)
            guard case .words(let words, .bip39) = try WalletImport.decode(result, preferred: .segwit, compactSeed: true)
            else { return XCTFail() }
            XCTAssertEqual(words.split(separator: " ").count, entropy.count == 16 ? 12 : 24)
            if entropy.count == 16 { XCTAssertEqual(words, SeedPhraseTests.mnemonic) }
        }
        XCTAssertThrowsError(try QRPayload.readImage(Data("no image".utf8)))
    }

    private func png(_ message: Data) throws -> Data {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = message
        generator.correctionLevel = "L"
        let code = try XCTUnwrap(generator.outputImage)
        let background = CIImage(color: .white).cropped(to: code.extent.insetBy(dx: -4, dy: -4))
        let image = code.composited(over: background).samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: 16, y: 16))
        let context = CIContext(options: [.cacheIntermediates: false])
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        return try XCTUnwrap(context.pngRepresentation(of: image, format: .RGBA8, colorSpace: srgb))
    }
}
