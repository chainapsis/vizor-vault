#[path = "../../test-support/current_account.rs"]
mod current_account;
#[path = "../../test-support/domain_capture.rs"]
mod domain_capture;
use pczt::{
    Pczt,
    roles::signer::{Signer, SpendAuthSignature},
};
use serde_json::json;
use vault_core::{
    SigningRequest, SupportedConsensusBranch,
    governance::{
        GovernanceContext, GovernanceValidationError, PaddingOpening, RealNoteOpening, context_key,
        validate_delegation,
    },
    signing_round_verification::{self as rounds, SigningPurpose, SigningRoundLimits},
    spend::SpendPolicy,
};
use vault_protocol::NetworkId;
use vault_store::native_vault::{VaultDraft, VerifiedVaultCustody};

#[path = "../../test-support/governance/governance.rs"]
mod support;

#[path = "../../test-support/governance/tx1_profile_fixture.rs"]
mod fixtures;

fn policy() -> SpendPolicy {
    SpendPolicy::provisional_exact(NetworkId::Mainnet, SupportedConsensusBranch::Nu6_3)
}

fn changed_request(original: &SigningRequest, field: &str, value: u32) -> SigningRequest {
    let mut wire = serde_json::to_value(
        pczt::v2::Pczt::try_from(Pczt::parse(original.pczt()).unwrap()).unwrap(),
    )
    .unwrap();
    wire["global"][field] = json!(value);
    let raw = serde_json::from_value::<pczt::v2::Pczt>(wire)
        .unwrap()
        .serialize();
    SigningRequest::new(
        original.request_id,
        original.network,
        original.account_commitment,
        raw,
    )
    .unwrap()
}

#[test]
fn genuine_mainnet_producer_inputs_keep_the_effects_v1_profile() {
    for height in fixtures::HEIGHTS {
        let fixture = fixtures::load(height);
        assert_eq!(fixture.manifest["network"], "mainnet");
    }
}

#[test]
fn mainnet_voting_accepts_fixed_tx1_across_consensus_upgrade_snapshots() {
    let account = fixtures::account(NetworkId::Mainnet);
    let mut failures = Vec::new();
    for height in fixtures::HEIGHTS {
        let fixture = fixtures::load(height);
        match validate_delegation(&account, policy(), &fixtures::request(&fixture)) {
            Ok(validated) => {
                assert_eq!(validated.review().snapshot_height, height);
                assert_eq!(validated.review().consensus_branch_id, 0x37a5_165b);
                assert_eq!(
                    validated.review().raw_amount_zat,
                    fixture.manifest["raw_bundle_weight_zatoshi"]
                        .as_u64()
                        .unwrap()
                );
                assert_eq!(
                    validated.review().delegated_amount_zat,
                    fixture.manifest["delegated_weight_zatoshi"]
                        .as_u64()
                        .unwrap()
                );
                validated.revalidate_exact(&account).unwrap();
            }
            Err(error) => failures.push((height, error)),
        }
    }
    assert!(
        failures.is_empty(),
        "genuine Mainnet TX1 rejected: {failures:?}"
    );
}

#[test]
fn tx1_rejects_wrong_profile_branch_version_group_and_exact_policy() {
    let account = fixtures::account(NetworkId::Mainnet);
    let mut accepted = Vec::new();
    for height in fixtures::HEIGHTS {
        let original = fixtures::request(&fixtures::load(height));
        for branch in [SupportedConsensusBranch::Nu7, SupportedConsensusBranch::Nu8] {
            let request = changed_request(
                &original,
                "consensus_branch_id",
                u32::from(zcash_protocol::consensus::BranchId::from(branch)),
            );
            assert!(
                matches!(
                    validate_delegation(&account, policy(), &request),
                    Err(GovernanceValidationError::Snapshot)
                ),
                "Mainnet snapshot {height} {branch:?} header admitted with the fixed TX1 policy"
            );
            let exact = SpendPolicy::provisional_exact(NetworkId::Mainnet, branch);
            match validate_delegation(&account, exact, &request) {
                Err(GovernanceValidationError::Snapshot) => {}
                Ok(_) => accepted.push((height, branch)),
                Err(error) => panic!("branch refusal changed: {height} {branch:?} {error:?}"),
            }
            assert!(matches!(
                validate_delegation(&account, exact, &original),
                Err(GovernanceValidationError::Snapshot)
            ));
        }
        let unknown = changed_request(&original, "consensus_branch_id", 0xdead_beef);
        assert!(matches!(
            validate_delegation(&account, policy(), &unknown),
            Err(GovernanceValidationError::Snapshot)
        ));
        if height == fixtures::HEIGHTS[0] {
            for (field, value) in [("tx_version", 5), ("version_group_id", 0)] {
                let request = changed_request(&original, field, value);
                assert!(
                    matches!(
                        validate_delegation(&account, policy(), &request),
                        Err(GovernanceValidationError::Shape | GovernanceValidationError::Structure)
                    ),
                    "{height} {field}"
                );
            }
        }
    }
    assert!(
        accepted.is_empty(),
        "non-profile TX1 admitted: {accepted:?}"
    );
}

#[test]
fn tx1_keeps_the_mainnet_snapshot_activation_floor() {
    let account = fixtures::account(NetworkId::Mainnet);
    let original = fixtures::request(&fixtures::load(fixtures::HEIGHTS[0]));
    let pczt = Pczt::parse(original.pczt()).unwrap();
    let mut witness =
        GovernanceContext::decode(&pczt.global().proprietary()[context_key()]).unwrap();
    witness.snapshot_height = 3_428_142;
    let raw = pczt::roles::updater::Updater::new(pczt)
        .update_global_with(|mut global| {
            global.set_proprietary(context_key().into(), witness.encode().unwrap())
        })
        .finish()
        .serialize()
        .unwrap();
    let request = SigningRequest::new(
        original.request_id,
        original.network,
        original.account_commitment,
        raw,
    )
    .unwrap();
    assert!(matches!(
        validate_delegation(&account, policy(), &request),
        Err(GovernanceValidationError::Snapshot)
    ));
}

#[test]
fn native_mainnet_voting_round_signs_and_verifies_each_original_producer_pczt() {
    for fixture in fixtures::HEIGHTS
        .into_iter()
        .map(fixtures::load)
        .chain([fixtures::load_v2(NetworkId::Mainnet)])
    {
        let height = &fixture.manifest["snapshot_height"];
        let request = fixtures::round(&fixture);
        let mut words = [0; 24];
        words[23] = 102;
        let payload = VaultDraft::restore(&words)
            .unwrap()
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap();
        let material = VerifiedVaultCustody::from_protected_payload(payload.as_slice())
            .unwrap()
            .derive_network_material(NetworkId::Mainnet);
        let identity = material.process_viewing_identity().unwrap();
        let limits = SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 64).unwrap();
        let prepared = identity
            .prepare_signing_request(policy(), request.clone(), limits)
            .unwrap_or_else(|error| panic!("Mainnet snapshot {height}: {error:?}"));
        assert_eq!(
            prepared.review().purpose(),
            SigningPurpose::VotingDelegation
        );
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        let completed = material
            .finish_signing_round_authorized(operation, &lease, &identity)
            .unwrap();
        rounds::prepare_request(identity.signing_account(), policy(), request, limits)
            .unwrap()
            .verify_response(completed.canonical_response())
            .unwrap();
        let signatures = completed.response().children()[0].signatures();
        assert_eq!(signatures.len(), 1);
        let mut original = Signer::new(Pczt::parse(&fixture.original).unwrap()).unwrap();
        original
            .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                orchard::ValuePool::Ironwood,
                0,
                signatures[0].compact().unwrap(),
            ))
            .unwrap();
    }
}
