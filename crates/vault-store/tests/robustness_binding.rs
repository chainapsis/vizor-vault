#![cfg(feature = "test-authorization")]
//! Existing public signing-round corpus; no real wallet or native custody.
#[path = "../../test-support/current_account.rs"]
mod current_account;
#[path = "../../test-support/domain_capture.rs"]
mod domain_capture;
use proptest::prelude::*;
use std::path::{Path, PathBuf};
use vault_core::{
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, prepare_request},
    spend::{SpendPolicy, SpendScope},
};
use vault_protocol::{
    Message, NetworkId, RequestId, ReviewHash, SigningRequest, UrMessageType,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse},
};

#[path = "../../vault-protocol/tests/support/retained_response_facts.rs"]
mod retained_response_facts;
#[path = "../../vault-protocol/tests/support/retained_round_facts.rs"]
mod retained_round_facts;

fn case(network: bool, shape: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/signing-round-v1")
        .join(if network { "mainnet" } else { "testnet" })
        .join(shape)
}
fn context(path: &Path) -> SigningAccountContext {
    let Message::AccountExport(export) = Message::decode_for_ur_type(
        UrMessageType::Account.as_str(),
        &current_account::encoded(&std::fs::read(path.join("account-export.cbor")).unwrap()),
    )
    .unwrap() else {
        unreachable!()
    };
    SigningAccountContext::from_account_export(&export).unwrap()
}
fn read_round(path: &Path, index: usize) -> SigningRoundRequest {
    let body = std::fs::read(path.join(format!("rounds/{index:03}-request.cbor"))).unwrap();
    assert!(SigningRoundRequest::decode(&body).is_err());
    let mut id = [0x81; 32];
    id[0] = index as u8;
    let frozen = retained_round_facts::request(&body, id);
    assert_eq!(
        frozen.account_commitment(),
        context(path).account_export().account_commitment
    );
    frozen
}
fn current_response(
    path: &Path,
    request: &SigningRoundRequest,
    prepared: &vault_core::signing_round_verification::PreparedCustodyFreeRound,
    index: usize,
) -> Vec<u8> {
    let bytes = std::fs::read(path.join(format!("rounds/{index:03}-response.cbor"))).unwrap();
    let facts = retained_response_facts::structural_response(&bytes, request);
    assert!(facts.sapling_proof_keys().is_empty());
    let response = SigningRoundResponse::new(
        request,
        ReviewHash::new(*prepared.review().binding().as_bytes()),
        facts.children().to_vec(),
    )
    .unwrap();
    let bytes = response.encode().unwrap();
    response
        .verify_binding(
            request,
            ReviewHash::new(*prepared.review().binding().as_bytes()),
        )
        .unwrap();
    bytes
}
fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(64, 4096, 96, 8 * 1024 * 1024, 64).unwrap()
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
    fn encoded_request_field_changes_are_rejected_or_bind_the_new_request(
        mainnet in any::<bool>(), field in prop::sample::select(vec![2u8,3,4]),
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
                    else { let mut v = f.bytes().unwrap().to_vec(); let i = byte % v.len(); v[i] ^= 1 << bit; bytes(&v) };
            }
        }
        let mutated = replace_field(&body, field, &replacement);
        let decoded=SigningRoundRequest::decode(&mutated);
        if field==2 {
            let changed=decoded.unwrap();
            let context=context(&path); let policy=SpendPolicy::provisional(original.network());
            let baseline=prepare_request(&context,policy,original,limits()).unwrap();
            let prepared=prepare_request(&context,policy,changed,limits()).unwrap();
            prop_assert_ne!(prepared.review().binding(),baseline.review().binding());
        } else { prop_assert!(decoded.is_err()); }
    }

    #[test]
    fn removed_authority_fields_are_refused_even_with_self_consistent_current_members(
        mainnet in any::<bool>(), field in prop::sample::select(vec![5u8,6,7,8,10]),
        byte in any::<u8>(), null in any::<bool>(),
    ) {
        let path=case(mainnet,"base-independent-two-round");
        let request=read_round(&path,1);
        let body=request.encode().unwrap();
        let mut d=minicbor::Decoder::new(&body); let count=d.map().unwrap().unwrap();
        let mut fields=Vec::new();
        for _ in 0..count {
            let start=d.position();let key=d.u8().unwrap();d.skip().unwrap();
            fields.push((key,body[start..d.position()].to_vec()));
        }
        let mut e=minicbor::Encoder::new(Vec::new());e.u8(field).unwrap();
        if null { e.null().unwrap(); } else { e.bytes(&[byte;32]).unwrap(); }
        fields.push((field,e.into_writer()));fields.sort_by_key(|(key,_)|*key);
        let mut e=minicbor::Encoder::new(Vec::new()); e.map(count+1).unwrap();
        let mut changed=e.into_writer();for (_,value) in fields { changed.extend(value); }
        prop_assert!(SigningRoundRequest::decode(&changed).is_err());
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
        let policy = SpendPolicy::provisional(context.account_export().network);
        let round = read_round(&path, 0);
        let original = round.children()[0].request().clone();
        let validated = context.validate_member(policy,&original,SpendScope::Single).unwrap();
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
        if let Ok(changed) = context.validate_member(policy,&request,SpendScope::Single) {
            prop_assert_ne!(changed.review_hash(), &old_review);
            let new_round=SigningRoundRequest::new(round.operation_id(),round.network(),round.account_commitment(),
                vec![SigningRoundRequestChild::new(0,request)]).unwrap();
            let prepared = prepare_request(&context, policy, new_round.clone(), limits()).unwrap();
            // Exercise the production native round owner with the public entropy-zero fixture.
            let mut words=[0u16;24]; words[23]=102;
            let material=vault_store::native_vault::VaultDraft::restore_for_network(&words,context.account_export().network).unwrap().complete_restore().unwrap();
            let identity=material.process_viewing_identity().unwrap();
            let native=identity.prepare_signing_request(policy,new_round.clone(),limits()).unwrap();
            let observed=native.review().binding();
            let operation=native.approve(observed).unwrap(); let lease=*operation.lease_bytes();
            let completed=material.finish_signing_round(operation,&lease).unwrap();
            let response=completed.canonical_response();
            prop_assert!(prepared.verify_response(response).is_ok());
            let original = prepare_request(&context, policy, round, limits()).unwrap();
            prop_assert!(original.verify_response(response).is_err());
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
        let policy = SpendPolicy::provisional(context.account_export().network);
        let original = read_round(&path, 0);
        let baseline = prepare_request(&context, policy, original.clone(), limits()).unwrap();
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
        let mut pczt=original.children()[0].request().pczt().to_vec();
        if field==4 { pczt[0]^=1; }
        let child=SigningRequest::new(id,network,account,pczt).unwrap();
        // Recompute all derived digests, so stale outer metadata cannot make
        // this test pass before the public core entry point is reached.
        let request=SigningRoundRequest::new(LogicalOperationId::new(operation),network,account,
            vec![SigningRoundRequestChild::new(0,child)]).unwrap();
        let decoded = SigningRoundRequest::decode(&request.encode().unwrap()).unwrap();
        let prepared = prepare_request(&context, policy, decoded, limits());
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
