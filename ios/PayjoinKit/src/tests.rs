//! Two offline wallets exchange real encrypted requests through an in-memory
//! directory. Each client is reconstructed from its event log between steps.
use std::{io::Cursor, str::FromStr};

use ohttp::{
    KeyConfig, Server, SymmetricSuite,
    hpke::{Aead, Kdf, Kem},
};
use payjoin::bitcoin::{
    Address, Amount, CompressedPublicKey, EcdsaSighashType, Network, OutPoint, Sequence,
    Transaction, TxIn, TxOut, Txid, Witness,
    absolute::LockTime,
    consensus::serialize,
    ecdsa::Signature,
    hashes::Hash,
    psbt::Psbt,
    secp256k1::{Message, PublicKey, Secp256k1, SecretKey},
    sighash::SighashCache,
    transaction::Version,
};
use payjoin::directory::ENCAPSULATED_MESSAGE_BYTES;

use super::*;

const RELAY: &str = "https://relay.example";
const DIRECTORY: &str = "https://directory.example";

fn config() -> KeyConfig {
    let suite = SymmetricSuite::new(Kdf::HkdfSha256, Aead::ChaCha20Poly1305);
    KeyConfig::derive(1, Kem::K256Sha256, vec![suite], &[4; 32]).unwrap()
}

fn directory(reply: Reply, status: u16, body: &[u8]) -> (Value, Vec<u8>) {
    assert_eq!(reply.value["contentType"], "message/ohttp-req");
    assert!(reply.value["url"].as_str().unwrap().starts_with(RELAY));
    let packet = B64.decode(reply.value["body"].as_str().unwrap()).unwrap();
    assert_eq!(packet.len(), ENCAPSULATED_MESSAGE_BYTES);
    let server = Server::new(config()).unwrap();
    let (request, channel) = server.decapsulate(&packet).unwrap();
    let payload = bhttp::Message::read_bhttp(&mut Cursor::new(request)).unwrap();
    let overhead = server
        .decapsulate(&packet)
        .unwrap()
        .1
        .encapsulate(&[])
        .unwrap()
        .len();
    let mut buffer = vec![0; ENCAPSULATED_MESSAGE_BYTES - overhead];
    let mut response = bhttp::Message::response(bhttp::StatusCode::try_from(status).unwrap());
    response.write_content(body);
    response
        .write_bhttp(bhttp::Mode::KnownLength, &mut buffer.as_mut_slice())
        .unwrap();
    let ciphertext = channel.encapsulate(&buffer).unwrap();
    let update = reply.response.unwrap()(&ciphertext).unwrap();
    (update, payload.content().to_vec())
}

fn key(seed: u8) -> (SecretKey, PublicKey) {
    let secret = SecretKey::from_slice(&[seed; 32]).unwrap();
    (
        secret,
        PublicKey::from_secret_key(&Secp256k1::new(), &secret),
    )
}

fn address(seed: u8) -> Address {
    Address::p2wpkh(&CompressedPublicKey(key(seed).1), Network::Bitcoin)
}

fn output(seed: u8, value: u64) -> TxOut {
    TxOut {
        value: Amount::from_sat(value),
        script_pubkey: address(seed).script_pubkey(),
    }
}

fn sign(psbt: &mut Psbt, index: usize, seed: u8, amount: u64) {
    let (secret, public) = key(seed);
    let prevout = output(seed, amount);
    let digest = SighashCache::new(&psbt.unsigned_tx)
        .p2wpkh_signature_hash(
            index,
            &prevout.script_pubkey,
            prevout.value,
            EcdsaSighashType::All,
        )
        .unwrap();
    let signature =
        Secp256k1::new().sign_ecdsa(&Message::from_digest(digest.to_byte_array()), &secret);
    psbt.inputs[index].final_script_witness =
        Some(Witness::p2wpkh(&Signature::sighash_all(signature), &public));
}

fn outpoint(seed: u8) -> OutPoint {
    OutPoint::new(Txid::from_byte_array([seed; 32]), 0)
}

fn fallback() -> Psbt {
    let input = TxIn {
        previous_output: outpoint(1),
        sequence: Sequence::ENABLE_RBF_NO_LOCKTIME,
        ..Default::default()
    };
    let tx = Transaction {
        version: Version::TWO,
        lock_time: LockTime::ZERO,
        input: vec![input],
        output: vec![output(2, 45_000), output(3, 54_500)],
    };
    let mut psbt = Psbt::from_unsigned_tx(tx).unwrap();
    psbt.inputs[0].witness_utxo = Some(output(1, 100_000));
    sign(&mut psbt, 0, 1, 100_000);
    psbt
}

fn events(value: &Value) -> &str {
    value["events"].as_str().unwrap()
}

fn start() -> (Value, Value) {
    let offer = receiver::offer(
        &address(2).to_string(),
        Some(45_000),
        DIRECTORY,
        &B64.encode(config().encode().unwrap()),
    )
    .unwrap();
    let uri = offer["uri"].as_str().unwrap();
    let info = sender::inspect(uri).unwrap();
    assert_eq!(info["amount"], 45_000);
    assert_eq!(info["address"], address(2).to_string());
    let sender = sender::initialize(uri, &fallback().to_string(), 750).unwrap();
    assert_eq!(sender["receiver"], info["receiver"]);
    (offer, sender)
}

#[test]
fn interactive_exchange_survives_replay_and_identifies_settlement() {
    let (offer, original) = start();
    let idle = receiver::request(events(&offer), RELAY).unwrap();
    let (idle, _) = directory(idle, 202, &[]);
    assert_eq!(idle["phase"], "awaitingOriginal");

    let post = sender::request(events(&original), RELAY).unwrap();
    let (sender, message_a) = directory(post, 200, &[]);
    assert_eq!(sender["phase"], "awaitingProposal");
    let poll = receiver::request(events(&idle), RELAY).unwrap();
    let (received, _) = directory(poll, 200, &message_a);
    assert_eq!(received["phase"], "checkingOriginal");
    assert_eq!(received["fallback"], original["fallback"]);

    let selection = json!({
        "owned": [],
        "seen": [],
        "scripts": [B64.encode(address(2).script_pubkey().as_bytes())],
        "substitute": B64.encode(address(5).script_pubkey().as_bytes()),
        "candidates": [{
            "outpoint": outpoint(4).to_string(),
            "script": B64.encode(address(4).script_pubkey().as_bytes()),
            "value": 62_000
        }]
    });
    for field in ["owned", "seen"] {
        let mut bad = selection.clone();
        bad[field] = json!([outpoint(1).to_string()]);
        let denied =
            receiver::contribute(events(&received), serde_json::from_value(bad).unwrap()).unwrap();
        assert_eq!(denied["phase"], "postingError");
        let (failed, _) = directory(receiver::request(events(&denied), RELAY).unwrap(), 200, &[]);
        assert_eq!(failed["phase"], "failed");
    }
    let proposal = receiver::contribute(
        events(&received),
        serde_json::from_value(selection).unwrap(),
    )
    .unwrap();
    assert_eq!(proposal["phase"], "reviewReceiver");
    assert_eq!(proposal["reserved"], outpoint(4).to_string());
    let mut psbt = Psbt::from_str(proposal["psbt"].as_str().unwrap()).unwrap();
    let index = psbt
        .unsigned_tx
        .input
        .iter()
        .position(|i| i.previous_output == outpoint(4))
        .unwrap();
    sign(&mut psbt, index, 4, 62_000);
    let signed = receiver::finalize(events(&proposal), &psbt.to_string()).unwrap();
    let post = receiver::request(events(&signed), RELAY).unwrap();
    let (monitor, message_b) = directory(post, 200, &[]);
    assert_eq!(monitor["phase"], "monitoring");

    let poll = sender::request(events(&sender), RELAY).unwrap();
    let (ready, _) = directory(poll, 200, &message_b);
    assert_eq!(ready["phase"], "reviewSender");
    let mut checked = Psbt::from_str(ready["psbt"].as_str().unwrap()).unwrap();
    assert_eq!(checked.inputs.len(), 2);
    assert!(checked.inputs[index].final_script_witness.is_some());
    sign(&mut checked, 1 - index, 1, 100_000);
    let tx = checked.extract_tx().unwrap();
    let resolution = receiver::classify(events(&monitor), &B64.encode(serialize(&tx))).unwrap();
    assert_eq!(resolution["resolution"], "payjoin");
    let fallback =
        receiver::classify(events(&monitor), original["fallback"].as_str().unwrap()).unwrap();
    assert_eq!(fallback["resolution"], "fallback");
}

#[test]
fn retry_reencrypts_and_rejects_bad_data() {
    let (offer, original) = start();
    let a = sender::request(events(&original), RELAY).unwrap();
    let b = sender::request(events(&original), RELAY).unwrap();
    assert_ne!(a.value["body"], b.value["body"]);
    assert!(a.response.unwrap()(&[0; 31]).is_err());
    let mut unsigned = fallback();
    unsigned.inputs[0].final_script_witness = None;
    assert!(
        sender::initialize(offer["uri"].as_str().unwrap(), &unsigned.to_string(), 250).is_err()
    );
    assert!(receiver::request(&B64.encode(b"[]"), RELAY).is_err());
}
