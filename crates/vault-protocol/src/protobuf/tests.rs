use super::*;
use crate::{
    ActionSignature, Message, PoolId, ReviewHash, SaplingProofKeyScope, ScopedSaplingProofKey,
    signing_round::{SigningRoundRequest, SigningRoundResponse, SigningRoundResponseItem},
};

const SOURCE: &[u8] = include_bytes!(
    "../../../../fixtures/hash-domains-v1/native-producer-roundtrip/mainnet-ordinary/request.cbor"
);
const ACCOUNT: &[u8] = include_bytes!(
    "../../../../fixtures/hash-domains-v1/native-producer-roundtrip/mainnet-ordinary/account-export.cbor"
);

fn roundtrip(kind: UrMessageType, body: &[u8], pq: bool) -> usize {
    let wire = encode(kind, body).unwrap();
    assert_ne!(wire.first(), body.first());
    let restored = decode(kind, &wire).unwrap();
    assert!(*restored == body);
    let typed = crate::map_codec::decode_pending(kind, &restored, pq).unwrap();
    assert!(*typed.encode_sensitive().unwrap() == body);
    assert!(decode(kind, body).is_err());
    wire.len()
}

#[test]
fn production_shapes_preserve_the_exact_sdk_message() {
    for (kind, body) in [
        (UrMessageType::Account, ACCOUNT),
        (UrMessageType::RoundRequest, SOURCE),
        (
            UrMessageType::RoundRequest,
            &include_bytes!(
                "../../../../fixtures/hash-domains-v1/native-immediate-producer/main-immediate-17/request.cbor"
            )[..],
        ),
        (
            UrMessageType::RoundResponse,
            &include_bytes!(
                "../../../../fixtures/hash-domains-v1/native-immediate-producer/main-immediate-17/response.cbor"
            )[..],
        ),
    ] {
        roundtrip(kind, body, false);
    }
}

#[test]
fn account_preserves_optional_display_name_and_key_binding() {
    let Message::AccountExport(account) =
        crate::map_codec::decode(UrMessageType::Account, ACCOUNT).unwrap()
    else {
        unreachable!()
    };
    for name in [None, Some(""), Some("Synthetic")] {
        let account = account
            .clone()
            .with_display_name(name.map(str::to_owned))
            .unwrap()
            .with_pq_keys(Some(
                AccountPqKeys::new(vec![[1; 40]])
                    .unwrap()
                    .with_binding_signature([2; 64]),
            ));
        let body = Message::AccountExport(account).encode_sensitive().unwrap();
        roundtrip(UrMessageType::Account, &body, false);
        let mut wire = encode(UrMessageType::Account, &body).unwrap();
        let end = wire.len() - 67;
        wire.truncate(end);
        assert!(decode(UrMessageType::Account, &wire).is_err());
    }
}

#[test]
fn scoped_proof_keys_and_pending_pq_are_preserved() {
    let request = SigningRoundRequest::decode(SOURCE).unwrap();
    let kind = UrMessageType::RoundResponse;
    for pq in [false, true] {
        let pool = if pq {
            PoolId::QuantumSafe
        } else {
            PoolId::Sapling
        };
        let keys = if pq {
            Vec::new()
        } else {
            [
                SaplingProofKeyScope::External,
                SaplingProofKeyScope::Internal,
            ]
            .into_iter()
            .map(|scope| ScopedSaplingProofKey::from_bytes(scope, &[0x37; 64]).unwrap())
            .collect()
        };
        let signatures = (0..16)
            .map(|i| ActionSignature {
                pool,
                action_index: i,
                signature: vec![0x42; pool.signature_bytes()].into_boxed_slice(),
            })
            .collect();
        let response = SigningRoundResponse::new_for_pending(
            &request,
            ReviewHash::new([0x11; 32]),
            vec![SigningRoundResponseItem::new(signatures)],
            keys,
            pq,
        )
        .unwrap();
        let body = response.encode_sensitive().unwrap();
        let length = roundtrip(kind, &body, pq);
        assert!(length < response.limit().bytes);
        assert!(SigningRoundResponse::decode_for_pending(&body, !pq).is_err());
    }
}

#[test]
fn malformed_wire_has_no_alternative_parse() {
    let kind = UrMessageType::RoundRequest;
    let bytes = encode(kind, SOURCE).unwrap();
    assert_eq!(bytes[0], 0x12);
    for len in 0..bytes.len() {
        let result =
            decode(kind, &bytes[..len]).and_then(|body| SigningRoundRequest::decode(&body));
        assert!(result.is_err());
    }
    for bad in [
        &[0x92, 0][..],                        // redundant varint byte
        &[0x92, 0x80, 0x80, 0x80, 0x10],       // overflow
        &[0x12, 0xff, 0xff, 0xff, 0xff, 0x0f], // oversized length
        &[0x12, 0x00, 0x12],                   // repeated singular
        &[0x10],                               // wrong wire type
        &[0x08, 0x01, 0x12],                   // unknown field
    ] {
        let bad = Zeroizing::new([bad, &bytes[1..]].concat());
        assert!(decode(kind, &bad).is_err());
    }
    assert!(decode(UrMessageType::Unknown, &bytes).is_err());
    assert!(Reader(&[8, 0]).number(1).is_err());
    assert!(Reader(&[8, 0x80, 0]).number(1).is_err());
    assert!(Reader(&[10, 0, 10, 0]).repeated(1, 1).is_err());
}

#[test]
fn unequal_packed_fields_are_not_truncated() {
    let kind = UrMessageType::RoundResponse;
    let mut body = Zeroizing::new(vec![
        18, 0, 24, 1, 34, 0, 58, 0, 66, 0, 82, 8, 10, 1, 2, 18, 1, 0, 26, 0,
    ]);
    body[11] = 9;
    body[13] = 2;
    body.insert(15, 2);
    assert!(decode(kind, &body).is_err());
}

#[test]
fn refuses_unrepresented_child_keys_instead_of_changing_the_request() {
    let mut request = Zeroizing::new(SOURCE.to_vec());
    let i = request
        .windows(5)
        .position(|w| w == [9, 0x81, 0xa4, 1, 0])
        .unwrap();
    request[i + 2] = 0xa5;
    request.extend_from_slice(&[21, 0]);
    assert!(encode(UrMessageType::RoundRequest, &request).is_err());
}
