//! Executed custody-free graph checks for a public synthetic Sapling-funded
//! parent and a transparent-only TEX child. This constructs a core test pair;
//! it does not claim the online wallet's Sapling TEX producer is implemented.

use pczt::{
    Pczt,
    roles::{redactor::Redactor, updater::Updater, verifier::Verifier},
};
use serde_json::{Value, json};
use vault_core::{
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError, prepare_request},
    spend::{SpendPolicy, SpendScope},
};
use vault_protocol::{
    NetworkId, PoolId, RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vault_store::native_vault::VaultDraft;
use vault_test_host::{
    fixture::{SYNTHETIC_VAULT_SEED, effect_hash, signer_view_bytes},
    round_tex_fixture::build_owned_round_tex_fixture_for_seed_and_network,
    sapling_signing_measurement::{Destination, build_public},
};

fn wire(pczt: Pczt) -> Value {
    // JSON cannot represent the upstream array-keyed derivation maps. Preserve
    // them separately through public verifier/updater APIs when building a
    // changed transparent transaction below.
    let pczt = Redactor::new(pczt)
        .redact_transparent_with(|mut bundle| {
            bundle.redact_inputs(|mut input| input.clear_bip32_derivation());
            bundle.redact_outputs(|mut output| output.clear_bip32_derivation());
        })
        .finish();
    serde_json::to_value(pczt::v2::Pczt::try_from(pczt).unwrap()).unwrap()
}

fn bytes(wire: Value) -> Vec<u8> {
    serde_json::from_value::<pczt::v2::Pczt>(wire)
        .unwrap()
        .serialize()
}

fn restore_derivations(target: Vec<u8>, source: &[u8]) -> Vec<u8> {
    let mut target = Some(Pczt::parse(&target).unwrap());
    Verifier::new(Pczt::parse(source).unwrap())
        .with_transparent::<(), _>(|source| {
            target = Some(
                Updater::new(target.take().unwrap())
                    .update_transparent_with(|mut update| {
                        for (index, input) in source.inputs().iter().enumerate() {
                            update.update_input_with(index, |mut target| {
                                for (pubkey, derivation) in input.bip32_derivation() {
                                    target.set_bip32_derivation(
                                        *pubkey,
                                        transparent::pczt::Bip32Derivation::parse(
                                            *derivation.seed_fingerprint(),
                                            derivation
                                                .derivation_path()
                                                .iter()
                                                .copied()
                                                .map(u32::from)
                                                .collect(),
                                        )
                                        .unwrap(),
                                    );
                                }
                                Ok(())
                            })?;
                        }
                        for (index, output) in source.outputs().iter().enumerate() {
                            update.update_output_with(index, |mut target| {
                                for (pubkey, derivation) in output.bip32_derivation() {
                                    target.set_bip32_derivation(
                                        *pubkey,
                                        transparent::pczt::Bip32Derivation::parse(
                                            *derivation.seed_fingerprint(),
                                            derivation
                                                .derivation_path()
                                                .iter()
                                                .copied()
                                                .map(u32::from)
                                                .collect(),
                                        )
                                        .unwrap(),
                                    );
                                }
                                Ok(())
                            })?;
                        }
                        Ok(())
                    })
                    .unwrap()
                    .finish(),
            );
            Ok(())
        })
        .unwrap();
    target.unwrap().serialize().unwrap()
}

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
    let linked = build_owned_round_tex_fixture_for_seed_and_network(
        &SYNTHETIC_VAULT_SEED,
        NetworkId::Testnet,
    )
    .unwrap();
    let sdk_parent = wire(Pczt::parse(&linked.funding_pczt).unwrap());
    assert_eq!(
        sdk_parent["transparent"]["outputs"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(linked.ephemeral_output_index, 0);
    let mut child = wire(Pczt::parse(&linked.payment_pczt).unwrap());
    let mut parent =
        wire(build_public(NetworkId::Testnet, 2, Destination::OwnedTransparent).unwrap());
    let value = parent["transparent"]["outputs"][0]["value"]
        .as_u64()
        .unwrap();
    // Keep the real Sapling note/commitment/ciphertext/value balance. Only the
    // transparent destination and its public ownership annotation are replaced
    // by the same selected account's SDK-produced ephemeral destination.
    parent["transparent"]["outputs"][0] =
        sdk_parent["transparent"]["outputs"][linked.ephemeral_output_index as usize].clone();
    parent["transparent"]["outputs"][0]["value"] = json!(value);
    let parent = restore_derivations(bytes(parent), &linked.funding_pczt);
    let parent_txid = effect_hash(&parent).unwrap();
    let input = &mut child["transparent"]["inputs"][linked.payment_input_index as usize];
    input["prevout_txid"] = json!(parent_txid);
    input["prevout_index"] = json!(0);
    input["value"] = json!(value);
    assert_eq!(child["transparent"]["outputs"].as_array().unwrap().len(), 1);
    child["transparent"]["outputs"][0]["value"] = json!(value - 10_000);
    let tex_address = child["transparent"]["outputs"][0]["user_address"]
        .as_str()
        .unwrap()
        .to_owned();
    (
        parent,
        restore_derivations(bytes(child), &linked.payment_pczt),
        tex_address,
    )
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
