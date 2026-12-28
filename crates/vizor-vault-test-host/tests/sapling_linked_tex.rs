//! Executed custody-free graph checks for a public synthetic Sapling-funded
//! parent and a transparent-only TEX child. This constructs a core test pair;
//! it does not claim the online wallet's Sapling TEX producer is implemented.

use pczt::Pczt;
use serde_json::json;
use vizor_vault_core::{
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError, prepare_request},
    spend::{SpendPolicy, SpendScope},
};
use vizor_vault_protocol::{
    NetworkId, PoolId, RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vizor_vault_store::native_vault::VaultDraft;
use vizor_vault_test_host::{
    fixture::signer_view_bytes,
    sapling_tex_fixture::{bytes, pair_on, restore_derivations, wire},
};

fn context() -> SigningAccountContext {
    let mut words = [0; 24];
    words[23] = 102;
    let export = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .unwrap()
        .complete_restore()
        .unwrap()
        .account_export()
        .unwrap();
    SigningAccountContext::from_account_export(&export).unwrap()
}

fn requests(parent: Vec<u8>, child: Vec<u8>) -> [SigningRequest; 2] {
    let account = context();
    [parent, child].map(|original| {
        let ordinal = u8::from(
            Pczt::parse(&original)
                .unwrap()
                .sapling()
                .spends()
                .is_empty(),
        );
        SigningRequest::new(
            RequestId::new([0x81 + ordinal; 32]),
            NetworkId::Testnet,
            account.account_export().account_commitment,
            signer_view_bytes(&original).unwrap(),
        )
        .unwrap()
    })
}

fn pair() -> (Vec<u8>, Vec<u8>, String) {
    pair_on(NetworkId::Testnet)
}

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(2, 256, 64, 128 * 1024, 2).unwrap()
}

fn round(members: [SigningRequest; 2]) -> SigningRoundRequest {
    SigningRoundRequest::new(
        LogicalOperationId::new([0x83; 32]),
        NetworkId::Testnet,
        members[0].account_commitment,
        members
            .into_iter()
            .enumerate()
            .map(|(index, member)| SigningRoundRequestChild::new(index as u32, member))
            .collect(),
    )
    .unwrap()
}

#[test]
fn sapling_parent_to_owned_ephemeral_then_tex_is_a_verified_graph() {
    let (parent, child, _) = pair();
    assert_eq!(Pczt::parse(&parent).unwrap().sapling().spends().len(), 2);
    assert!(Pczt::parse(&child).unwrap().sapling().spends().is_empty());
    let members = requests(parent, child);
    let prepared = prepare_request(
        &context(),
        SpendPolicy::provisional(NetworkId::Testnet),
        round(members),
        limits(),
    )
    .expect("Sapling may fund a verified ordinary transparent parent of a TEX child");
    assert_eq!(prepared.review().verified_intermediates().len(), 1);
    assert_eq!(prepared.member_reviews().count(), 2);
}

#[test]
fn sapling_linked_tex_rejects_wrong_edge_even_when_members_are_individually_valid() {
    let (parent, child, _) = pair();
    let policy = SpendPolicy::provisional(NetworkId::Testnet);
    let linked = prepare_request(
        &context(),
        policy,
        round(requests(parent.clone(), child.clone())),
        limits(),
    )
    .unwrap();
    let [edge] = linked.review().verified_intermediates() else {
        panic!("expected one verified parent output");
    };
    assert_eq!(edge.pool(), PoolId::Transparent);
    assert_eq!(edge.parent_ordinal(), 0);
    assert_eq!(edge.action_index(), 0);
    assert!(edge.value_zat() > 0);
    for field in ["prevout_txid", "prevout_index", "value"] {
        let mut mutated = wire(Pczt::parse(&child).unwrap());
        let input = &mut mutated["transparent"]["inputs"][0];
        match field {
            "prevout_txid" => input[field] = json!(vec![0x84u8; 32]),
            "prevout_index" => input[field] = json!(1),
            "value" => {
                input[field] = json!(input[field].as_u64().unwrap() + 1);
                let output = &mut mutated["transparent"]["outputs"][0];
                output["value"] = json!(output["value"].as_u64().unwrap() + 1);
            }
            _ => unreachable!(),
        }
        let members = requests(parent.clone(), restore_derivations(bytes(mutated), &child));
        for member in &members {
            context()
                .validate_member(
                    SpendPolicy::provisional(NetworkId::Testnet),
                    member,
                    SpendScope::Single,
                )
                .expect("negative must reach graph verification, not fail member admission");
        }
        let result = prepare_request(&context(), policy, round(members), limits());
        if field == "value" {
            // An exact outpoint with inconsistent facts is an invalid dependency.
            assert!(matches!(result, Err(SigningRoundPrepareError::Graph)));
        } else {
            // Independent requests carry no claimed edge. The parent
            // has its own ownership derivation even without consumption.
            let independent = result.expect("two independently valid members");
            assert_eq!(independent.member_reviews().count(), 2);
            assert!(independent.review().verified_intermediates().is_empty());
            assert_ne!(independent.review().binding(), linked.review().binding());
            assert_eq!(independent.review().pools(), linked.review().pools());
            let transparent = independent
                .review()
                .pools()
                .iter()
                .find(|p| p.pool() == PoolId::Transparent)
                .unwrap();
            assert_eq!(transparent.owned_output_zat(), edge.value_zat());
            assert_eq!(independent.review().fee_zat(), linked.review().fee_zat());
            assert_eq!(
                independent.review().total_leaving_zat(),
                linked.review().total_leaving_zat(),
                "unmatched {field}"
            );
        }
    }
}

#[test]
fn direct_sapling_to_tex_remains_refused() {
    let (parent, child, tex_address) = pair();
    let mut direct = wire(Pczt::parse(&parent).unwrap());
    let child = wire(Pczt::parse(&child).unwrap());
    let output = &mut direct["transparent"]["outputs"][0];
    output["script_pubkey"] = child["transparent"]["outputs"][0]["script_pubkey"].clone();
    output["user_address"] = json!(tex_address);
    output["bip32_derivation"] = json!({});
    let members = requests(bytes(direct), bytes(child));
    assert!(
        context()
            .validate_member(
                SpendPolicy::provisional(NetworkId::Testnet),
                &members[0],
                SpendScope::Single,
            )
            .is_err()
    );
}
