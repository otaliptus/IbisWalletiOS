//! Test-only BIP 77 mailbox for the Swift/BDK integration test. Standard input
//! and output carry base64 frames. There are no sockets or persistent files.
use std::io::{self, BufRead, Cursor, Write};

use base64::{Engine, engine::general_purpose::STANDARD as B64};
use ohttp::{
    KeyConfig, Server, SymmetricSuite,
    hpke::{Aead, Kdf, Kem},
};
use payjoin::directory::ENCAPSULATED_MESSAGE_BYTES;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let suite = SymmetricSuite::new(Kdf::HkdfSha256, Aead::ChaCha20Poly1305);
    let config = KeyConfig::new(1, Kem::K256Sha256, vec![suite])?;
    let encoded = config.encode()?;
    let server = Server::new(config)?;
    let mut output = io::stdout().lock();
    writeln!(output, "{}", B64.encode(encoded))?;
    output.flush()?;

    let mut message = None;
    for line in io::stdin().lock().lines() {
        let packet = B64.decode(line?)?;
        let (bytes, context) = server.decapsulate(&packet)?;
        let request = bhttp::Message::read_bhttp(&mut Cursor::new(bytes))?;
        let response = match request.control().method() {
            Some(b"POST" | b"PUT") => {
                message = Some(request.content().to_vec());
                bhttp::Message::response(bhttp::StatusCode::try_from(200u16)?)
            }
            Some(b"GET") if message.is_some() => {
                let mut reply = bhttp::Message::response(bhttp::StatusCode::try_from(200u16)?);
                reply.write_content(message.take().unwrap());
                reply
            }
            Some(b"GET") => bhttp::Message::response(bhttp::StatusCode::try_from(202u16)?),
            _ => return Err("unsupported method".into()),
        };
        let overhead = server.decapsulate(&packet)?.1.encapsulate(&[])?.len();
        let mut padded = vec![0; ENCAPSULATED_MESSAGE_BYTES - overhead];
        response.write_bhttp(bhttp::Mode::KnownLength, &mut padded.as_mut_slice())?;
        let reply = context.encapsulate(&padded)?;
        writeln!(output, "{}", B64.encode(reply))?;
        output.flush()?;
    }
    Ok(())
}
