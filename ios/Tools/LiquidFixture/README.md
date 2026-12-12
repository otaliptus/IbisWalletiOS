These test-only addresses come from the public 12-word BIP39 test mnemonic with the two passphrases in LiquidTests.swift. The deposits are synthetic, use a fixed RNG and spend a fictitious outpoint. Never send funds to the addresses in this directory.

Regenerate the simulator data from the ios directory.

```sh
cargo build --locked --manifest-path Tools/LiquidFixture/Cargo.toml --target-dir .build/liquid-fixture
xargs .build/liquid-fixture/debug/ibis-liquid-fixture < Tools/LiquidFixture/addresses.txt > DeviceTests/liquid-funding.txt
```
