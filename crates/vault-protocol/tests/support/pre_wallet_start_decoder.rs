//! Executed only against the exact pre-key-22 crate by the compatibility runner.

use std::{fs, path::PathBuf, time::Duration};
use vault_protocol::{Message, ReceiveStatus, UrMessageType, UrReassembler};

fn fixture(name: &str) -> Vec<u8> {
    let directory = PathBuf::from(std::env::var_os("VAULT_WALLET_START_FIXTURES").unwrap());
    let text = fs::read_to_string(directory.join(format!("{name}.hex"))).unwrap();
    let text = text.trim();
    assert_eq!(text.len() % 2, 0);
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap())
        .collect()
}

#[test]
fn pre_key_22_decoder_accepts_new_bytes_and_discards_wallet_start_only() {
    for (new, projected) in [
        ("mainnet-minimum", "mainnet-no-height"),
        ("mainnet-maximum", "mainnet-no-height"),
        ("mainnet-named-height", "mainnet-named-no-height"),
    ] {
        let new = fixture(new);
        let expected = fixture(projected);
        let decoded = Message::decode_for_ur_type(UrMessageType::Account.as_str(), &new).unwrap();
        // Exact re-encoding proves that the old known fields, including name,
        // survive, and only the unknown key 22 is absent from the old model.
        assert_eq!(decoded.encode().unwrap(), expected);
        let frame = format!(
            "ur:{}/{}",
            UrMessageType::Account.as_str(),
            ur::bytewords::encode(&new, ur::bytewords::Style::Minimal),
        );
        let mut receiver = UrReassembler::new_for(UrMessageType::Account);
        let ReceiveStatus::Complete(received) = receiver.receive(&frame, Duration::ZERO).unwrap()
        else {
            panic!("public account fixture did not complete in one frame")
        };
        assert_eq!(received.encode().unwrap(), expected);
    }
}
