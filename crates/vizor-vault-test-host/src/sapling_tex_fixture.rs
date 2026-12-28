//! A public synthetic Sapling-funded parent and its transparent-only TEX child.
//! This constructs a core test pair; it does not claim the online wallet's
//! Sapling TEX producer is implemented.

use pczt::{
    Pczt,
    roles::{redactor::Redactor, updater::Updater, verifier::Verifier},
};
use serde_json::{Value, json};
use vizor_vault_protocol::NetworkId;

use crate::{
    fixture::{SYNTHETIC_VAULT_SEED, effect_hash},
    round_tex_fixture::build_owned_round_tex_fixture_for_seed_and_network,
    sapling_signing_measurement::{Destination, build_public},
};

pub fn wire(pczt: Pczt) -> Value {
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

pub fn bytes(wire: Value) -> Vec<u8> {
    serde_json::from_value::<pczt::v2::Pczt>(wire)
        .unwrap()
        .serialize()
}

pub fn restore_derivations(target: Vec<u8>, source: &[u8]) -> Vec<u8> {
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

/// The signer PCZTs of a Sapling-funded parent that pays the account's ephemeral
/// address and its transparent-only child that pays a TEX address, with that
/// address.
pub fn pair_on(network: NetworkId) -> (Vec<u8>, Vec<u8>, String) {
    let linked =
        build_owned_round_tex_fixture_for_seed_and_network(&SYNTHETIC_VAULT_SEED, network).unwrap();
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
    let mut parent = wire(build_public(network, 2, Destination::OwnedTransparent).unwrap());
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
