#[path = "../../test-support/current_account.rs"]
mod current_account;
use std::{fs, path::Path};

use orchard::primitives::redpallas::{Signature, SpendAuth, VerificationKey};
use serde_json::Value;
use sha2::{Digest, Sha256};
use vizor_vault_core::{
    governance::GovernanceContext, governance::PaddingOpening, governance::RealNoteOpening,
    governance::context_key, signing_account::SigningAccountContext,
    signing_round_verification as rounds, signing_round_verification::SigningPurpose,
    signing_round_verification::SigningRoundLimits, spend::SpendPolicy,
};
use vizor_vault_protocol::{Message, MessageKind, NetworkId};
use vizor_vault_store::{
    native_operation::SigningRoundFinishError, native_vault::VaultDraft,
    native_vault::VaultMaterial, native_vault::VaultSigningRoundFinishError,
    native_vault::VerifiedVaultCustody,
};

#[path = "../../test-support/governance/governance_fixture.rs"]
mod fixtures;
#[path = "../../test-support/governance/governance_recoverable_fixture.rs"]
mod recoverable;
#[path = "../../test-support/governance/governance.rs"]
mod support;

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 64).unwrap()
}

/// Restores the canonical Mainnet record and derives `network` from it, as the app does.
fn restored_material(words: &[u16], network: NetworkId) -> VaultMaterial {
    let payload = VaultDraft::restore(words)
        .unwrap()
        .complete_restore()
        .unwrap()
        .protected_payload()
        .unwrap();
    VerifiedVaultCustody::from_protected_payload(payload.as_slice())
        .unwrap()
        .derive_network_material(network)
}

fn restore(f: &fixtures::Fixture) -> VaultMaterial {
    let mut words = [0; 24];
    words[23] = 102; // The public zero-entropy vector ends with "art".
    restored_material(&words, fixtures::account(f).account_export().network)
}

#[test]
fn recoverable_source_inventory_and_pairing_are_exact_and_distinct_from_raw_seed_vectors() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/governance-bip39-v1");
    let index_bytes = fs::read(root.join("SOURCE_INDEX.json")).unwrap();
    let index: Value = serde_json::from_slice(&index_bytes).unwrap();
    assert_eq!(index["file_count"], 40);
    assert_eq!(index["indexed_artifact_count"], 32);
    assert_eq!(index["bundle_count"], 12);
    assert_eq!(index["padding_opening_count"], 16);
    let files = index["files"].as_object().unwrap();
    assert_eq!(files.len(), 40);
    for (relative, metadata) in files {
        let bytes = fs::read(root.join(relative)).unwrap();
        assert_eq!(
            bytes.len() as u64,
            metadata["bytes"].as_u64().unwrap(),
            "{relative}"
        );
        assert_eq!(
            format!("{:x}", Sha256::digest(bytes)),
            metadata["sha256"].as_str().unwrap(),
            "{relative}"
        );
    }
    let scenarios = index["scenarios"].as_array().unwrap();
    assert_eq!(scenarios.len(), 8);
    let mut bundle_count = 0usize;
    for scenario in scenarios {
        let label = scenario["scenario"].as_str().unwrap();
        assert_eq!(
            scenario["manifest"],
            files[&format!("{label}/manifest.json")],
            "{label} manifest descriptor"
        );
        assert_eq!(
            scenario["account_export"],
            files[&format!("{label}/account-export.pb")],
            "{label} account_export descriptor"
        );
        let bundles = scenario["bundles"].as_array().unwrap();
        bundle_count += bundles.len();
        for bundle in bundles {
            for field in ["governance_pczt", "reference_signature"] {
                let desc = &bundle[field];
                let rel = desc["path"].as_str().unwrap();
                let expected = &files[&format!("{label}/{rel}")];
                assert_eq!(desc["bytes"], expected["bytes"], "{label}/{rel} bytes");
                assert_eq!(desc["sha256"], expected["sha256"], "{label}/{rel} sha256");
            }
        }
    }
    assert_eq!(bundle_count, 12);
    for (f, old) in recoverable::FIXTURES.iter().zip(&fixtures::FIXTURES) {
        let material = restore(f);
        let export = material.account_export().unwrap();
        let current = current_account::encoded(f.pairing);
        let Message::AccountExport(captured) =
            Message::decode_for_kind(MessageKind::Account, &current).unwrap()
        else {
            panic!("current recoverable account export")
        };
        assert_eq!(Message::AccountExport(captured).encode().unwrap(), current);
        let current_expected = fixtures::account(f).account_export().clone();
        assert_eq!(export, current_expected);
        assert!(export.shielded_pq_keys.is_some());
        SigningAccountContext::from_account_export(&export).unwrap();
        let extended = Message::AccountExport(export).encode_zeroizing().unwrap();
        assert_eq!(extended.len(), current.len() + 144);
        assert_eq!(&extended[..current.len()], current);
        assert_ne!(f.pairing, old.pairing);
    }
}

#[test]
fn restored_fresh_material_signs_every_actual_producer_bundle_and_original_pczt() {
    let mut signatures = 0;
    for f in &recoverable::FIXTURES {
        let material = restore(f);
        let payload = material.protected_payload().unwrap();
        let identity = material.process_viewing_identity().unwrap();
        drop(material);
        let request = recoverable::request(f);
        let policy = SpendPolicy::provisional(request.network());
        let prepared = identity
            .prepare_signing_request(policy, request.clone(), limits())
            .unwrap();
        assert_eq!(
            prepared.review().purpose(),
            SigningPurpose::VotingDelegation
        );
        assert_eq!(prepared.review().fee_zat(), 0);
        assert_eq!(prepared.review().total_leaving_zat(), 0);
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        let fresh = VaultMaterial::from_protected_payload_for_network(
            payload.as_slice(),
            request.network(),
        )
        .unwrap();
        let completed = fresh
            .finish_signing_round_authorized(operation, &lease, &identity)
            .unwrap();
        let verified =
            rounds::prepare_request(identity.signing_account(), policy, request, limits()).unwrap();
        verified
            .verify_response(completed.canonical_response())
            .unwrap();
        let manifest: Value = serde_json::from_str(f.manifest).unwrap();
        for (index, child) in completed.response().children().iter().enumerate() {
            assert_eq!(child.signatures().len(), 1);
            let mut original =
                pczt::roles::signer::Signer::new(pczt::Pczt::parse(f.pczts[index]).unwrap())
                    .unwrap();
            original
                .apply_orchard_spend_auth_signature(
                    &pczt::roles::signer::SpendAuthSignature::from_parts(
                        orchard::ValuePool::Ironwood,
                        0,
                        child.signatures()[0].compact().unwrap(),
                    ),
                )
                .unwrap();
            let reference =
                Signature::<SpendAuth>::from(<[u8; 64]>::try_from(f.signatures[index]).unwrap());
            VerificationKey::<SpendAuth>::try_from(support::bytes::<32>(
                &manifest["bundles"][index]["rk_hex"],
            ))
            .unwrap()
            .verify(
                &support::bytes::<32>(&manifest["bundles"][index]["pczt_sighash_hex"]),
                &reference,
            )
            .unwrap();
            signatures += 1;
        }
    }
    assert_eq!(signatures, 12);
}

#[test]
fn restored_voting_rejects_another_custody_identity_or_lease_without_a_response() {
    for f in &recoverable::FIXTURES {
        let material = restore(f);
        let identity = material.process_viewing_identity().unwrap();
        drop(material);
        let request = recoverable::request(f);
        let policy = SpendPolicy::provisional(request.network());
        for wrong_material in [false, true] {
            let prepared = identity
                .prepare_signing_request(policy, request.clone(), limits())
                .unwrap();
            let binding = prepared.review().binding();
            let operation = prepared.approve(binding).unwrap();
            let mut lease = *operation.lease_bytes();
            let result = if wrong_material {
                let words: Vec<_> = bip39::Mnemonic::from_entropy(&[1; 32])
                    .unwrap()
                    .word_indices()
                    .map(|index| index as u16)
                    .collect();
                let other = restored_material(&words, request.network());
                other.finish_signing_round_authorized(operation, &lease, &identity)
            } else {
                lease[0] ^= 1;
                restore(f).finish_signing_round_authorized(operation, &lease, &identity)
            };
            assert!(matches!(
                (wrong_material, result),
                (
                    false,
                    Err(VaultSigningRoundFinishError::Round(
                        SigningRoundFinishError::LeaseMismatch
                    ))
                ) | (
                    true,
                    Err(VaultSigningRoundFinishError::Round(
                        SigningRoundFinishError::IdentityMismatch
                    ))
                )
            ));
        }
    }
}
