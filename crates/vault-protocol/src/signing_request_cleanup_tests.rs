use super::*;
use std::cell::Cell;
fn request() -> SigningRequest {
    SigningRequest::new(
        RequestId::new([0x51; 32]),
        NetworkId::Testnet,
        AccountCommitment::new([0x52; 32]),
        vec![0x53; 64],
    )
    .unwrap()
}
#[test]
fn signing_request_clones_clear_owned_payload_and_explicit_transfer_keeps_ownership() {
    SIGNING_REQUEST_DROPS.with(|count| count.set(0));
    let original = request();
    let copied = original.clone();
    assert_eq!(original, copied);
    drop(copied);
    assert_eq!(SIGNING_REQUEST_DROPS.with(Cell::get), 1);
    let mut transferred = Zeroizing::new(original.into_pczt());
    assert_eq!(transferred.as_slice(), &[0x53; 64]);
    assert_eq!(SIGNING_REQUEST_DROPS.with(Cell::get), 2);
    transferred.zeroize();
    assert!(transferred.is_empty());
}
#[test]
fn signing_request_cbor_and_digest_rejections_drop_fully_owned_children() {
    let encoded = Zeroizing::new(encode_internal_signing_request(&request()).unwrap());
    SIGNING_REQUEST_DROPS.with(|count| count.set(0));
    let decoded = decode_internal_signing_request(&encoded).unwrap();
    assert_eq!(decoded.pczt(), &[0x53; 64]);
    drop(decoded);
    assert_eq!(SIGNING_REQUEST_DROPS.with(Cell::get), 1);
    for end in 0..encoded.len() {
        assert!(decode_internal_signing_request(&encoded[..end]).is_err());
    }
    // Before a complete claimed digest, decoding only borrows incoming bytes.
    assert_eq!(SIGNING_REQUEST_DROPS.with(Cell::get), 1);
    let mut changed = encoded.to_vec();
    *changed.last_mut().unwrap() ^= 1;
    assert!(matches!(
        decode_internal_signing_request(&changed),
        Err(Error::RequestDigestMismatch)
    ));
    assert_eq!(SIGNING_REQUEST_DROPS.with(Cell::get), 2);
    assert!(matches!(
        SigningRequest::new(
            RequestId::new([0; 32]),
            NetworkId::Testnet,
            AccountCommitment::new([0; 32]),
            vec![]
        ),
        Err(Error::EmptyPczt)
    ));
    assert!(matches!(
        SigningRequest::new(
            RequestId::new([0; 32]),
            NetworkId::Testnet,
            AccountCommitment::new([0; 32]),
            vec![0x53; MAX_PCZT_BYTES + 1]
        ),
        Err(Error::PcztTooLarge(_))
    ));
}
