//! Genuine public producer coverage of a 96-signature round with both Sapling scopes.
use orchard::keys::{FullViewingKey, Scope, SpendingKey};
use pczt::{
    Pczt,
    roles::{creator::Creator, io_finalizer::IoFinalizer, updater::Updater},
};
use rand::{SeedableRng, rngs::StdRng};
use transparent::{
    address::TransparentAddress,
    bundle::{OutPoint, TxOut},
    keys::{NonHardenedChildIndex, TransparentKeyScope},
};
use vizor_vault_core::{
    signing_account::SigningAccountContext, signing_round_verification::SigningRoundLimits,
    signing_round_verification::prepare_request, spend::SpendPolicy,
};
use vizor_vault_protocol::{
    NetworkId, RequestId, SaplingProofKeyScope, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vizor_vault_store::native_vault::VaultDraft;
use vizor_vault_test_host::{
    fixture::{SYNTHETIC_VAULT_SEED, signer_view_bytes, synthetic_nu6_3_target_height},
    sapling_signing_measurement::{Destination, build_public},
};
use zcash_client_backend::fees::StandardFeeRule;
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_primitives::transaction::builder::{BuildConfig, Builder, BundlePadding};
use zcash_protocol::{
    consensus::{Network, NetworkConstants, Parameters},
    memo::MemoBytes,
    value::Zatoshis,
};

fn transparent_child(ufvk: &str, tag: u8) -> Pczt {
    let params = Network::TestNetwork;
    let full = UnifiedFullViewingKey::decode(&params, ufvk).unwrap();
    let public = full
        .p2pkh()
        .unwrap()
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
        .unwrap();
    let address = TransparentAddress::from_pubkey(&public);
    let fvk = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(
            &SYNTHETIC_VAULT_SEED,
            params.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .unwrap(),
    );
    let mut builder = Builder::new(
        params,
        synthetic_nu6_3_target_height(NetworkId::Testnet)
            .unwrap()
            .into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: None,
            ironwood_anchor: Some(orchard::Anchor::empty_tree()),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    for index in 0..47u32 {
        let mut txid = [tag; 32];
        txid[..4].copy_from_slice(&index.to_le_bytes());
        builder
            .add_transparent_p2pkh_input(
                public,
                OutPoint::new(txid, 0),
                TxOut::new(Zatoshis::const_from_u64(100_000), address.script().into()),
            )
            .unwrap();
    }
    for i in 0..2u32 {
        builder
            .add_ironwood_output::<StandardFeeRule>(
                None,
                fvk.address_at(i, Scope::Internal),
                Zatoshis::from_u64(if i == 0 { 4_700_000 - 245_000 } else { 0 }).unwrap(),
                MemoBytes::empty(),
            )
            .unwrap();
    }
    let parts = builder
        .build_for_pczt(StdRng::from_seed([tag; 32]), &StandardFeeRule::Zip317)
        .unwrap()
        .pczt_parts;
    let created = Creator::build_from_parts(parts).unwrap();
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED)
        .unwrap()
        .to_bytes();
    let path = vec![
        44 | 0x8000_0000,
        params.network_type().coin_type() | 0x8000_0000,
        0x8000_0000,
        0,
        0,
    ];
    let updated = Updater::new(created)
        .update_transparent_with(|mut bundle| {
            for index in 0..47 {
                let derivation =
                    transparent::pczt::Bip32Derivation::parse(fingerprint, path.clone()).unwrap();
                bundle.update_input_with(index, |mut input| {
                    input.set_bip32_derivation(public.serialize(), derivation);
                    Ok(())
                })?;
            }
            Ok(())
        })
        .unwrap()
        .finish();
    IoFinalizer::new(updated).finalize_io().unwrap()
}

#[test]
fn actual_96_signature_round_projects_both_sapling_scopes_before_approval() {
    let network = NetworkId::Testnet;
    let mut words = [0; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, network)
        .unwrap()
        .complete_restore()
        .unwrap();
    let export = material.account_export().unwrap();
    let identity = material.process_viewing_identity().unwrap();
    let account = SigningAccountContext::from_account_export(&export).unwrap();
    let originals = [
        build_public(network, 2, Destination::Ironwood).unwrap(),
        transparent_child(&export.canonical_ufvk, 0x51),
        transparent_child(&export.canonical_ufvk, 0x52),
    ];
    let children: Vec<_> = originals
        .into_iter()
        .enumerate()
        .map(|(i, pczt)| {
            SigningRequest::new(
                RequestId::new([i as u8 + 1; 32]),
                network,
                export.account_commitment,
                signer_view_bytes(&pczt.serialize().unwrap()).unwrap(),
            )
            .unwrap()
        })
        .collect();
    let compact_bytes: usize = children.iter().map(|c| c.pczt().len()).sum();
    assert!(
        compact_bytes <= vizor_vault_protocol::MAX_SIGNING_TOTAL_PCZT_BYTES,
        "actual combined Compact bytes {compact_bytes}"
    );

    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x61; 32]),
        network,
        export.account_commitment,
        children
            .into_iter()
            .enumerate()
            .map(|(i, c)| SigningRoundRequestChild::new(i as u32, c))
            .collect(),
    )
    .unwrap();
    assert_eq!(
        SigningRoundRequest::decode(&request.encode().unwrap()).unwrap(),
        request
    );
    use vizor_vault_protocol::signing_limits as policy;
    let limits = SigningRoundLimits::for_signing_request().unwrap();
    let prepared = identity
        .prepare_signing_request(SpendPolicy::provisional(network), request.clone(), limits)
        .unwrap();
    assert_eq!(prepared.review().fee_zat(), 510_000);
    assert_eq!(prepared.review().total_leaving_zat(), 510_000);
    let projection = prepared
        .response_projection(policy::RESPONSE_FRAGMENT_BYTES)
        .unwrap();
    let binding = prepared.review().binding();
    let operation = prepared.approve(binding).unwrap();
    let lease = *operation.lease_bytes();
    let completed = material.finish_signing_round(operation, &lease).unwrap();
    let response = completed.response();
    assert_eq!(
        response
            .children()
            .iter()
            .map(|c| c.signatures().len())
            .collect::<Vec<_>>(),
        [2, 47, 47]
    );
    assert_eq!(
        response
            .sapling_proof_keys()
            .iter()
            .map(|k| k.scope())
            .collect::<Vec<_>>(),
        [
            SaplingProofKeyScope::External,
            SaplingProofKeyScope::Internal
        ]
    );
    assert_eq!(
        projection.canonical_bytes(),
        completed.canonical_response().len()
    );
    let encoder = vizor_vault_protocol::QrFrameEncoder::for_signing_round_response(
        response,
        policy::RESPONSE_FRAGMENT_BYTES,
    )
    .unwrap();
    assert_eq!(projection.fragment_count(), encoder.fragment_count());
    assert!(encoder.fragment_count() <= policy::ORDINARY_RESPONSE.frames);
    let coarse = encoder.with_packing(1).unwrap();
    assert_eq!(coarse.fragment_count(), projection.fragment_count() * 2);
    assert!(coarse.fragment_count() <= vizor_vault_protocol::MAX_FRAGMENT_COUNT as usize);
    let verified = prepare_request(&account, SpendPolicy::provisional(network), request, limits)
        .unwrap()
        .verify_response(completed.canonical_response())
        .unwrap();
    assert_eq!(verified.response(), response);
    eprintln!(
        "public boundary compact_bytes={compact_bytes} response_bytes={}",
        completed.canonical_response().len()
    );
}
