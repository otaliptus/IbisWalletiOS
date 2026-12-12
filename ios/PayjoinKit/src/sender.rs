use std::str::FromStr;

use payjoin::bitcoin::{FeeRate, Network, consensus::serialize, psbt::Psbt};
use payjoin::persist::{InMemoryPersister, OptionalTransitionOutcome};
use payjoin::send::v2::{SendSession, SenderBuilder, SessionEvent, replay_event_log};
use payjoin::{PjParam, PjUri, Uri};
use serde_json::{Value, json};

use super::{B64, Engine, Reply, Result, restore, snapshot};

fn checked(value: &str) -> Result<PjUri> {
    Ok(Uri::from_str(value)?
        .require_network(Network::Bitcoin)?
        .check_pj_supported()
        .map_err(|_| "not a payjoin request")?)
}

pub fn inspect(value: &str) -> Result<Value> {
    let uri = checked(value)?;
    let PjParam::V2(param) = uri.extras().pj_param() else {
        return Err("BIP 77 required".into());
    };
    Ok(json!({
        "receiver": B64.encode(param.receiver_pubkey().to_compressed_bytes()),
        "endpoint": uri.extras().endpoint(),
        "address": uri.address().to_string(),
        "amount": uri.amount().map(|a| a.to_sat()),
    }))
}

pub fn initialize(value: &str, signed: &str, requested_kwu: u64) -> Result<Value> {
    let uri = checked(value)?;
    let PjParam::V2(param) = uri.extras().pj_param() else {
        return Err("BIP 77 required".into());
    };
    let psbt = Psbt::from_str(signed)?;
    if psbt
        .inputs
        .iter()
        .any(|i| i.final_script_sig.is_none() && i.final_script_witness.is_none())
    {
        return Err("fallback must be signed".into());
    }
    let fee = psbt.fee()?.to_sat();
    let fallback = psbt.clone().extract_tx()?;
    // The requested sat/vB may differ from the final signed weight. Never
    // require the receiver to match a rate higher than the original actually paid.
    let actual = fee.checked_mul(1000).ok_or("invalid fee")? / fallback.weight().to_wu();
    let kwu = requested_kwu.max(250).min(actual);
    if kwu == 0 {
        return Err("invalid fee".into());
    }
    let rounded = ((kwu as f32 / 250.0) * 250.0).ceil() as u64;
    let rate = FeeRate::from_sat_per_kwu(if rounded > actual && kwu > 1 {
        kwu - 1
    } else {
        kwu
    });

    let builder = || {
        let builder = SenderBuilder::from_parts(psbt.clone(), param, uri.address(), uri.amount());
        if uri.extras().output_substitution() == payjoin::OutputSubstitution::Disabled {
            builder.always_disable_output_substitution()
        } else {
            builder
        }
    };
    let store = InMemoryPersister::default();
    builder()
        .build_recommended(rate)
        .or_else(|_| builder().build_non_incentivizing(rate))?
        .save(&store)?;
    Ok(json!({
        "phase": "postingOriginal",
        "events": snapshot(&store)?,
        "fallback": B64.encode(serialize(&fallback)),
        "receiver": B64.encode(param.receiver_pubkey().to_compressed_bytes()),
    }))
}

pub fn request(events: &str, relay: &str) -> Result<Reply> {
    let store = restore::<SessionEvent>(events)?;
    let (state, _) = replay_event_log(&store)?;
    match state {
        SendSession::WithReplyKey(sender) => {
            let (request, context) = sender.create_v2_post_request(relay)?;
            Ok(Reply::exchange(request, move |bytes| {
                sender.process_response(bytes, context).save(&store)?;
                Ok(json!({"phase": "awaitingProposal", "events": snapshot(&store)?}))
            }))
        }
        SendSession::PollingForProposal(sender) => {
            let (request, context) = sender.create_poll_request(relay)?;
            Ok(Reply::exchange(request, move |bytes| {
                let outcome = sender.process_response(bytes, context).save(&store)?;
                match outcome {
                    OptionalTransitionOutcome::Stasis(_) => {
                        Ok(json!({"phase": "awaitingProposal", "events": snapshot(&store)?}))
                    }
                    OptionalTransitionOutcome::Progress(psbt) => Ok(
                        json!({"phase": "reviewSender", "events": snapshot(&store)?, "psbt": psbt.to_string()}),
                    ),
                }
            }))
        }
        _ => Err("not a pollable sender".into()),
    }
}
