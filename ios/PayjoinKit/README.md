# Ibis Payjoin adapter

This library wraps the BIP 77 state machines from [Payjoin Dev Kit](https://github.com/payjoin/rust-payjoin/tree/payjoin-ffi-0.26.0/payjoin). The Rust crate is pinned to 1.3.0. Cargo.lock records all dependencies and checksums. The iOS app uses the XCFramework in Vendor so Xcode users can build without a Rust installation.

To rebuild from the ios directory on an Apple Silicon Mac with Xcode 26.2, Rust stable (tested with 1.94.1), and rustup installed, run the following.

```sh
rustup target add --toolchain stable aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
bash Tools/BuildPayjoin.sh
```

The script tests an encrypted in-memory exchange, builds for iPhone, simulator and macOS, and packages only the four public C functions. Source changes require rebuilding the XCFramework. The macOS slice is for Apple Silicon package tests.

To run the cross-language integration tests with two BDK wallets, build the test-only mailbox before running Swift tests from the ios directory.

```sh
CARGO_TARGET_DIR="$PWD/.build/payjoin-rust" cargo +stable build --locked --example mailbox --manifest-path PayjoinKit/Cargo.toml
swift test --filter testPayjoinExchangeWithBDKWallets
```

The example accepts packets over pipes. No exchange leaves the computer. These tests are skipped if the example has not been built.

The Swift adapter in Core/Payjoin owns all handles, does the networking, and persists the event log in the encrypted wallet. Each OHTTP context can decrypt one response. Retrying creates a new context and request. The adapter receives public scripts, transaction data and PSBTs. Wallet signing keys stay in the wallet engine.

Treat event logs as private. They contain session key material. Do not print them, copy them into fixtures or add them to portable backups.
