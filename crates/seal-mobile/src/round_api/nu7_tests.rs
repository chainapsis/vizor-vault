//! Native-owner tests using a fresh standard-network NU7 Builder fixture.

use super::fixture_tests::{final_one_child_round, install_base_selection};
use super::*;
use seal_core::SupportedConsensusBranch;
use seal_protocol::{RequestId, SigningRequest};
use std::sync::OnceLock;

fn fresh_pczt() -> &'static [u8] {
    static PCZT: OnceLock<Vec<u8>> = OnceLock::new();
    PCZT.get_or_init(|| {
        seal_test_host::fixture::build_vault_nu7_fixture_for_network(crate::selected_network())
            .unwrap()
            .signer_pczt
    })
}

fn changed_global(bytes: &[u8], field: &str, value: u32) -> Vec<u8> {
    let pczt = pczt::v2::Pczt::try_from(pczt::Pczt::parse(bytes).unwrap()).unwrap();
    let mut wire = serde_json::to_value(pczt).unwrap();
    wire["global"][field] = value.into();
    serde_json::from_value::<pczt::v2::Pczt>(wire)
        .unwrap()
        .serialize()
}

fn child(account: AccountCommitment, tag: u8, bytes: Vec<u8>) -> SigningRequest {
    SigningRequest::new(
        RequestId::new([tag; 32]),
        crate::selected_network(),
        account,
        bytes,
    )
    .unwrap()
}

fn product_begin() -> RoundScanHandle {
    // The public product ABI, including its supported-era admission capture.
    let result = crate::seal_vault_round_scan_begin();
    assert_eq!(result.status, SealNativeStatus::Ok);
    RoundScanHandle(result.scan.bytes)
}

#[test]
fn nu7_product_scan_review_fresh_lease_and_original_bound_signature() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let request = final_one_child_round(child(
        selection.account_commitment,
        0x71,
        fresh_pczt().to_vec(),
    ));
    sign_and_verify(&selection, request, SupportedConsensusBranch::Nu7);
}

fn sign_and_verify(
    selection: &fixture_tests::InstalledSelection,
    request: SigningRoundRequest,
    branch: SupportedConsensusBranch,
) -> Vec<seal_protocol::PoolId> {
    let begun = intake_tests::complete_intake(product_begin(), &request);
    let terminal = begun.terminal_cancel();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let finished = finish(
        approve(begun.review(), binding).unwrap().lease,
        &selection.payload,
    )
    .unwrap();
    let response = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round")
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("response")
        };
        responded
            .value
            .response
            .response
            .response()
            .encode()
            .unwrap()
    };
    let identity = selection.material.process_viewing_identity().unwrap();
    let prepared = seal_core::signing_round_verification::prepare_round_zero(
        identity.transparent_operation(),
        SpendPolicyV2::provisional_exact(crate::selected_network(), branch),
        request,
        seal_core::signing_round_verification::SigningRoundLimits::new(
            64,
            4096,
            64,
            8 * 1024 * 1024,
            8 * 1024 * 1024,
            64,
        )
        .unwrap(),
    )
    .unwrap();
    let verified = prepared.verify_response(&response).unwrap();
    let pools = verified.response().children()[0]
        .response()
        .signatures
        .iter()
        .map(|s| s.pool)
        .collect();
    assert_ne!(finished.response.handle, [0; HANDLE_BYTES]);
    terminal_cancel(terminal).unwrap();
    pools
}

#[test]
fn retained_nu63_self_max_and_transparent_refund_shielding_remain_supported() {
    use fixture_tests::{RetainedRoundCase, retained_round_fixture};
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    // These frozen profile fixtures carry IO-finalized NU6.3 dummy signatures. Their exact
    // branch is immutable; fresh NU7 production coverage is exercised above.
    for case in [
        RetainedRoundCase::SelfPayment,
        RetainedRoundCase::MaximumNoChange,
        RetainedRoundCase::EphemeralRefundShielding,
    ] {
        let fixture = retained_round_fixture(case);
        assert_eq!(
            fixture.pairing.base_account.account_commitment,
            selection.account_commitment,
        );
        let pools = sign_and_verify(&selection, fixture.request, SupportedConsensusBranch::Nu6_3);
        if case == RetainedRoundCase::EphemeralRefundShielding {
            assert!(
                pools
                    .iter()
                    .all(|pool| *pool == seal_protocol::PoolId::Transparent)
            );
        }
    }
}

#[test]
fn nu7_impossible_expiry_is_a_distinct_terminal_error_before_review() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let activation = match crate::selected_network() {
        seal_protocol::NetworkId::Mainnet => 3_543_405,
        seal_protocol::NetworkId::Testnet => 4_465_026,
    };
    let request = final_one_child_round(child(
        selection.account_commitment,
        0x72,
        changed_global(fresh_pczt(), "expiry_height", activation - 1),
    ));
    let scan = product_begin();
    intake_tests::feed(scan, &request);
    let hidden = camera_stopped(scan).unwrap().hidden;
    assert!(matches!(
        acknowledge_hidden(hidden),
        Err(SealNativeStatus::ConsensusBranchExpiry)
    ));
    assert!(matches!(
        scan_status(scan),
        Err(SealNativeStatus::InvalidHandle)
    ));
    // Failure grants no lease and drains enough to admit a fresh exchange.
    let again = product_begin();
    cancel_intake(again).unwrap();
}

#[test]
fn native_supported_intake_rejects_mixed_unknown_and_wrong_network_before_authority() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let first = child(selection.account_commitment, 0x73, fresh_pczt().to_vec());
    let second = child(
        selection.account_commitment,
        0x74,
        changed_global(
            fresh_pczt(),
            "consensus_branch_id",
            u32::from(SupportedConsensusBranch::Nu6_3),
        ),
    );
    let manifest = seal_protocol::logical_manifest::LogicalSigningManifest::new(
        seal_protocol::logical_manifest::LogicalOperationId::new([0x75; 32]),
        first.network,
        first.account_commitment,
        vec![
            seal_protocol::logical_manifest::LogicalManifestChild::new(
                0,
                first.request_id,
                first.request_digest,
            ),
            seal_protocol::logical_manifest::LogicalManifestChild::new(
                1,
                second.request_id,
                second.request_digest,
            ),
        ],
        vec![seal_protocol::logical_manifest::LogicalManifestRound::new(
            0, 0, 2,
        )],
        vec![],
    )
    .unwrap();
    let mixed = SigningRoundRequest::round_zero(
        manifest,
        vec![
            seal_protocol::signing_round::SigningRoundRequestChild::new(0, first),
            seal_protocol::signing_round::SigningRoundRequestChild::new(1, second),
        ],
    )
    .unwrap();
    let admission = crate::branch_admission::RoundAdmission::Supported(crate::selected_network());
    assert!(matches!(
        admission.resolve(&mixed),
        Err(SealNativeStatus::InvalidInput)
    ));
    let unknown = final_one_child_round(child(
        selection.account_commitment,
        0x76,
        changed_global(fresh_pczt(), "consensus_branch_id", 0xdead_beef),
    ));
    assert!(matches!(
        admission.resolve(&unknown),
        Err(SealNativeStatus::InvalidInput)
    ));
    let other = match crate::selected_network() {
        seal_protocol::NetworkId::Mainnet => seal_protocol::NetworkId::Testnet,
        seal_protocol::NetworkId::Testnet => seal_protocol::NetworkId::Mainnet,
    };
    assert!(matches!(
        crate::branch_admission::RoundAdmission::Supported(other).resolve(&unknown),
        Err(SealNativeStatus::NetworkMismatch)
    ));
    // The core exact-policy seam must also reject every mismatched member.
    let identity = selection.material.process_viewing_identity().unwrap();
    assert!(
        seal_core::signing_round_verification::prepare_round_zero(
            identity.transparent_operation(),
            SpendPolicyV2::provisional_exact(
                crate::selected_network(),
                SupportedConsensusBranch::Nu7
            ),
            mixed,
            seal_core::signing_round_verification::SigningRoundLimits::new(
                64,
                4096,
                64,
                8 * 1024 * 1024,
                8 * 1024 * 1024,
                64
            )
            .unwrap(),
        )
        .is_err()
    );
}
