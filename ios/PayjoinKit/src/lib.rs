//! Adapter for Payjoin Dev Kit. All network traffic, user authorization, BDK
//! signing and encrypted storage live in Swift. This library never opens a socket.
//! The caller commits each new event log before starting another exchange.

#[cfg(test)]
mod tests;

mod ffi;
mod receiver;
mod sender;

use std::error::Error;

use base64::{Engine, engine::general_purpose::STANDARD as B64};
use payjoin::Request;
use payjoin::persist::{InMemoryPersister, SessionPersister};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::{Value, json};

type Result<T> = std::result::Result<T, Box<dyn Error>>;
type Response = Box<dyn FnOnce(&[u8]) -> Result<Value> + Send>;

/// Keep the one-shot OHTTP context alive until the response or cancellation.
/// A retry always replays events and generates fresh ciphertext.
struct Reply {
    value: Value,
    response: Option<Response>,
}

impl Reply {
    fn local(value: Value) -> Self {
        Self {
            value,
            response: None,
        }
    }

    fn exchange(
        request: Request,
        response: impl FnOnce(&[u8]) -> Result<Value> + Send + 'static,
    ) -> Self {
        let value = json!({
            "url": request.url,
            "body": B64.encode(request.body),
            "contentType": request.content_type,
        });
        Self {
            value,
            response: Some(Box::new(response)),
        }
    }
}

fn restore<T: DeserializeOwned + Clone + 'static>(encoded: &str) -> Result<InMemoryPersister<T>> {
    let events: Vec<T> = serde_json::from_slice(&B64.decode(encoded)?)?;
    if events.is_empty() || events.len() > 64 {
        return Err("invalid log".into());
    }
    let store = InMemoryPersister::default();
    for event in events {
        store.save_event(event)?;
    }
    Ok(store)
}

fn snapshot<T: Serialize + Clone + 'static>(store: &InMemoryPersister<T>) -> Result<String> {
    let events: Vec<_> = store.load()?.collect();
    Ok(B64.encode(serde_json::to_vec(&events)?))
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "camelCase")]
enum Command {
    Offer {
        address: String,
        amount: Option<u64>,
        directory: String,
        keys: String,
    },
    Inspect {
        uri: String,
    },
    Send {
        uri: String,
        psbt: String,
        rate: u64,
    },
    Request {
        sender: bool,
        events: String,
        relay: String,
    },
    Contribute {
        events: String,
        selection: receiver::Selection,
    },
    Finalize {
        events: String,
        psbt: String,
    },
    Classify {
        events: String,
        transaction: String,
    },
}

impl Command {
    fn execute(self) -> Result<Reply> {
        let value = match self {
            Self::Offer {
                address,
                amount,
                directory,
                keys,
            } => receiver::offer(&address, amount, &directory, &keys)?,
            Self::Inspect { uri } => sender::inspect(&uri)?,
            Self::Send { uri, psbt, rate } => sender::initialize(&uri, &psbt, rate)?,
            Self::Request {
                sender: true,
                events,
                relay,
            } => return sender::request(&events, &relay),
            Self::Request {
                sender: false,
                events,
                relay,
            } => return receiver::request(&events, &relay),
            Self::Contribute { events, selection } => receiver::contribute(&events, selection)?,
            Self::Finalize { events, psbt } => receiver::finalize(&events, &psbt)?,
            Self::Classify {
                events,
                transaction,
            } => receiver::classify(&events, &transaction)?,
        };
        Ok(Reply::local(value))
    }
}
