//! Verify a public account capture using the same closed schema as the scanner.
pub fn encoded(source: &[u8]) -> Vec<u8> {
    let account = vizor_vault_protocol::Message::decode_for_kind(
        vizor_vault_protocol::MessageKind::Account,
        source,
    )
    .expect("canonical account fixture");
    let encoded = account.encode().unwrap();
    assert!(encoded == source, "non-canonical account fixture");
    encoded
}
