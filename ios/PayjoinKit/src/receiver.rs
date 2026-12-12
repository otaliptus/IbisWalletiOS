use std::{collections::HashSet, str::FromStr, time::Duration};

use payjoin::bitcoin::{
    Address, Amount, FeeRate, Network, OutPoint, ScriptBuf, Transaction, TxOut,
    consensus::{deserialize, serialize},
    psbt::Psbt,
};
use payjoin::persist::{InMemoryPersister, OptionalTransitionOutcome};
use payjoin::receive::InputPair;
use payjoin::receive::v2::{
    ReceiveSession, ReceiverBuilder, ResolvedBy, SessionEvent, replay_event_log,
};
use payjoin::{OhttpKeys, OutputSubstitution};
use serde::Deserialize;
use serde_json::{Value, json};

use super::{B64, Engine, Reply, Result, restore, snapshot};

const MAX_SAT_PER_VB: u32 = 25;
const OFFER_SECONDS: u64 = 1800;

pub fn offer(address: &str, amount: Option<u64>, directory: &str, keys: &str) -> Result<Value> {
    let destination = Address::from_str(address)?.require_network(Network::Bitcoin)?;
    let config = OhttpKeys::decode(&B64.decode(keys)?)?;
    let mut builder = ReceiverBuilder::new(destination, directory, config)?
        .with_expiration(Duration::from_secs(OFFER_SECONDS))
        .with_max_fee_rate(FeeRate::from_sat_per_vb_u32(MAX_SAT_PER_VB));
    if let Some(sats) = amount {
        if sats == 0 || sats > Amount::MAX_MONEY.to_sat() {
            return Err("invalid amount".into());
        }
        builder = builder.with_amount(Amount::from_sat(sats));
    }
    let store = InMemoryPersister::default();
    let receiver = builder.build().save(&store)?;
    Ok(json!({
        "phase": "awaitingOriginal",
        "uri": receiver.pj_uri().to_string(),
        "events": snapshot(&store)?,
    }))
}

pub fn request(events: &str, relay: &str) -> Result<Reply> {
    let store = restore::<SessionEvent>(events)?;
    let (state, _) = replay_event_log(&store)?;
    match state {
        ReceiveSession::Initialized(receiver) => {
            let (request, context) = receiver.create_poll_request(relay)?;
            Ok(Reply::exchange(request, move |bytes| {
                let progress = receiver.process_response(bytes, context).save(&store)?;
                match progress {
                    OptionalTransitionOutcome::Stasis(_) => {
                        Ok(json!({"phase": "awaitingOriginal", "events": snapshot(&store)?}))
                    }
                    OptionalTransitionOutcome::Progress(original) => {
                        // Ibis is an interactive receiver. The fallback is never
                        // broadcast automatically and the user reviews the contribution.
                        original.assume_interactive_receiver().save(&store)?;
                        let tx = replay_event_log(&store)?
                            .1
                            .fallback_tx()
                            .ok_or("missing fallback")?;
                        Ok(json!({
                            "phase": "checkingOriginal",
                            "events": snapshot(&store)?,
                            "fallback": B64.encode(serialize(&tx)),
                        }))
                    }
                }
            }))
        }
        ReceiveSession::PayjoinProposal(proposal) => {
            let (request, context) = proposal.create_post_request(relay)?;
            Ok(Reply::exchange(request, move |bytes| {
                proposal.process_response(bytes, context).save(&store)?;
                Ok(json!({"phase": "monitoring", "events": snapshot(&store)?}))
            }))
        }
        ReceiveSession::HasReplyableError(error) => {
            let (request, context) = error.create_error_request(relay)?;
            Ok(Reply::exchange(request, move |bytes| {
                error.process_error_response(bytes, context).save(&store)?;
                Ok(json!({"phase": "failed", "events": snapshot(&store)?}))
            }))
        }
        _ => Err("not a pollable receiver".into()),
    }
}

#[derive(Deserialize)]
struct Candidate {
    outpoint: String,
    value: u64,
    script: String,
    previous: Option<String>,
    redeem: Option<String>,
}

impl Candidate {
    fn input(self) -> Result<InputPair> {
        let outpoint = OutPoint::from_str(&self.outpoint)?;
        let output = TxOut {
            value: Amount::from_sat(self.value),
            script_pubkey: ScriptBuf::from_bytes(B64.decode(&self.script)?),
        };
        let script = &output.script_pubkey;
        if script.is_p2tr() {
            return Ok(InputPair::new_p2tr_keyspend(output, outpoint)?);
        }
        if script.is_p2wpkh() {
            return Ok(InputPair::new_p2wpkh(output, outpoint)?);
        }
        let raw = self.previous.ok_or("missing previous transaction")?;
        let tx: Transaction = deserialize(&B64.decode(raw)?)?;
        if tx.compute_txid() != outpoint.txid
            || tx.output.get(outpoint.vout as usize) != Some(&output)
        {
            return Err("incorrect previous transaction".into());
        }
        if script.is_p2pkh() {
            return Ok(InputPair::new_p2pkh(tx, outpoint)?);
        }
        if script.is_p2sh() {
            let redeem =
                ScriptBuf::from_bytes(B64.decode(self.redeem.ok_or("missing redeem script")?)?);
            if redeem.is_p2wpkh() && redeem.to_p2sh() == *script {
                return Ok(InputPair::new_p2sh(tx, outpoint, redeem)?);
            }
        }
        Err("unsupported spend".into())
    }
}

/// Ownership and previous-use information only concerns the original's inputs.
/// The complete wallet history and private keys never enter this adapter.
#[derive(Deserialize)]
pub struct Selection {
    owned: HashSet<String>,
    seen: HashSet<String>,
    scripts: HashSet<String>,
    substitute: Option<String>,
    candidates: Vec<Candidate>,
}

pub fn contribute(events: &str, selection: Selection) -> Result<Value> {
    let store = restore::<SessionEvent>(events)?;
    let result = build_proposal(&store, selection);
    if result.is_err()
        && matches!(
            replay_event_log(&store)?.0,
            ReceiveSession::HasReplyableError(_)
        )
    {
        return Ok(json!({"phase": "postingError", "events": snapshot(&store)?}));
    }
    result
}

fn build_proposal(store: &InMemoryPersister<SessionEvent>, selection: Selection) -> Result<Value> {
    let (state, history) = replay_event_log(store)?;
    let ReceiveSession::MaybeInputsOwned(check) = state else {
        return Err("not checking original".into());
    };
    let original = history.fallback_tx().ok_or("missing fallback")?;
    let requested = history.pj_uri();
    let destination = requested.address().script_pubkey();
    let receiving: Vec<_> = original
        .output
        .iter()
        .filter(|o| o.script_pubkey == destination)
        .collect();
    if receiving.len() != 1
        || requested
            .amount()
            .is_some_and(|amount| receiving[0].value != amount)
    {
        return Err("incorrect recipient or amount".into());
    }
    let outputs = check
        .check_inputs_not_owned(&mut |op| Ok(selection.owned.contains(&op.to_string())))
        .save(store)?
        .check_no_inputs_seen_before(&mut |op| Ok(selection.seen.contains(&op.to_string())))
        .save(store)?
        .identify_receiver_outputs(&mut |script| {
            Ok(selection.scripts.contains(&B64.encode(script.as_bytes())))
        })
        .save(store)?;

    let outputs = match (outputs.output_substitution(), selection.substitute) {
        (OutputSubstitution::Enabled, Some(script)) => {
            outputs.substitute_receiver_script(&ScriptBuf::from_bytes(B64.decode(script)?))?
        }
        _ => outputs,
    };
    let inputs = outputs.commit_outputs().save(store)?;
    let candidates: Vec<_> = selection
        .candidates
        .into_iter()
        .map(Candidate::input)
        .collect::<Result<_>>()?;
    let first = candidates.first().ok_or("no spendable inputs")?.clone();
    let selected = inputs.try_preserving_privacy(candidates).unwrap_or(first);
    let reserved = selected.outpoint().to_string();
    let proposal = inputs
        .contribute_inputs([selected])?
        .commit_inputs()
        .save(store)?
        .apply_fee_range(None, Some(FeeRate::from_sat_per_vb_u32(MAX_SAT_PER_VB)))
        .save(store)?;
    let psbt = proposal.psbt_to_sign();
    Ok(json!({
        "phase": "reviewReceiver",
        "reserved": reserved,
        "events": snapshot(store)?,
        "psbt": psbt.to_string(),
        "amount": receiving[0].value.to_sat(),
    }))
}

pub fn finalize(events: &str, signed: &str) -> Result<Value> {
    let store = restore::<SessionEvent>(events)?;
    let (state, _) = replay_event_log(&store)?;
    let ReceiveSession::ProvisionalProposal(proposal) = state else {
        return Err("proposal not ready".into());
    };
    let psbt = Psbt::from_str(signed)?;
    if proposal.psbt_to_sign().unsigned_tx != psbt.unsigned_tx {
        return Err("proposal changed".into());
    }
    proposal.finalize_signed_proposal(&psbt).save(&store)?;
    Ok(json!({"phase": "postingProposal", "events": snapshot(&store)?}))
}

pub fn classify(events: &str, transaction: &str) -> Result<Value> {
    let store = restore::<SessionEvent>(events)?;
    let (state, _) = replay_event_log(&store)?;
    let tx: Transaction = deserialize(&B64.decode(transaction)?)?;
    let kind = match state.classify_tx(&tx).map(|res| res.resolved_by()) {
        Some(ResolvedBy::Payjoin) => "payjoin",
        Some(ResolvedBy::Fallback) => "fallback",
        Some(_) => "other",
        None => "unrelated",
    };
    Ok(json!({"resolution": kind}))
}
