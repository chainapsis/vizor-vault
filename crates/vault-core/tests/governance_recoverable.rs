#![cfg(feature = "native-vault")]

use std::{fs, path::Path};

use orchard::primitives::redpallas::{Signature, SpendAuth, VerificationKey};
use serde_json::Value;
use sha2::{Digest, Sha256};
use vault_core::{
    governance::{CONTEXT_KEY, GovernanceContext, PaddingOpening, RealNoteOpening},
    native_operation::{NativeSigningRoundLimits, SigningRoundFinishError},
    native_vault::{VaultDraft, VaultMaterial, VaultSigningRoundFinishError},
    signing_round_verification::{self as rounds, SigningPurpose},
    spend_v2::SpendPolicyV2,
    transparent_operation::TransparentOperationContext,
};
use vault_protocol::Message;

#[path = "support/governance_fixture.rs"]
mod fixtures;
#[path = "support/governance_recoverable_fixture.rs"]
mod recoverable;
#[path = "support/governance.rs"]
mod support;

fn limits() -> NativeSigningRoundLimits {
    NativeSigningRoundLimits::new(64, 4096, 64, 256 * 1024, 256 * 1024, 64).unwrap()
}

fn restore(f: &fixtures::Fixture) -> VaultMaterial {
    let mut words = [0; 24];
    words[23] = 102; // The public zero-entropy vector ends with "art".
    VaultDraft::restore_for_network(
        &words,
        fixtures::paired(f).paired_account().base_account.network,
    )
    .unwrap()
    .complete_restore()
    .unwrap()
}

#[test]
fn recoverable_source_inventory_and_pairing_are_exact_and_distinct_from_raw_seed_vectors() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/governance-bip39-v1");
    let index_bytes = fs::read(root.join("SOURCE_INDEX.json")).unwrap();
    assert_eq!(
        format!("{:x}", Sha256::digest(&index_bytes)),
        "816947df798180deeeecfba1d959d5cc8fd77ce7756a126b38957c97d52d0560"
    );
    let index: Value = serde_json::from_slice(&index_bytes).unwrap();
    assert_eq!(index["file_count"], 52);
    assert_eq!(index["indexed_artifact_count"], 44);
    assert_eq!(index["bundle_count"], 12);
    assert_eq!(index["padding_opening_count"], 16);
    let files = index["files"].as_object().unwrap();
    assert_eq!(files.len(), 52);
    for (relative, metadata) in files {
        let bytes = fs::read(root.join(relative)).unwrap();
        assert_eq!(
            format!("{:x}", Sha256::digest(bytes)),
            metadata["sha256"].as_str().unwrap(),
            "{relative}"
        );
    }
    for (f, old) in recoverable::FIXTURES.iter().zip(&fixtures::FIXTURES) {
        let material = restore(f);
        let pairing = material
            .account_pairing_envelope(material.paired_account_export().unwrap())
            .unwrap();
        // Preserve the indexed historical corpus. The current export differs
        // only by the explicitly implemented feature announcement.
        let Message::AccountPairingEnvelopeV1(mut current_expected) =
            Message::decode(f.pairing).unwrap()
        else {
            panic!("frozen recoverable pairing")
        };
        assert_eq!(
            current_expected.base_account.capabilities.0,
            vault_protocol::AccountCapabilities::LEGACY_ORDINARY_MASK
                | vault_protocol::AccountCapabilities::SIGN_SHARED_SPEND_V2
        );
        current_expected.base_account.capabilities.0 |=
            vault_protocol::AccountCapabilities::SIGN_ONE_TIME_IVK_V1;
        assert_eq!(
            Message::AccountPairingEnvelopeV1(Box::new(pairing))
                .encode()
                .unwrap(),
            Message::AccountPairingEnvelopeV1(current_expected)
                .encode()
                .unwrap()
        );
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
        let policy = SpendPolicyV2::provisional(request.network());
        let prepared = identity
            .prepare_signing_round_zero(policy, request.clone(), limits())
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
        let completed = fresh.finish_signing_round(operation, &lease).unwrap();
        let verified =
            rounds::prepare_round_zero(identity.transparent_operation(), policy, request, limits())
                .unwrap();
        verified
            .verify_response(completed.canonical_response())
            .unwrap();
        let manifest: Value = serde_json::from_str(f.manifest).unwrap();
        for (index, child) in completed.response().children().iter().enumerate() {
            assert_eq!(child.response().signatures.len(), 1);
            let mut original =
                pczt::roles::signer::Signer::new(pczt::Pczt::parse(f.pczts[index]).unwrap())
                    .unwrap();
            original
                .apply_orchard_spend_auth_signature(
                    &pczt::roles::signer::SpendAuthSignature::from_parts(
                        orchard::ValuePool::Ironwood,
                        0,
                        child.response().signatures[0].signature,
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
        let policy = SpendPolicyV2::provisional(request.network());
        for wrong_material in [false, true] {
            let prepared = identity
                .prepare_signing_round_zero(policy, request.clone(), limits())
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
                let other = VaultDraft::restore_for_network(&words, request.network())
                    .unwrap()
                    .complete_restore()
                    .unwrap();
                other.finish_signing_round(operation, &lease)
            } else {
                lease[0] ^= 1;
                restore(f).finish_signing_round(operation, &lease)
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
