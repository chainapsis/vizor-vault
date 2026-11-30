#![cfg(all(feature = "native-vault", feature = "test-authorization"))]
//! Existing public signing-round corpus; no real wallet or native custody.
use proptest::prelude::*;
use std::{
    path::{Path, PathBuf},
    sync::Arc,
};
use vault_core::{
    signing_account::SigningAccountContext,
    signing_round_verification::{
        SigningRoundLimits, prepare_round_continuation, prepare_round_zero,
    },
    spend_v2::{SpendPolicyV2, SpendScopeV2, sign_spend_v2, validate_spend_v2},
};
use vault_protocol::{
    Message, NetworkId, RequestId, ReviewHash, SigningRequest, UrMessageType,
    logical_manifest::{LogicalManifestChild, LogicalManifestRound, LogicalSigningManifest},
    signing_round::{
        AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};

#[path = "support/current_account.rs"]
mod current_account;

fn public_seed() -> [u8; 64] {
    bip39::Mnemonic::from_entropy(&[0; 32])
        .unwrap()
        .to_seed_normalized("")
}

fn case(network: bool, shape: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/signing-round-v1")
        .join(if network { "mainnet" } else { "testnet" })
        .join(shape)
}
fn context(path: &Path) -> SigningAccountContext {
    let Message::AccountExport(export) = Message::decode_for_ur_type(
        UrMessageType::Account.as_str(),
        &std::fs::read(path.join("account-export.cbor")).unwrap(),
    )
    .unwrap() else {
        unreachable!()
    };
    assert!(SigningAccountContext::from_account_export(&export).is_err());
    let current = current_account::account_export_from_seed(export.network, &public_seed());
    SigningAccountContext::from_account_export(&current).unwrap()
}
fn read_round(path: &Path, index: usize) -> SigningRoundRequest {
    let frozen = SigningRoundRequest::decode(
        &std::fs::read(path.join(format!("rounds/{index:03}-request.cbor"))).unwrap(),
    )
    .unwrap();
    assert_eq!(index, 0, "continuations need the accepted current prefix");
    project_round_zero(&frozen, context(path).account_export().account_commitment)
}
fn project_round_zero(
    frozen: &SigningRoundRequest,
    account_commitment: vault_protocol::AccountCommitment,
) -> SigningRoundRequest {
    let children = frozen
        .children()
        .iter()
        .map(|child| {
            SigningRoundRequestChild::new(
                child.global_ordinal(),
                SigningRequest::new(
                    child.request().request_id,
                    child.request().network,
                    account_commitment,
                    child.request().pczt().to_vec(),
                )
                .unwrap(),
            )
        })
        .collect::<Vec<_>>();
    let frozen_manifest = frozen.manifest().unwrap();
    let manifest = LogicalSigningManifest::new(
        frozen_manifest.operation_id(),
        frozen_manifest.network(),
        account_commitment,
        children
            .iter()
            .map(|child| {
                LogicalManifestChild::new(
                    child.global_ordinal(),
                    child.request().request_id,
                    child.request().request_digest,
                )
            })
            .collect(),
        frozen_manifest.rounds().to_vec(),
        frozen_manifest.edges().to_vec(),
    )
    .unwrap();
    SigningRoundRequest::round_zero(manifest, children).unwrap()
}
fn current_response(
    path: &Path,
    request: &SigningRoundRequest,
    prepared: &vault_core::signing_round_verification::PreparedCustodyFreeRound,
    index: usize,
) -> Vec<u8> {
    let frozen = SigningRoundResponse::decode(
        &std::fs::read(path.join(format!("rounds/{index:03}-response.cbor"))).unwrap(),
    )
    .unwrap();
    SigningRoundResponse::new(
        request,
        ReviewHash::new(*prepared.review().binding().as_bytes()),
        AcceptedPrefixDigest::new(prepared.projected_prefix_digest()),
        frozen.children().to_vec(),
    )
    .unwrap()
    .encode()
    .unwrap()
}

fn project_continuation(
    frozen: &SigningRoundRequest,
    zero: &SigningRoundRequest,
    prefix: AcceptedPrefixDigest,
) -> SigningRoundRequest {
    let children = frozen
        .children()
        .iter()
        .map(|child| {
            SigningRoundRequestChild::new(
                child.global_ordinal(),
                SigningRequest::new(
                    child.request().request_id,
                    child.request().network,
                    zero.account_commitment(),
                    child.request().pczt().to_vec(),
                )
                .unwrap(),
            )
        })
        .collect();
    SigningRoundRequest::later(
        frozen.operation_id(),
        frozen.network(),
        zero.account_commitment(),
        zero.manifest_digest(),
        frozen.round_index(),
        prefix,
        children,
    )
    .unwrap()
}
fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(64, 4096, 96, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap()
}
fn replace_field(body: &[u8], target: u8, replacement: &[u8]) -> Vec<u8> {
    let mut d = minicbor::Decoder::new(body);
    let count = d.map().unwrap().unwrap();
    let mut out = minicbor::Encoder::new(Vec::new());
    out.map(count).unwrap();
    let mut result = out.into_writer();
    for _ in 0..count {
        let start = d.position();
        let key = d.u8().unwrap();
        let key_end = d.position();
        d.skip().unwrap();
        result.extend_from_slice(&body[start..key_end]);
        result.extend_from_slice(if key == target {
            replacement
        } else {
            &body[key_end..d.position()]
        });
    }
    result
}
fn bytes(value: &[u8]) -> Vec<u8> {
    let mut e = minicbor::Encoder::new(Vec::new());
    e.bytes(value).unwrap();
    e.into_writer()
}
fn uint(value: u32) -> Vec<u8> {
    let mut e = minicbor::Encoder::new(Vec::new());
    e.u32(value).unwrap();
    e.into_writer()
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 512, ..ProptestConfig::default() })]
    #[test]
    fn single_encoded_round_field_changes_are_refused_by_the_codec(
        mainnet in any::<bool>(), field in prop::sample::select(vec![2u8,3,4,5,6,7,10]),
        byte in 0usize..32, bit in 0u8..8,
    ) {
        let path = case(mainnet, "base-ordinary-ironwood");
        let original = read_round(&path, 0);
        let body = original.encode().unwrap();
        let mut d = minicbor::Decoder::new(&body);
        let count = d.map().unwrap().unwrap();
        let mut replacement = Vec::new();
        for _ in 0..count {
            let key = d.u8().unwrap();
            let start = d.position();
            d.skip().unwrap();
            if key == field {
                let mut f = minicbor::Decoder::new(&body[start..d.position()]);
                replacement = if field == 3 { uint(if mainnet { 2 } else { 1 }) }
                    else if field == 7 { uint(1) }
                    else { let mut v = f.bytes().unwrap().to_vec(); let i = byte % v.len(); v[i] ^= 1 << bit; bytes(&v) };
            }
        }
        let mutated = replace_field(&body, field, &replacement);
        prop_assert!(SigningRoundRequest::decode(&mutated).is_err());
    }

    #[test]
    fn continuation_prefix_index_and_manifest_mutations_refuse_before_review(
        mainnet in any::<bool>(), field in 0u8..3, byte in 0usize..32, bit in 0u8..8,
    ) {
        let path = case(mainnet, "base-independent-two-round");
        let context = context(&path);
        let policy = SpendPolicyV2::provisional(context.account_export().network);
        let frozen_zero = SigningRoundRequest::decode(
            &std::fs::read(path.join("rounds/000-request.cbor")).unwrap(),
        )
        .unwrap();
        let frozen_one = SigningRoundRequest::decode(
            &std::fs::read(path.join("rounds/001-request.cbor")).unwrap(),
        )
        .unwrap();
        let account = context.account_export().account_commitment;
        let zero_child = SigningRequest::new(
            frozen_zero.children()[0].request().request_id,
            frozen_zero.network(),
            account,
            frozen_zero.children()[0].request().pczt().to_vec(),
        )
        .unwrap();
        let one_child = SigningRequest::new(
            frozen_one.children()[0].request().request_id,
            frozen_one.network(),
            account,
            frozen_one.children()[0].request().pczt().to_vec(),
        )
        .unwrap();
        let frozen_manifest = frozen_zero.manifest().unwrap();
        let manifest = LogicalSigningManifest::new(
            frozen_manifest.operation_id(),
            frozen_manifest.network(),
            account,
            vec![
                LogicalManifestChild::new(0, zero_child.request_id, zero_child.request_digest),
                LogicalManifestChild::new(1, one_child.request_id, one_child.request_digest),
            ],
            frozen_manifest.rounds().to_vec(),
            frozen_manifest.edges().to_vec(),
        )
        .unwrap();
        let zero = SigningRoundRequest::round_zero(
            manifest,
            vec![SigningRoundRequestChild::new(0, zero_child)],
        )
        .unwrap();
        let prepared = prepare_round_zero(&context, policy, zero.clone(), limits()).unwrap();
        let response = current_response(&path, &zero, &prepared, 0);
        let accepted = prepared.verify_response(&response).unwrap();
        let (_, prefix) = accepted.into_parts();
        let one = project_continuation(
            &frozen_one,
            &zero,
            AcceptedPrefixDigest::new(prefix.digest()),
        );
        let mut prefix_digest = *one.expected_prefix_digest().unwrap().as_bytes();
        let mut manifest_digest = *one.manifest_digest().as_bytes();
        if field == 0 { prefix_digest[byte] ^= 1 << bit; }
        if field == 2 { manifest_digest[byte] ^= 1 << bit; }
        let mutated = SigningRoundRequest::later(one.operation_id(), one.network(), one.account_commitment(),
            vault_protocol::logical_manifest::LogicalManifestDigest::new(manifest_digest),
            if field == 1 { 2 } else { 1 }, AcceptedPrefixDigest::new(prefix_digest), one.children().to_vec());
        if let Ok(request) = mutated {
            prop_assert!(prepare_round_continuation(&context, policy, request, Arc::new(prefix), limits()).is_err());
        }
    }
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 256, ..ProptestConfig::default() })]
    #[test]
    fn changed_spend_field_is_refused_or_reviewed_and_signed_as_the_new_request(
        mainnet in any::<bool>(), field in 0u8..8, byte in 0usize..32, bit in 0u8..8,
    ) {
        let path = case(mainnet, "base-ordinary-ironwood");
        let context = context(&path);
        let policy = SpendPolicyV2::provisional(context.account_export().network);
        let round = read_round(&path, 0);
        let original = round.children()[0].request().clone();
        let validated = validate_spend_v2(policy, &original, context.account_context(), SpendScopeV2::Single).unwrap();
        let old_review = *validated.review_hash();
        let mut request = original.clone();
        if field == 0 { request.request_digest.0[byte] ^= 1 << bit; }
        else if field == 1 { request.network = if mainnet { NetworkId::Testnet } else { NetworkId::Mainnet }; }
        else if field == 2 { request.account_commitment.0[byte] ^= 1 << bit; }
        else if field == 7 {
            let mut id = request.request_id.0; id[byte] ^= 1 << bit;
            request = SigningRequest::new(RequestId::new(id), request.network, request.account_commitment, request.pczt().to_vec()).unwrap();
        } else {
            let parsed = pczt::Pczt::parse(request.pczt()).unwrap();
            let mut json = serde_json::to_value(pczt::v2::Pczt::try_from(parsed).unwrap()).unwrap();
            let index = validated.review().outputs.iter().find(|output| output.amount_zat > 0).unwrap().action_index as usize;
            let pool = if json["ironwood"]["actions"].as_array().is_some_and(|a| !a.is_empty()) { "ironwood" } else { "orchard" };
            if field == 3 {
                let value = json[pool]["actions"][index]["output"]["value"].as_u64().unwrap();
                json[pool]["actions"][index]["output"]["value"] = (value ^ (1u64 << (byte % 48))).into();
            } else if field == 4 {
                let receiver = json[pool]["actions"][index]["output"]["recipient"].as_array_mut().unwrap();
                let i = byte % receiver.len();
                receiver[i] = (receiver[i].as_u64().unwrap() ^ (1 << bit)).into();
            } else if field == 5 {
                let amount = json[pool]["value_sum"][0].as_u64().unwrap();
                json[pool]["value_sum"][0] = (amount ^ (1u64 << (byte % 48))).into();
            } else {
                let expiry = json["global"]["expiry_height"].as_u64().unwrap();
                json["global"]["expiry_height"] = (expiry ^ (1 << (byte % 24))).into();
            }
            let raw = serde_json::from_value::<pczt::v2::Pczt>(json).unwrap().serialize();
            request = SigningRequest::new(request.request_id, request.network, request.account_commitment, raw).unwrap();
        }
        if let Ok(changed) = validate_spend_v2(policy, &request, context.account_context(), SpendScopeV2::Single) {
            prop_assert_ne!(changed.review_hash(), &old_review);
            let manifest = LogicalSigningManifest::new(round.operation_id(), round.network(), round.account_commitment(),
                vec![LogicalManifestChild::new(0, request.request_id, request.request_digest)],
                vec![LogicalManifestRound::new(0, 0, 1)], vec![]).unwrap();
            let new_round = SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, request)]).unwrap();
            let prepared = prepare_round_zero(&context, policy, new_round.clone(), limits()).unwrap();
            // Same public entropy-zero BIP39 fixture as the frozen corpus. Never log seed/words.
            let public_seed = bip39::Mnemonic::from_entropy(&[0; 32]).unwrap().to_seed_normalized("");
            let signed = sign_spend_v2(changed.authorize_for_test(), &public_seed).unwrap();
            let response = SigningRoundResponse::new(&new_round,
                ReviewHash::new(*prepared.review().binding().as_bytes()),
                AcceptedPrefixDigest::new(prepared.projected_prefix_digest()),
                vec![SigningRoundResponseItem::new(signed.signatures.clone())]).unwrap().encode().unwrap();
            prop_assert!(prepared.verify_response(&response).is_ok());
            let original = prepare_round_zero(&context, policy, round, limits()).unwrap();
            prop_assert!(original.verify_response(&response).is_err());
        }
    }
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 512, ..ProptestConfig::default() })]
    #[test]
    fn self_consistent_metadata_changes_reach_core_admission_and_bind_a_new_review(
        mainnet in any::<bool>(), field in 0u8..5, byte in 0usize..32, bit in 0u8..8,
    ) {
        let path = case(mainnet, "base-ordinary-ironwood");
        let context = context(&path);
        let policy = SpendPolicyV2::provisional(context.account_export().network);
        let original = read_round(&path, 0);
        let baseline = prepare_round_zero(&context, policy, original.clone(), limits()).unwrap();
        let mut operation = *original.operation_id().as_bytes();
        let mut account = original.account_commitment();
        let mut network = original.network();
        let mut id = original.children()[0].request().request_id;
        match field {
            0 => operation[byte] ^= 1 << bit,
            1 => network = if mainnet { NetworkId::Testnet } else { NetworkId::Mainnet },
            2 => account.0[byte] ^= 1 << bit,
            3 => id.0[byte] ^= 1 << bit,
            _ => {},
        }
        let child = SigningRequest::new(id, network, account, original.children()[0].request().pczt().to_vec()).unwrap();
        // Recompute all derived digests, so stale outer metadata cannot make
        // this test pass before the public core entry point is reached.
        let manifest = LogicalSigningManifest::new(
            vault_protocol::logical_manifest::LogicalOperationId::new(operation), network, account,
            vec![LogicalManifestChild::new(0, child.request_id, child.request_digest)],
            vec![LogicalManifestRound::new(0,0,1)], vec![],
        ).unwrap();
        let request = if field == 4 {
            SigningRoundRequest::later(manifest.operation_id(), network, account, manifest.digest(),
                1, AcceptedPrefixDigest::new([1;32]), vec![SigningRoundRequestChild::new(0,child)]).unwrap()
        } else {
            SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0,child)]).unwrap()
        };
        let decoded = SigningRoundRequest::decode(&request.encode().unwrap()).unwrap();
        let prepared = prepare_round_zero(&context, policy, decoded, limits());
        if matches!(field, 1 | 2 | 4) {
            prop_assert!(prepared.is_err());
        } else {
            let prepared = prepared.unwrap();
            prop_assert_ne!(prepared.review().binding(), baseline.review().binding());
            let baseline_response = current_response(&path, &original, &baseline, 0);
            prop_assert!(prepared.verify_response(&baseline_response).is_err());
        }
    }
}
