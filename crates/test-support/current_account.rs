//! Verify a public account capture using the same closed schema as the scanner.
pub fn encoded(source: &[u8]) -> Vec<u8> {
    let account = vault_protocol::Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        source,
    )
    .expect("canonical account fixture");
    let encoded = account.encode().unwrap();
    assert!(encoded == source, "non-canonical account fixture");
    encoded
}
