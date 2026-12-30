//! Public synthetic authority, canonical identity and bounds counterexamples.
#[path = "support/protobuf.rs"]
mod proto;
use sha2::{Digest, Sha256};
use vizor_vault_protocol::{
    AccountCommitment, ActionSignature, NetworkId, PoolId, RequestId, ReviewHash, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};
fn child(id: u8, size: usize) -> SigningRequest {
    SigningRequest::new(
        RequestId::new([id; 32]),
        NetworkId::Testnet,
        AccountCommitment::new([2; 32]),
        vec![id; size],
    )
    .unwrap()
}
fn request() -> SigningRoundRequest {
    SigningRoundRequest::new(
        LogicalOperationId::new([1; 32]),
        NetworkId::Testnet,
        AccountCommitment::new([2; 32]),
        vec![
            SigningRoundRequestChild::new(0, child(3, 4)),
            SigningRoundRequestChild::new(1, child(4, 5)),
        ],
    )
    .unwrap()
}
fn sig(index: u32) -> ActionSignature {
    ActionSignature {
        pool: PoolId::Ironwood,
        action_index: index,
        signature: [6; 64].into(),
    }
}
fn response(r: &SigningRoundRequest) -> SigningRoundResponse {
    SigningRoundResponse::new(
        r,
        ReviewHash::new([5; 32]),
        vec![SigningRoundResponseItem::new(vec![sig(0)]); 2],
    )
    .unwrap()
}
// The synthetic rounds above use single-byte tags, lengths and networks.
fn fields(mut bytes: &[u8]) -> Vec<(u8, Vec<u8>)> {
    let mut result = Vec::new();
    while !bytes.is_empty() {
        let n = match bytes[0] & 7 {
            0 => 1,
            2 => 1 + usize::from(bytes[1]),
            _ => panic!(),
        };
        result.push((bytes[0] >> 3, bytes[1..1 + n].to_vec()));
        bytes = &bytes[1 + n..];
    }
    result
}
fn assemble(fields: Vec<(u8, Vec<u8>)>) -> Vec<u8> {
    let mut out = Vec::new();
    for (id, value) in fields {
        out.push(id << 3 | if id == 3 { 0 } else { 2 });
        out.extend(value);
    }
    out
}
fn add(bytes: &[u8], key: u8, value: Vec<u8>) -> Vec<u8> {
    let mut out = bytes.to_owned();
    proto::field(&mut out, key, &value);
    out
}
#[test]
fn each_removed_authority_key_rejects_even_empty() {
    let r = request();
    let request = r.encode().unwrap();
    let response = response(&r).encode().unwrap();
    for key in [5, 6, 7, 8, 10] {
        for value in [vec![], vec![0]] {
            assert!(
                SigningRoundRequest::decode(&add(&request, key, value)).is_err(),
                "key {key}"
            );
        }
    }
    for key in [5, 6, 9] {
        for value in [vec![], vec![0]] {
            assert!(
                SigningRoundResponse::decode(&add(&response, key, value)).is_err(),
                "key {key}"
            );
        }
    }
}
#[test]
fn undeclared_information_fields_are_rejected() {
    let r = request();
    let request = r.encode().unwrap();
    let response = response(&r).encode().unwrap();
    for value in [vec![], vec![1], vec![0; 1025]] {
        assert!(SigningRoundRequest::decode(&add(&request, 21, value.clone())).is_err());
        assert!(SigningRoundResponse::decode(&add(&response, 21, value)).is_err());
    }
}
#[test]
fn required_fields_canonical_field_order_trailing_data_and_closed_children_are_enforced() {
    let r = request();
    let bytes = r.encode().unwrap();
    for key in [2, 3, 4, 9] {
        assert!(
            SigningRoundRequest::decode(&assemble(
                fields(&bytes)
                    .into_iter()
                    .filter(|(k, _)| *k != key)
                    .collect()
            ))
            .is_err()
        );
    }
    let resp = response(&r).encode().unwrap();
    for key in [2, 3, 4, 7, 8, 10] {
        assert!(
            SigningRoundResponse::decode(&assemble(
                fields(&resp)
                    .into_iter()
                    .filter(|(k, _)| *k != key)
                    .collect()
            ))
            .is_err()
        );
    }
    assert!(SigningRoundRequest::decode(&add(&bytes, 2, vec![])).is_err());
    let mut trailing = bytes.clone();
    trailing.push(0);
    assert!(SigningRoundRequest::decode(&trailing).is_err());
    let mut reversed = fields(&bytes);
    reversed.reverse();
    assert!(SigningRoundRequest::decode(&assemble(reversed)).is_err());
    let mut fs = fields(&bytes);
    assert_eq!(assemble(fs.clone()), bytes);
    let child = fs.iter_mut().find(|(key, _)| *key == 9).unwrap();
    let changed = add(&child.1[1..], 21, vec![1]);
    child.1 = proto::varint(changed.len() as u64);
    child.1.extend(changed);
    assert!(SigningRoundRequest::decode(&assemble(fs)).is_err());
}
#[test]
fn constructor_checks_identity_order_network_account_and_exact_child_hash() {
    let r = request();
    let make = |children| {
        SigningRoundRequest::new(
            r.operation_id(),
            r.network(),
            r.account_commitment(),
            children,
        )
    };
    assert!(make(vec![]).is_err());
    assert!(make(vec![SigningRoundRequestChild::new(1, child(3, 4))]).is_err());
    assert!(
        make(vec![
            SigningRoundRequestChild::new(0, child(3, 4)),
            SigningRoundRequestChild::new(1, child(3, 4))
        ])
        .is_err()
    );
    let mut bad = child(3, 4);
    bad.network = NetworkId::Mainnet;
    assert!(make(vec![SigningRoundRequestChild::new(0, bad)]).is_err());
    let mut bad = child(3, 4);
    bad.account_commitment = AccountCommitment::new([9; 32]);
    assert!(make(vec![SigningRoundRequestChild::new(0, bad)]).is_err());
    let mut bad = child(3, 4);
    bad.request_digest = vizor_vault_protocol::RequestDigest::new([0; 32]);
    assert!(make(vec![SigningRoundRequestChild::new(0, bad)]).is_err());
}
#[test]
fn request_hash_matches_exact_domain_and_deterministic_preimage_and_binds_authority() {
    let r = request();
    let mut preimage = Vec::new();
    proto::field(&mut preimage, 1, r.operation_id().as_bytes());
    preimage.extend([16, 2]);
    proto::field(&mut preimage, 3, r.account_commitment().as_bytes());
    for c in r.children() {
        let mut encoded = Vec::new();
        if c.ordinal() != 0 {
            encoded.extend([8, c.ordinal() as u8]);
        }
        proto::field(&mut encoded, 2, c.request().request_id.as_bytes());
        proto::field(&mut encoded, 3, c.request().request_digest.as_bytes());
        proto::field(&mut preimage, 4, &encoded);
    }
    let mut h = Sha256::new();
    h.update(vizor_vault_protocol::hash_domains::INDEPENDENT_REQUEST);
    h.update(&preimage);
    assert_eq!(r.round_digest().as_bytes(), &<[u8; 32]>::from(h.finalize()));
    let changed = SigningRoundRequest::new(
        LogicalOperationId::new([9; 32]),
        r.network(),
        r.account_commitment(),
        r.children().to_vec(),
    )
    .unwrap();
    assert_ne!(r.round_digest(), changed.round_digest());
    let reversed = SigningRoundRequest::new(
        r.operation_id(),
        r.network(),
        r.account_commitment(),
        vec![
            SigningRoundRequestChild::new(0, r.children()[1].request().clone()),
            SigningRoundRequestChild::new(1, r.children()[0].request().clone()),
        ],
    )
    .unwrap();
    assert_ne!(r.round_digest(), reversed.round_digest());
    assert_eq!(r.operation_id(), reversed.operation_id());
    assert!(
        response(&r)
            .verify_binding(&reversed, ReviewHash::new([5; 32]))
            .is_err()
    );
    let response = response(&r);
    assert!(
        response
            .verify_binding(&changed, ReviewHash::new([5; 32]))
            .is_err()
    );
    assert!(
        response
            .verify_binding(&r, ReviewHash::new([9; 32]))
            .is_err()
    );
}
#[test]
fn response_signature_counts_coordinates_and_request_count_are_exact() {
    let r = request();
    let make = |items| SigningRoundResponse::new(&r, ReviewHash::new([5; 32]), items);
    assert!(make(vec![]).is_err());
    assert!(make(vec![SigningRoundResponseItem::new(vec![sig(0)])]).is_err());
    assert!(make(vec![SigningRoundResponseItem::new(vec![]); 2]).is_err());
    assert!(make(vec![SigningRoundResponseItem::new(vec![sig(0), sig(0)]); 2]).is_err());
    assert!(make(vec![SigningRoundResponseItem::new(vec![sig(1), sig(0)]); 2]).is_err());
    let items = |a: u32, b: u32| {
        vec![
            SigningRoundResponseItem::new((0..a).map(sig).collect()),
            SigningRoundResponseItem::new((0..b).map(sig).collect()),
        ]
    };
    assert!(make(items(64, 64)).is_ok());
    assert!(make(items(65, 1)).is_err());
}

#[test]
fn each_response_authority_header_rejects_an_isolated_substitution() {
    let request = request();
    let original = response(&request).encode().unwrap();
    for key in [2, 3, 4, 7] {
        let mut changed = fields(&original);
        let field = changed.iter_mut().find(|(k, _)| *k == key).unwrap();
        if key == 3 {
            field.1 = vec![NetworkId::Mainnet as u8];
        } else {
            let last = field.1.len() - 1;
            field.1[last] ^= 1;
        }
        let changed = assemble(changed);
        let before = fields(&original);
        let after = fields(&changed);
        assert_eq!(
            before
                .iter()
                .zip(&after)
                .filter(|(a, b)| a != b)
                .map(|(a, _)| a.0)
                .collect::<Vec<_>>(),
            vec![key]
        );
        let response = SigningRoundResponse::decode(&changed)
            .expect("isolated header mutation stays well formed");
        assert!(
            response
                .verify_binding(&request, ReviewHash::new([5; 32]))
                .is_err(),
            "key {key}"
        );
    }
}
