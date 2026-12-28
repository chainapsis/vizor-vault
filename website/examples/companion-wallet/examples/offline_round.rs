//! Runs a whole signing round against public synthetic fixtures.
//!
//! cargo run --example offline_round -- <vault>/fixtures/native-producer-roundtrip/testnet-ordinary

use std::{error::Error, fs, path::PathBuf};

use companion_wallet::{
    pairing::AccountScanner,
    signing::{self, ResponseScanner, Transaction},
    transport::FrameCycle,
};
use vizor_vault_protocol::{
    Message, MessageKind, NetworkId, QrFrameEncoder,
    signing_limits::RESPONSE_FRAGMENT_BYTES,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
        SigningRoundResponse,
    },
};

fn main() -> Result<(), Box<dyn Error>> {
    let fixtures = PathBuf::from(
        std::env::args()
            .nth(1)
            .ok_or("pass the fixture directory")?,
    );
    let read = |name: &str| fs::read(fixtures.join(name));

    // 1. Pair. The fixture stands in for the phone's animated account QR.
    let account_message =
        Message::decode_for_kind(MessageKind::Account, &read("account-export.pb")?)?;
    let mut phone = QrFrameEncoder::for_account_multipart(&account_message, 300)?;
    let mut scanner = AccountScanner::new(NetworkId::Testnet);
    let account = loop {
        if let Some(account) = scanner.receive(&phone.next_frame()?)? {
            break account;
        }
    };
    println!("paired: Testnet account");

    // 2. Build the request. A real wallet draws both identifiers at random.
    // These come from the fixture so that its recorded response still matches.
    let recorded = SigningRoundRequest::decode(&read("request.pb")?)?;
    let request = signing::build_request(
        &account,
        *recorded.operation_id().as_bytes(),
        vec![Transaction {
            request_id: *recorded.children()[0].request().request_id.as_bytes(),
            compact_pczt: read("compact.pczt")?,
        }],
    )?;
    assert_eq!(request.encode()?, read("request.pb")?);

    // 3. Validate it the way Vault will, and keep what the review found.
    let prepared = signing::prepare(&account, request.clone())?;
    let sighash = {
        let (_, review) = prepared.member_reviews().next().ok_or("no transaction")?;
        let payment = review.payment().ok_or("not a payment")?;
        payment.shielded_sighash
    };
    println!("prepared: fee {} zatoshis", prepared.review().fee_zat());

    // 4. Show the request. Drop the second QR code: a repair frame replaces it.
    let mut frames = FrameCycle::for_request(&request, 420)?;
    let mut phone_camera = SigningRoundRequestReassembler::new_untimed();
    let mut shown = 0;
    loop {
        let frame = frames.next_frame()?;
        shown += 1;
        if shown == 2 {
            continue;
        }
        if let SigningRoundRequestReceiveStatus::Complete(received) =
            phone_camera.receive(&frame, std::time::Duration::ZERO)?
        {
            assert_eq!(*received, request);
            break;
        }
    }
    println!("request: recovered after {shown} frames with one missing");

    // 5. Scan the response and verify it against the prepared request.
    let recorded_response = SigningRoundResponse::decode(&read("response.pb")?)?;
    let mut phone =
        QrFrameEncoder::for_signing_round_response(&recorded_response, RESPONSE_FRAGMENT_BYTES)?;
    let mut scanner = ResponseScanner::new(&prepared);
    let response = loop {
        if let Some(response) = scanner.receive(&phone.next_frame()?)? {
            break response;
        }
    };
    let verified = signing::verify(prepared, &response)?;
    let signatures = verified.response().children()[0].signatures();
    println!("response: {} signature(s) verified", signatures.len());

    // 6. Put the signatures into the original transaction.
    let signed = signing::apply_shielded_signatures(&read("original.pczt")?, sighash, signatures)?;
    println!("signed PCZT: {} bytes", signed.len());
    Ok(())
}
