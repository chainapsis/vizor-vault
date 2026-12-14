//! Public synthetic authority, canonical identity and bounds counterexamples.
use minicbor::{Decoder, Encoder};
use sha2::{Digest, Sha256};
use vault_protocol::{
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
        signature: [6; 64],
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
fn fields(bytes: &[u8]) -> Vec<(u8, Vec<u8>)> {
    let mut d = Decoder::new(bytes);
    let count = d.map().unwrap().unwrap();
    let mut fields = Vec::new();
    for _ in 0..count {
        let key = d.u8().unwrap();
        let start = d.position();
        d.skip().unwrap();
        fields.push((key, bytes[start..d.position()].to_vec()));
    }
    fields
}
fn map(mut fields: Vec<(u8, Vec<u8>)>) -> Vec<u8> {
    fields.sort_by_key(|(k, _)| *k);
    let mut e = Encoder::new(Vec::new());
    e.map(fields.len() as u64).unwrap();
    for (k, v) in fields {
        e.u8(k).unwrap();
        e.writer_mut().extend(v);
    }
    e.into_writer()
}
fn add(bytes: &[u8], key: u8, value: Vec<u8>) -> Vec<u8> {
    let mut f = fields(bytes);
    f.push((key, value));
    map(f)
}
#[test]
fn each_removed_authority_key_rejects_even_null() {
    let r = request();
    let request = r.encode().unwrap();
    let response = response(&r).encode().unwrap();
    for key in [5, 6, 7, 8, 10] {
        for value in [vec![0xf6], vec![0]] {
            assert!(
                SigningRoundRequest::decode(&add(&request, key, value)).is_err(),
                "key {key}"
            );
        }
    }
    for key in [5, 6, 9] {
        for value in [vec![0xf6], vec![0]] {
            assert!(
                SigningRoundResponse::decode(&add(&response, key, value)).is_err(),
                "key {key}"
            );
        }
    }
}
#[test]
fn admitted_information_has_canonical_authority_identity_but_invalid_information_rejects() {
    let r = request();
    let bytes = r.encode().unwrap();
    for info in [vec![0xf6], vec![0x82, 0x01, 0xf5], vec![0x61, b'x']] {
        let body = add(&bytes, 21, info);
        assert_ne!(body, bytes);
        let decoded = SigningRoundRequest::decode(&body).unwrap();
        assert_eq!(decoded, r);
        assert_eq!(decoded.round_digest(), r.round_digest());
        assert_eq!(decoded.encode().unwrap(), bytes);
    }
    for invalid in [vec![0x18, 0x00], vec![0x9f, 0xff], {
        let mut e = Encoder::new(Vec::new());
        e.bytes(&vec![0; 1025]).unwrap();
        e.into_writer()
    }] {
        assert!(SigningRoundRequest::decode(&add(&bytes, 21, invalid)).is_err());
    }
    let resp = response(&r);
    let body = resp.encode().unwrap();
    let decorated = SigningRoundResponse::decode(&add(&body, 21, vec![0xf6])).unwrap();
    assert_eq!(decorated, resp);
}
#[test]
fn required_fields_canonical_map_order_trailing_data_and_closed_children_are_enforced() {
    let r = request();
    let bytes = r.encode().unwrap();
    for key in [2, 3, 4, 9] {
        assert!(
            SigningRoundRequest::decode(&map(fields(&bytes)
                .into_iter()
                .filter(|(k, _)| *k != key)
                .collect()))
            .is_err()
        );
    }
    let resp = response(&r).encode().unwrap();
    for key in [2, 3, 4, 7, 8, 10] {
        assert!(
            SigningRoundResponse::decode(&map(fields(&resp)
                .into_iter()
                .filter(|(k, _)| *k != key)
                .collect()))
            .is_err()
        );
    }
    assert!(SigningRoundRequest::decode(&add(&bytes, 2, vec![0xf6])).is_err());
    let mut trailing = bytes.clone();
    trailing.push(0);
    assert!(SigningRoundRequest::decode(&trailing).is_err());
    let mut reversed = fields(&bytes);
    reversed.reverse();
    let mut e = Encoder::new(Vec::new());
    e.map(4).unwrap();
    for (k, v) in reversed {
        e.u8(k).unwrap();
        e.writer_mut().extend(v);
    }
    assert!(SigningRoundRequest::decode(&e.into_writer()).is_err());
    let mut fs = fields(&bytes);
    let children = fs.iter_mut().find(|(k, _)| *k == 9).unwrap();
    let mut d = Decoder::new(&children.1);
    let n = d.array().unwrap().unwrap();
    let mut e = Encoder::new(Vec::new());
    e.array(n).unwrap();
    for i in 0..n {
        let start = d.position();
        d.skip().unwrap();
        let b = &children.1[start..d.position()];
        e.writer_mut().extend(if i == 0 {
            add(b, 21, vec![0xf6])
        } else {
            b.to_vec()
        });
    }
    children.1 = e.into_writer();
    assert!(SigningRoundRequest::decode(&map(fs)).is_err());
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
    bad.request_digest = vault_protocol::RequestDigest::new([0; 32]);
    assert!(make(vec![SigningRoundRequestChild::new(0, bad)]).is_err());
}
#[test]
fn request_hash_matches_exact_domain_and_deterministic_preimage_and_binds_authority() {
    let r = request();
    let mut e = Encoder::new(Vec::new());
    e.array(4)
        .unwrap()
        .bytes(r.operation_id().as_bytes())
        .unwrap()
        .u8(2)
        .unwrap()
        .bytes(r.account_commitment().as_bytes())
        .unwrap()
        .array(2)
        .unwrap();
    for c in r.children() {
        e.array(3)
            .unwrap()
            .u32(c.ordinal())
            .unwrap()
            .bytes(c.request().request_id.as_bytes())
            .unwrap()
            .bytes(c.request().request_digest.as_bytes())
            .unwrap();
    }
    let preimage = e.into_writer();
    let mut h = Sha256::new();
    h.update(vault_protocol::hash_domains::INDEPENDENT_REQUEST);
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
    assert!(make(items(64, 32)).is_ok());
    assert!(make(items(64, 33)).is_err());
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
        let changed = map(changed);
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
