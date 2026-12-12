//! Build a deterministic confidential deposit for an offline simulator test.
//! The outpoint is fictitious. This tool does not open a network connection.
use elements::confidential::{AssetBlindingFactor, ValueBlindingFactor};
use elements::secp256k1_zkp::Secp256k1;
use elements::{Address, AssetId, LockTime, OutPoint, Transaction, TxIn, TxOut, TxOutSecrets};
use rand::SeedableRng;
use rand_chacha::ChaCha20Rng;
use std::str::FromStr;

fn main() {
    let secp = Secp256k1::new();
    let mut random = ChaCha20Rng::from_seed([42; 32]);
    let asset = AssetId::LIQUID_BTC;
    let input = TxOutSecrets::new(
        asset, AssetBlindingFactor::zero(), 500_000, ValueBlindingFactor::zero(),
    );
    for value in std::env::args().skip(1) {
        let address = Address::from_str(&value).expect("a public Liquid test address");
        let (output, _, _, _) = TxOut::new_last_confidential(
            &mut random,
            &secp,
            500_000,
            asset,
            address.script_pubkey(),
            address.blinding_pubkey.expect("confidential address"),
            &[input],
            &[],
        ).expect("construct test output");
        let tx = Transaction {
            version: 2,
            lock_time: LockTime::ZERO,
            input: vec![TxIn {
                previous_output: OutPoint::from_str(&format!("{}:0", "11".repeat(32))).unwrap(),
                ..Default::default()
            }],
            output: vec![output],
        };
        println!("{} {}", tx.txid(), elements::encode::serialize_hex(&tx));
    }
}
