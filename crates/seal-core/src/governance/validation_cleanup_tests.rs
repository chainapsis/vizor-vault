use super::*;
use zeroize::Zeroizing;

fn review() -> GovernanceReview {
    GovernanceReview {
        request_id: [1; 32],
        request_digest: [2; 32],
        network: crate::ReviewNetwork::Mainnet,
        account_commitment: [3; 32],
        consensus_branch_id: 0xc8e71055,
        round_id: [4; 32],
        round_name: "Public synthetic cleanup election".into(),
        snapshot_height: 3_500_000,
        raw_amount_zat: 25_000_000,
        delegated_amount_zat: 25_000_000,
        ballot_count: 2,
        hotkey_address: "u1publicsyntheticcleanupfixture".into(),
        hotkey_receiver: [5; 43],
        effect_hash: [6; 32],
        shielded_sighash: [7; 32],
        context_digest: [8; 32],
    }
}

#[test]
fn canonical_review_encoder_returns_a_zeroizing_internal_owner() {
    trait CleanupOwner {
        fn clears_on_drop(&self) -> bool;
    }
    impl CleanupOwner for Vec<u8> {
        fn clears_on_drop(&self) -> bool {
            false
        }
    }
    impl CleanupOwner for Zeroizing<Vec<u8>> {
        fn clears_on_drop(&self) -> bool {
            true
        }
    }

    let encoded = encode_review(
        &review(),
        crate::spend_v2::PROVISIONAL_MAX_REVIEW_CBOR_BYTES,
    )
    .unwrap();
    let mut prior_bytes = Vec::new();
    encode_review_into(&mut Encoder::new(&mut prior_bytes), &review()).unwrap();
    assert!(encoded.clears_on_drop());
    assert!(!encoded.is_empty());
    assert_eq!(&encoded[..], prior_bytes);
}

#[test]
fn partial_canonical_review_encoding_retains_a_zeroizing_owner() {
    let mut writer = ReviewWriter::new(37).unwrap();
    let initial_capacity = writer.bytes.capacity();
    assert!(encode_review_into(&mut Encoder::new(&mut writer), &review()).is_err());
    assert!(!writer.bytes.is_empty());
    assert!(writer.bytes.len() <= 37);
    assert_eq!(writer.bytes.capacity(), initial_capacity);
    let owned: Zeroizing<Vec<u8>> = writer.into_bytes();
    assert!(!owned.is_empty());
}

#[test]
fn canonical_review_writer_rejects_growth_past_its_measured_limit() {
    let mut writer = ReviewWriter::new(4).unwrap();
    let initial_capacity = writer.bytes.capacity();
    {
        let mut destination = &mut writer;
        minicbor::encode::Write::write_all(&mut destination, b"1234").unwrap();
        assert_eq!(
            minicbor::encode::Write::write_all(&mut destination, b"5"),
            Err(GovernanceValidationError::Review)
        );
    }
    assert_eq!(&writer.bytes[..], b"1234");
    assert_eq!(writer.bytes.capacity(), initial_capacity);
}
