//! Public structural vectors; real FVK/signature relations are checked in core.

use std::time::Duration;
use vault_protocol::{
    AccountCommitment, ActionSignature, Message, NetworkId, PoolId, QrTransportProfile,
    ReceiveStatus, RequestId, ReviewHash, SaplingProofKeyScope as Scope,
    ScopedSaplingProofKey as Key, SigningRequest, UrFragmentEncoder, UrMessageType, UrReassembler,
    encode_ur_fragments,
    logical_manifest::{LogicalManifestDigest, LogicalOperationId},
    signing_round::{
        AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};
use zeroize::Zeroizing;

fn request(members: usize, round: u32) -> SigningRoundRequest {
    let account = AccountCommitment::new([0x22; 32]);
    let children = (0..members)
        .map(|index| {
            let request = SigningRequest::new(
                RequestId::new([index as u8 + 1; 32]),
                NetworkId::Testnet,
                account,
                vec![1, 2, 3],
            )
            .unwrap();
            SigningRoundRequestChild::new(index as u32, request)
        })
        .collect();
    SigningRoundRequest::later(
        LogicalOperationId::new([0x33; 32]),
        NetworkId::Testnet,
        account,
        LogicalManifestDigest::new([0x44; 32]),
        round,
        AcceptedPrefixDigest::new([0x55; 32]),
        children,
    )
    .unwrap()
}

fn keys(scopes: &[Scope]) -> Vec<Key> {
    scopes
        .iter()
        .map(|scope| Key::from_bytes(*scope, &[0xa5; 64]).unwrap())
        .collect()
}

fn response(scopes: &[Scope]) -> SigningRoundResponse {
    SigningRoundResponse::new_with_sapling_proof_keys(
        &request(1, 1),
        ReviewHash::new([0x66; 32]),
        AcceptedPrefixDigest::new([0x77; 32]),
        vec![SigningRoundResponseItem::new(vec![ActionSignature {
            pool: PoolId::Sapling,
            action_index: 0,
            signature: [0x88; 64],
        }])],
        keys(scopes),
    )
    .unwrap()
}

#[test]
fn scoped_field_has_exact_cost_closed_shape_and_no_plain_or_bulk_export() {
    let base = SigningRoundResponse::new(
        &request(1, 1),
        ReviewHash::new([0x66; 32]),
        AcceptedPrefixDigest::new([0x77; 32]),
        vec![SigningRoundResponseItem::new(vec![ActionSignature {
            pool: PoolId::Orchard,
            action_index: 0,
            signature: [0x88; 64],
        }])],
    )
    .unwrap()
    .encode()
    .unwrap();
    for (scopes, extra) in [
        (&[Scope::External][..], 70),
        (&[Scope::Internal][..], 70),
        (&[Scope::External, Scope::Internal][..], 138),
    ] {
        let value = response(scopes);
        let body = value.encode_sensitive().unwrap();
        assert_eq!(body.len(), base.len() + extra);
        assert_eq!(SigningRoundResponse::decode(&body).unwrap(), value);
        assert!(value.encode().is_err());
        let message = Message::SigningRoundResponse(Box::new(value));
        assert!(message.encode().is_err());
        assert!(encode_ur_fragments(&message).is_err());
        assert_eq!(
            message.encode_sensitive().unwrap().as_slice(),
            body.as_slice()
        );
        assert!(!format!("{message:?}").contains("165"));
    }
}

#[test]
fn key_allocations_stay_fixed_across_container_moves_and_debug_is_redacted() {
    let key = Key::from_bytes(Scope::External, &[0xa5; 64]).unwrap();
    let pointer = key.key_bytes().as_ptr();
    let mut entries = vec![key];
    let old_capacity = entries.capacity();
    entries.reserve_exact(old_capacity + 1);
    assert!(entries.capacity() > old_capacity);
    entries.push(Key::from_bytes(Scope::Internal, &[0x5a; 64]).unwrap());
    assert_eq!(pointer, entries[0].key_bytes().as_ptr());
    assert_eq!(
        format!("{:?}", entries[0]),
        "ScopedSaplingProofKey { scope: External, .. }"
    );
    assert!(Key::from_bytes(Scope::External, &[0; 63]).is_err());
    assert!(Key::from_parts(Scope::External, &[0; 32], &[0; 33]).is_err());
}

#[test]
fn structural_keys_survive_each_density_and_transient_fragment_ownership() {
    for piece in [400, 200, 100] {
        let value = response(&[Scope::External, Scope::Internal]);
        let mut encoder = UrFragmentEncoder::for_signing_round_response(&value, piece).unwrap();
        let mut receiver = UrReassembler::new_for(UrMessageType::RoundResponse);
        let mut complete = None;
        for index in 0..encoder.fragment_count() {
            let frame = Zeroizing::new(encoder.next_fragment().unwrap());
            if let ReceiveStatus::Complete(message) = receiver
                .receive(&frame, Duration::from_millis(index as u64))
                .unwrap()
            {
                complete = Some(message);
            }
        }
        assert_eq!(
            complete,
            Some(Message::SigningRoundResponse(Box::new(value)))
        );
    }
}

#[test]
fn missing_extra_duplicate_reversed_unknown_or_malformed_entries_are_refused() {
    for scopes in [
        vec![],
        vec![Scope::External, Scope::External],
        vec![Scope::Internal, Scope::External],
        vec![Scope::External, Scope::Internal, Scope::Internal],
    ] {
        let result = SigningRoundResponse::new_with_sapling_proof_keys(
            &request(1, 1),
            ReviewHash::new([1; 32]),
            AcceptedPrefixDigest::new([2; 32]),
            vec![SigningRoundResponseItem::new(vec![ActionSignature {
                pool: PoolId::Sapling,
                action_index: 0,
                signature: [3; 64],
            }])],
            keys(&scopes),
        );
        assert!(result.is_err());
    }
    let body = response(&[Scope::External]).encode_sensitive().unwrap();
    // Field 11 is the final tuple. Replace its actual CBOR with malformed
    // public inputs; no secret values are printed or persisted.
    let prefix = &body[..body.len() - 70];
    for field in [
        vec![11, 0x80],
        vec![11, 0xf6],
        vec![11, 0x81, 0x82, 2, 0x58, 0x40],
        vec![11, 0x81, 0x83, 0, 0x58, 0x40],
        vec![11, 0x81, 0x82, 0, 0x58, 0x3f],
    ] {
        let mut changed = Zeroizing::new(prefix.to_vec());
        changed.extend_from_slice(&field);
        changed.extend_from_slice(&[0xa5; 64]);
        assert!(SigningRoundResponse::decode(&changed).is_err());
    }
    let mut missing = Zeroizing::new(prefix.to_vec());
    missing[0] = 0xa9;
    assert!(SigningRoundResponse::decode(&missing).is_err());
}

#[test]
fn maximum_authoritative_shape_fits_unchanged_cycles_at_every_density() {
    let request = request(40, u32::MAX);
    let items = (0..40)
        .map(|member| {
            let count = match member {
                0 => 34,
                1 => 24,
                _ => 1,
            };
            SigningRoundResponseItem::new(
                (0..count)
                    .map(|index| ActionSignature {
                        pool: if member < 2 {
                            PoolId::Sapling
                        } else {
                            PoolId::Ironwood
                        },
                        action_index: u32::MAX - (count - 1 - index),
                        signature: [0x5a; 64],
                    })
                    .collect(),
            )
        })
        .collect();
    // Conservative protocol-width maximum, including two large child-array
    // headers. Native PCZT validation further bounds actual action indices.
    let value = SigningRoundResponse::new_with_sapling_proof_keys(
        &request,
        ReviewHash::new([1; 32]),
        AcceptedPrefixDigest::new([2; 32]),
        items,
        keys(&[Scope::External, Scope::Internal]),
    )
    .unwrap();
    assert_eq!(
        value
            .children()
            .iter()
            .map(|child| child.signatures().len())
            .sum::<usize>(),
        96
    );
    let bytes = value.encode_sensitive().unwrap();
    assert_eq!(bytes.len(), 7410);
    for (piece, count, cap) in [(400, 19, 32), (200, 38, 64), (100, 75, 128)] {
        let encoder = UrFragmentEncoder::for_signing_round_response(&value, piece).unwrap();
        let profile = QrTransportProfile {
            fragment_data_bytes: piece,
            frame_interval: Duration::from_millis(200),
            max_source_parts: cap,
            max_transport_bytes: 12800,
            max_fragment_utf8_bytes: 4096,
            max_renderable_qr_utf8_bytes: 4096,
            max_unique_fragments: 256,
            max_ingest_attempts: 512,
            max_cumulative_fragment_bytes: 512 * 1024,
        };
        assert_eq!(profile.shape(bytes.len()).unwrap().primary_parts, count);
        assert_eq!(encoder.fragment_count(), count);
        assert_eq!(profile.shape(12800).unwrap().primary_parts, cap);
        assert!(profile.shape(12801).is_err());
    }
}
