//! Public synthetic producer facts, never production custody material.
use super::*;
use pczt::Pczt;
use serde_with::{As, Same};
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, path::Path};
use vault_protocol::{
    Message, RequestId, SigningRequest, UrMessageType, logical_manifest::LogicalOperationId,
    signing_round::SigningRoundRequestChild,
};
#[path = "../../../vault-protocol/tests/support/retained_response_facts.rs"]
mod response_facts;
use crate::retained_round_test_facts as retained;
fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(40, 4096, 96, 8 * 1024 * 1024, 40).unwrap()
}
fn account(path: &Path) -> SigningAccountContext {
    let Message::AccountExport(e) = Message::decode_for_ur_type(
        UrMessageType::Account.as_str(),
        &std::fs::read(path).unwrap(),
    )
    .unwrap() else {
        panic!("public account")
    };
    SigningAccountContext::from_account_export(&e).unwrap()
}
fn rebind(
    p: &PreparedCustodyFreeRound,
    request: &SigningRoundRequest,
    path: &Path,
) -> SigningRoundResponse {
    let old = response_facts::structural_response(&std::fs::read(path).unwrap(), request);
    assert!(old.sapling_proof_keys().is_empty());
    SigningRoundResponse::new(
        request,
        ReviewHash::new(*p.review().binding().as_bytes()),
        old.children().to_vec(),
    )
    .unwrap()
}
#[test]
fn all_retained_payment_facts_verify_independently_with_new_review_and_original_signatures() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/signing-round-v1");
    let mut count = 0;
    for network in ["mainnet", "testnet"] {
        for case in [
            "base-ordinary-ironwood",
            "base-independent-two-round",
            "base-owned-transparent-two-round",
            "nfkd-hidden-owned-transparent-two-round",
        ] {
            let path = root.join(network).join(case);
            let c = account(&path.join("account-export.cbor"));
            for index in 0..if case == "base-ordinary-ironwood" {
                1
            } else {
                2
            } {
                let req = retained::request(
                    &std::fs::read(path.join(format!("rounds/{index:03}-request.cbor"))).unwrap(),
                    [count + 1; 32],
                );
                let p = prepare_request(
                    &c,
                    SpendPolicy::provisional(req.network()),
                    req.clone(),
                    limits(),
                )
                .unwrap();
                let resp = rebind(
                    &p,
                    &req,
                    &path.join(format!("rounds/{index:03}-response.cbor")),
                );
                let projected = p.response_projection(600).unwrap();
                let encoded = resp.encode_sensitive().unwrap();
                assert_eq!(projected.canonical_bytes(), encoded.len());
                p.verify_response(&encoded).unwrap();
                count += 1;
            }
        }
    }
    assert_eq!(count, 14);
}
#[test]
fn linked_producers_derive_current_edges_and_reject_signature_or_review_rebinding() {
    let root =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/transparent-tex-operations");
    for (network, parent) in [
        ("mainnet", "transparent"),
        ("testnet", "transparent"),
        ("testnet", "shielded"),
    ] {
        let path = root.join(format!("linked-ordinary-{parent}-parent-{network}"));
        let c = account(&path.join("account.cbor"));
        let req = retained::request(
            &std::fs::read(path.join("request.cbor")).unwrap(),
            [0x91; 32],
        );
        let policy = SpendPolicy::provisional(req.network());
        let p = prepare_request(&c, policy, req.clone(), limits()).unwrap();
        assert_eq!(p.review().verified_intermediates().len(), 1);
        let response = rebind(&p, &req, &path.join("response.cbor"));
        let encoded = response.encode_sensitive().unwrap();
        p.verify_response(&encoded).unwrap();
        let p = prepare_request(&c, policy, req.clone(), limits()).unwrap();
        let wrong =
            SigningRoundResponse::new(&req, ReviewHash::new([0; 32]), response.children().to_vec())
                .unwrap()
                .encode()
                .unwrap();
        assert_eq!(
            p.verify_response(&wrong).err(),
            Some(SigningRoundVerificationError::Binding)
        );
        let p = prepare_request(&c, policy, req.clone(), limits()).unwrap();
        let mut items = response.children().to_vec();
        let mut signatures = items[0].signatures().to_vec();
        signatures[0].signature[0] ^= 1;
        items[0] = SigningRoundResponseItem::new(signatures);
        let wrong = SigningRoundResponse::new(
            &req,
            ReviewHash::new(*p.review().binding().as_bytes()),
            items,
        )
        .unwrap()
        .encode()
        .unwrap();
        assert_eq!(
            p.verify_response(&wrong).err(),
            Some(SigningRoundVerificationError::Signature)
        );
    }
}

#[derive(serde::Deserialize, serde::Serialize)]
struct TransparentBundleWire {
    inputs: Vec<TransparentInputWire>,
    #[serde(rename = "outputs")]
    _outputs: Vec<TransparentOutputWire>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct TransparentInputWire {
    prevout_txid: [u8; 32],
    prevout_index: u32,
    sequence: Option<u32>,
    required_time_lock_time: Option<u32>,
    required_height_lock_time: Option<u32>,
    script_sig: Option<Vec<u8>>,
    value: u64,
    script_pubkey: Vec<u8>,
    redeem_script: Option<Vec<u8>>,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    partial_signatures: BTreeMap<[u8; 33], Vec<u8>>,
    sighash_type: u8,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    ripemd160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    sha256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    hash160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    hash256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    #[serde(rename = "proprietary")]
    _proprietary: BTreeMap<String, Vec<u8>>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct TransparentOutputWire {
    value: u64,
    script_pubkey: Vec<u8>,
    redeem_script: Option<Vec<u8>>,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    #[serde(rename = "user_address")]
    _user_address: Option<String>,
    #[serde(rename = "proprietary")]
    _proprietary: BTreeMap<String, Vec<u8>>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct Zip32Wire {
    seed_fingerprint: [u8; 32],
    derivation_path: Vec<u32>,
}

fn replace_transparent(pczt: &Pczt, wire: &TransparentBundleWire) -> Pczt {
    let original = pczt.clone().serialize().unwrap();
    let before = postcard::to_allocvec(pczt.transparent()).unwrap();
    let start = 9 + postcard::to_allocvec(pczt.global()).unwrap().len();
    assert_eq!(original[start - 1], 1);
    assert_eq!(&original[start..start + before.len()], before);
    let mut modified = original[..start].to_vec();
    modified.extend(postcard::to_allocvec(wire).unwrap());
    // New transparent-only synthetic transactions, with no copied shielded
    // padding signatures whose old sighash would no longer bind these effects.
    // V2 represents the three absent shielded bundles as None.
    modified.extend_from_slice(&[0, 0, 0]);
    Pczt::parse(&modified).unwrap()
}
fn wire(pczt: &Pczt) -> TransparentBundleWire {
    postcard::from_bytes(&postcard::to_allocvec(pczt.transparent()).unwrap()).unwrap()
}
fn flag_producer() -> (SigningAccountContext, SigningRoundRequest) {
    use transparent::{
        address::TransparentAddress,
        keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope},
    };
    use zcash_script::script::Evaluable;
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "../../fixtures/transparent-tex-operations/linked-ordinary-transparent-parent-testnet",
    );
    let c = account(&root.join("account.cbor"));
    let export = c.account_export();
    let pubkey = AccountPubKey::deserialize(&c.transparent_context().serialized_account_pubkey())
        .unwrap()
        .derive_address_pubkey(
            TransparentKeyScope::INTERNAL,
            NonHardenedChildIndex::from_index(1001).unwrap(),
        )
        .unwrap()
        .serialize();
    let script =
        TransparentAddress::from_pubkey(&secp256k1::PublicKey::from_slice(&pubkey).unwrap())
            .script()
            .to_bytes();
    let derivation = || Zip32Wire {
        seed_fingerprint: c.transparent_context().seed_fingerprint(),
        derivation_path: vec![44 | (1 << 31), 1 | (1 << 31), 1 << 31, 1, 1001],
    };
    let parent = Pczt::parse(&std::fs::read(root.join("parent.pczt")).unwrap()).unwrap();
    let mut w = wire(&parent);
    // The retained child spends the parent's first transparent output. Replace
    // that output with a real selected-account Internal/1001 key and script.
    w._outputs[0].script_pubkey = script.clone();
    w._outputs[0].bip32_derivation.clear();
    w._outputs[0].bip32_derivation.insert(pubkey, derivation());
    w._outputs[0]._user_address = None;
    let parent = replace_transparent(&parent, &w);
    let effect = crate::transaction_effect_hash(parent.clone()).unwrap();
    let child = Pczt::parse(&std::fs::read(root.join("child.pczt")).unwrap()).unwrap();
    let mut w = wire(&child);
    w.inputs[0].prevout_txid = effect;
    w.inputs[0].script_pubkey = script;
    w.inputs[0].bip32_derivation.clear();
    w.inputs[0].bip32_derivation.insert(pubkey, derivation());
    let child = replace_transparent(&child, &w);
    let children = [parent, child]
        .into_iter()
        .enumerate()
        .map(|(i, p)| {
            SigningRoundRequestChild::new(
                i as u32,
                SigningRequest::new(
                    RequestId::new([i as u8 + 1; 32]),
                    export.network,
                    export.account_commitment,
                    p.serialize().unwrap(),
                )
                .unwrap(),
            )
        })
        .collect();
    let req = SigningRoundRequest::new(
        LogicalOperationId::new([0x92; 32]),
        export.network,
        export.account_commitment,
        children,
    )
    .unwrap();
    (c, req)
}
#[test]
fn real_linked_producer_retains_raw_true_and_binds_terminal_false() {
    let (c, req) = flag_producer();
    for child in req.children() {
        if let Err(error) =
            ValidatedMember::validate(&c, SpendPolicy::provisional(req.network()), child.request())
        {
            match error {
                MemberError::Spend(e) => panic!("synthetic member {}: {e:?}", child.ordinal()),
                MemberError::Voting(e) => panic!("synthetic vote: {e:?}"),
            }
        }
    }
    let p = prepare_request(
        &c,
        SpendPolicy::provisional(req.network()),
        req.clone(),
        limits(),
    )
    .unwrap();
    assert!(
        p.state.members[0]
            .review()
            .payment()
            .unwrap()
            .change_index_unusual
    );
    assert!(!p.review().member_change_index_reviews()[0].unusual());
    assert!(!p.review().change_index_unusual());
    assert_eq!(p.review().verified_intermediates().len(), 1);
    let parent_only = SigningRoundRequest::new(
        LogicalOperationId::new([0x93; 32]),
        req.network(),
        req.account_commitment(),
        vec![req.children()[0].clone()],
    )
    .unwrap();
    let alone = prepare_request(
        &c,
        SpendPolicy::provisional(req.network()),
        parent_only,
        limits(),
    )
    .unwrap();
    assert!(alone.review().member_change_index_reviews()[0].unusual());
    assert!(alone.review().change_index_unusual());
    assert!(alone.review().verified_intermediates().is_empty());
    let refs = p
        .state
        .members
        .iter()
        .enumerate()
        .map(|(i, m)| (i as u32, SigningMemberRef::from(m)))
        .collect::<Vec<_>>();
    let preimage = super::review_binding::test_preimage(&req, &refs, p.review());
    let mut hash = Sha256::new();
    hash.update(b"vizor-vault/independent-review/v1\0");
    hash.update(&preimage);
    assert_eq!(
        *p.review().binding().as_bytes(),
        <[u8; 32]>::from(hash.finalize())
    );
    let vector = serde_json::json!({"request":hex(&req.encode().unwrap()),"hreq":hex(req.round_digest().as_bytes()),"review_preimage":hex(&preimage),"hreview":hex(p.review().binding().as_bytes()),"member0_review_hash":hex(p.state.members[0].review_hash().as_bytes()),"raw":true,"terminal":false,"aggregate":false});
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/independent-request-differing-flags.json");
    if std::env::var_os("VAULT_WRITE_INDEPENDENT_VECTOR").is_some() {
        std::fs::write(&path, serde_json::to_string_pretty(&vector).unwrap() + "\n").unwrap();
    }
    assert_eq!(
        serde_json::from_slice::<serde_json::Value>(&std::fs::read(path).unwrap()).unwrap(),
        vector
    );
    let mut state = p.state;
    state.review.member_change_index_reviews[0].unusual = true;
    let refs = state
        .members
        .iter()
        .enumerate()
        .map(|(i, m)| (i as u32, SigningMemberRef::from(m)))
        .collect::<Vec<_>>();
    let wrong =
        independent_review_binding(&req, &refs, &state.review, limits().max_review_bytes).unwrap();
    assert_ne!(wrong, state.review.binding());
    let items = state
        .members
        .iter()
        .map(|m| {
            SigningRoundResponseItem::new(
                m.required_signatures()
                    .iter()
                    .map(|s| ActionSignature {
                        pool: pool_from_review(s.pool).unwrap(),
                        action_index: s.action_index,
                        signature: [0; 64],
                    })
                    .collect(),
            )
        })
        .collect();
    let response = SigningRoundResponse::new(&req, ReviewHash::new(*wrong.as_bytes()), items)
        .unwrap()
        .encode()
        .unwrap();
    let fresh =
        prepare_request(&c, SpendPolicy::provisional(req.network()), req, limits()).unwrap();
    assert_eq!(
        fresh.verify_response(&response).err(),
        Some(SigningRoundVerificationError::Binding)
    );
}
fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
