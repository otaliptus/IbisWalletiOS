// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "IbisKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v18), .macOS("15.5")],
    products: [.library(name: "IbisKit", targets: ["IbisKit"])],
    dependencies: [
        .package(url: "https://github.com/bitcoindevkit/bdk-swift.git", exact: "3.1.1"),
        .package(url: "https://github.com/Blockstream/lwk-swift.git", exact: "0.20.0"),
        .package(url: "https://github.com/breez/breez-sdk-spark-swift.git", exact: "0.29.0"),
        .package(url: "https://gitlab.com/ark-bitcoin/bark-ffi-bindings.git", revision: "f7df465727beadd293d260a790da35af436d9208"),
        .package(url: "https://github.com/21-DOT-DEV/swift-secp256k1.git", exact: "0.25.1"),
        .package(url: "https://github.com/21-DOT-DEV/swift-openssl.git", exact: "0.1.5"),
        .package(url: "https://github.com/21-DOT-DEV/swift-tor.git", exact: "0.1.1"),
        .package(url: "https://github.com/BlockchainCommons/URKit.git", exact: "15.1.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21"),
    ],
    targets: [
        .binaryTarget(name: "IbisPayjoin", path: "Vendor/IbisPayjoin.xcframework"),
        .target(
            name: "IbisKit",
            dependencies: [
                "IbisPayjoin",
                .product(name: "BitcoinDevKit", package: "bdk-swift"),
                .product(name: "LiquidWalletKit", package: "lwk-swift", condition: .when(platforms: [.iOS])),
                .product(name: "BreezSdkSpark", package: "breez-sdk-spark-swift"),
                .product(name: "Bark", package: "bark-ffi-bindings"),
                .product(name: "libsecp256k1", package: "swift-secp256k1"),
                .product(name: "libcrypto", package: "swift-openssl"),
                .product(name: "Tor", package: "swift-tor"),
                .product(name: "libtor", package: "swift-tor"),
                .product(name: "URKit", package: "URKit"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ],
            path: "Core",
            resources: [.process("Resources")]
        ),
        .testTarget(name: "IbisKitTests", dependencies: ["IbisKit"], path: "Tests"),
    ],
    swiftLanguageModes: [.v5]
)
