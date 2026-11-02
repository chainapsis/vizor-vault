use super::*;
use vault_protocol::{Message, NetworkId, UrMessageType, encode_ur_fragments};
use vault_test_host::native_producer_corpus::{
    NativeCorpusCase, NativeCorpusRequest, validate_case, verify_case_response,
};
use vault_test_host::native_producer_spend_fixture::{
    NativeProducerProfile, public_vault_material, validate_fixture, verify_response,
};

struct CompletedFlow {
    lease: VaultNativeToken,
    response: Vec<u8>,
}

fn copied_buffer(buffer: VaultMobileBuffer) -> Vec<u8> {
    let bytes = unsafe { std::slice::from_raw_parts(buffer.data, buffer.len).to_vec() };
    unsafe { vault_mobile_free(buffer) };
    bytes
}

fn assert_account_matches_current_schema(exported: &[u8], expected: &[u8]) {
    let Message::AccountExport(account) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), exported).unwrap()
    else {
        panic!("account export")
    };
    vault_core::signing_account::SigningAccountContext::from_account_export(&account).unwrap();
    let Message::AccountExport(current_expected) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), expected).unwrap()
    else {
        panic!("frozen account export")
    };
    assert_eq!(account.network, current_expected.network);
    assert_eq!(account.account_index, current_expected.account_index);
    assert_eq!(account.seed_fingerprint, current_expected.seed_fingerprint);
    assert_eq!(account.canonical_ufvk, current_expected.canonical_ufvk);
    assert_eq!(
        account.account_commitment,
        current_expected.account_commitment
    );
    assert_eq!(
        account.software_version,
        Some(vault_protocol::current_software_version())
    );
}

fn assert_account_export(profile: NativeProducerProfile, payload: &[u8]) {
    crate::install_viewing_for_test(payload);
    let exported = crate::export_api::export_for_test(1);
    assert_eq!(exported.status, VaultNativeStatus::Ok);
    let bytes = copied_buffer(exported.response);
    assert_account_matches_current_schema(&bytes, profile.account_export_bytes());
    let rendered = unsafe { vault_custody_render_account(bytes.as_ptr(), bytes.len()) };
    assert_eq!(rendered.status, VaultNativeStatus::Ok);
    assert!(!copied_buffer(rendered.display).is_empty());
}

fn scan_to_review(profile: NativeProducerProfile, payload: &[u8]) -> VaultSpendReviewResult {
    crate::install_viewing_for_test(payload);
    let message =
        Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), profile.request_bytes())
            .unwrap();
    let begun = vault_spend_scan_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let mut terminal = VaultNativeStatus::Pending;
    for fragment in encode_ur_fragments(&message).unwrap() {
        terminal = unsafe {
            vault_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
        };
    }
    assert_eq!(terminal, VaultNativeStatus::Ok);
    assert_eq!(vault_spend_phase(begun.handle).phase, 2);
    let premature = vault_custody_spend_review(begun.handle);
    assert_eq!(premature.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(
        vault_spend_camera_stopped(begun.handle),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_spend_phase(begun.handle).phase, 3);
    let reviewed = vault_custody_spend_review(begun.handle);
    assert_eq!(reviewed.status, VaultNativeStatus::Ok);
    reviewed
}

fn run_flow(profile: NativeProducerProfile) -> CompletedFlow {
    reset_process_owner_for_test();
    let material = public_vault_material().unwrap();
    let payload = material.protected_payload().unwrap();
    assert_account_export(profile, payload.as_slice());
    let reviewed = scan_to_review(profile, payload.as_slice());
    let review_bytes = copied_buffer(reviewed.review_json);
    let review = strict_review_json(&review_bytes).unwrap();
    let expected = validate_fixture(profile).unwrap();
    let expected_review = expected.validated.review();
    assert_eq!(
        review.transaction_version,
        expected_review.transaction_version
    );
    assert_eq!(
        review.external_payment_zat,
        expected_review.external_payment_zat
    );
    assert_eq!(review.fee_zat, expected_review.fee_zat);
    assert_eq!(
        review.external_debit_zat,
        expected_review.external_debit_zat
    );
    assert_eq!(
        review.resource_usage.required_signatures,
        u32::try_from(expected.validated.required_signatures().len()).unwrap()
    );

    let approved = vault_spend_begin(reviewed.binding);
    assert_eq!(approved.status, VaultNativeStatus::Ok);
    assert_eq!(vault_spend_phase(approved.lease).phase, 6);
    let finished =
        unsafe { vault_custody_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
    assert_eq!(finished.status, VaultNativeStatus::Ok);
    let response = copied_buffer(finished.response);
    assert!(matches!(
        Message::decode_for_ur_type(UrMessageType::SignResponse.as_str(), &response).unwrap(),
        Message::SigningResponse(_)
    ));
    let verified = verify_response(profile, &response).unwrap();
    assert_eq!(
        verified.signature_count,
        expected.validated.required_signatures().len()
    );
    assert!(verified.proof_and_final_transaction_pending);
    CompletedFlow {
        lease: approved.lease,
        response,
    }
}

#[test]
fn actual_native_vault_producer_requests_complete_protected_signing_and_cleanup() {
    let _process_owner = lock_process_owner_for_test();
    if selected_network() != NetworkId::Testnet {
        reset_process_owner_for_test();
        for profile in NativeProducerProfile::ALL {
            let message = Message::decode_for_ur_type(
                UrMessageType::SignRequest.as_str(),
                profile.request_bytes(),
            )
            .unwrap();
            let begun = vault_spend_scan_begin();
            assert_eq!(begun.status, VaultNativeStatus::Ok);
            let mut terminal = VaultNativeStatus::Pending;
            for fragment in encode_ur_fragments(&message).unwrap() {
                terminal = unsafe {
                    vault_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
                };
            }
            assert_eq!(terminal, VaultNativeStatus::NetworkMismatch);
            reset_process_owner_for_test();
        }
        return;
    }

    for profile in NativeProducerProfile::ALL {
        let completed = run_flow(profile);
        let displayed = unsafe {
            vault_spend_render_response(
                completed.lease,
                completed.response.as_ptr(),
                completed.response.len(),
            )
        };
        assert_eq!(displayed.status, VaultNativeStatus::Ok);
        assert!(!copied_buffer(displayed.display).is_empty());
        assert_eq!(vault_spend_abort(completed.lease), VaultNativeStatus::Ok);
        assert_eq!(
            vault_spend_abort(completed.lease),
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(
            vault_spend_status(completed.lease),
            VaultNativeStatus::InvalidLease
        );
    }
}

#[test]
fn actual_native_flow_rejects_binding_payload_and_response_substitution() {
    let _process_owner = lock_process_owner_for_test();
    if selected_network() != NetworkId::Testnet {
        return;
    }

    reset_process_owner_for_test();
    let material = public_vault_material().unwrap();
    let payload = material.protected_payload().unwrap();
    let reviewed = scan_to_review(NativeProducerProfile::MaximumNoChange, payload.as_slice());
    unsafe { vault_mobile_free(reviewed.review_json) };
    let mut changed = reviewed.binding;
    changed.review_hash[0] ^= 1;
    assert_eq!(
        vault_spend_begin(changed).status,
        VaultNativeStatus::BindingMismatch
    );
    assert_eq!(
        vault_spend_begin(reviewed.binding).status,
        VaultNativeStatus::InvalidHandle
    );
    reset_process_owner_for_test();

    let reviewed = scan_to_review(NativeProducerProfile::MaximumNoChange, payload.as_slice());
    unsafe { vault_mobile_free(reviewed.review_json) };
    let approved = vault_spend_begin(reviewed.binding);
    assert_eq!(approved.status, VaultNativeStatus::Ok);
    let mut foreign_payload = payload.to_vec();
    foreign_payload[0] ^= 1;
    let rejected = unsafe {
        vault_custody_spend_finish(
            approved.lease,
            foreign_payload.as_ptr(),
            foreign_payload.len(),
        )
    };
    assert_eq!(rejected.status, VaultNativeStatus::InvalidInput);
    assert_eq!(
        vault_spend_status(approved.lease),
        VaultNativeStatus::InvalidLease
    );

    let completed = run_flow(NativeProducerProfile::Ordinary);
    assert_eq!(vault_spend_abort(completed.lease), VaultNativeStatus::Ok);
    let other = run_flow(NativeProducerProfile::SelfPayment);
    let wrong = unsafe {
        vault_spend_render_response(
            other.lease,
            completed.response.as_ptr(),
            completed.response.len(),
        )
    };
    assert_eq!(wrong.status, VaultNativeStatus::BindingMismatch);
    assert_eq!(vault_spend_abort(other.lease), VaultNativeStatus::Ok);
}

fn corpus_material() -> vault_core::native_vault::VaultMaterial {
    let mut words = [0_u16; vault_core::native_vault::WORD_COUNT];
    words[23] = 102;
    let draft =
        vault_core::native_vault::VaultDraft::restore_for_network(&words, selected_network())
            .unwrap();
    let answers = draft
        .confirmation_positions()
        .map(|position| words[position as usize]);
    draft.confirm(answers.as_slice()).unwrap()
}

fn current_corpus_cases() -> impl Iterator<Item = NativeCorpusCase> {
    NativeCorpusCase::ALL
        .into_iter()
        .filter(|case| case.network() == selected_network())
}

fn scan_corpus_to_review(
    case: NativeCorpusCase,
    payload: &[u8],
) -> (VaultNativeToken, VaultSpendReviewResult) {
    crate::install_viewing_for_test(payload);
    let message =
        Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), case.request_bytes())
            .unwrap();
    let begun = vault_spend_scan_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok, "{}", case.label());
    let mut terminal = VaultNativeStatus::Pending;
    for fragment in encode_ur_fragments(&message).unwrap() {
        terminal = unsafe {
            vault_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
        };
    }
    assert_eq!(terminal, VaultNativeStatus::Ok, "{}", case.label());
    assert_eq!(vault_spend_phase(begun.handle).phase, 2, "{}", case.label());
    assert_eq!(
        vault_spend_camera_stopped(begun.handle),
        VaultNativeStatus::Ok,
        "{}",
        case.label()
    );
    assert_eq!(vault_spend_phase(begun.handle).phase, 3, "{}", case.label());
    let reviewed = vault_custody_spend_review(begun.handle);
    assert_eq!(reviewed.status, VaultNativeStatus::Ok, "{}", case.label());
    assert_eq!(vault_spend_phase(begun.handle).phase, 5, "{}", case.label());
    (begun.handle, reviewed)
}

fn run_corpus_flow(case: NativeCorpusCase) {
    reset_process_owner_for_test();
    let material = corpus_material();
    let payload = material.protected_payload().unwrap();

    crate::install_viewing_for_test(payload.as_slice());
    let exported = crate::export_api::export_for_test(1);
    assert_eq!(exported.status, VaultNativeStatus::Ok, "{}", case.label());
    let account = copied_buffer(exported.response);
    assert_account_matches_current_schema(&account, case.account_export_bytes());
    let account_display = unsafe { vault_custody_render_account(account.as_ptr(), account.len()) };
    assert_eq!(
        account_display.status,
        VaultNativeStatus::Ok,
        "{}",
        case.label()
    );
    assert!(!copied_buffer(account_display.display).is_empty());

    let (_, reviewed) = scan_corpus_to_review(case, payload.as_slice());
    assert_eq!(std::mem::size_of::<VaultSpendBinding>(), 224);
    let review_bytes = copied_buffer(reviewed.review_json);
    assert!(review_bytes.len() <= MAX_REVIEW_JSON_BYTES);
    let review = strict_review_json(&review_bytes).unwrap();
    let expected = validate_case(case).unwrap();
    assert_eq!(
        review.transaction_version,
        expected.validated.review().transaction_version
    );
    assert_eq!(
        review.external_payment_zat,
        expected.validated.review().external_payment_zat
    );
    assert_eq!(review.fee_zat, expected.validated.review().fee_zat);
    assert_eq!(
        review.external_debit_zat,
        expected.validated.review().external_debit_zat
    );
    assert_eq!(
        reviewed.binding.request_id,
        *expected.validated.request_id().as_bytes()
    );
    assert_eq!(
        reviewed.binding.request_digest,
        *expected.validated.request_digest().as_bytes()
    );
    assert_eq!(
        reviewed.binding.account_commitment,
        expected.validated.review().account_commitment
    );
    assert_eq!(
        reviewed.binding.review_hash,
        *expected.validated.review_hash().as_bytes()
    );
    assert_eq!(
        reviewed.binding.effect_hash,
        *expected.validated.effect_hash()
    );
    assert_eq!(
        reviewed.binding.shielded_sighash,
        *expected.validated.shielded_sighash()
    );

    let approved = vault_spend_begin(reviewed.binding);
    assert_eq!(approved.status, VaultNativeStatus::Ok, "{}", case.label());
    assert_eq!(
        vault_spend_begin(reviewed.binding).status,
        VaultNativeStatus::InvalidHandle,
        "{}",
        case.label()
    );
    assert_eq!(
        vault_spend_phase(approved.lease).phase,
        6,
        "{}",
        case.label()
    );
    let finished =
        unsafe { vault_custody_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
    assert_eq!(finished.status, VaultNativeStatus::Ok, "{}", case.label());
    assert_eq!(
        vault_spend_phase(approved.lease).phase,
        8,
        "{}",
        case.label()
    );
    let response_bytes = copied_buffer(finished.response);
    let replay =
        unsafe { vault_custody_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
    assert_eq!(
        replay.status,
        VaultNativeStatus::InvalidLease,
        "{}",
        case.label()
    );

    assert_eq!(
        verify_case_response(case, &response_bytes).unwrap(),
        expected.validated.required_signatures().len(),
        "{}",
        case.label()
    );
    let response =
        Message::decode_for_ur_type(UrMessageType::SignResponse.as_str(), &response_bytes).unwrap();
    let signatures = match (&expected.request, response) {
        (NativeCorpusRequest::Legacy(request), Message::SigningResponse(response)) => {
            response
                .verify_binding(request, *expected.validated.review_hash())
                .unwrap();
            response.signatures
        }
        _ => panic!("{} response kind differs", case.label()),
    };
    assert_eq!(
        signatures.len(),
        expected.validated.required_signatures().len()
    );
    for (signature, required) in signatures
        .iter()
        .zip(expected.validated.required_signatures())
    {
        let expected_pool = match required.pool {
            vault_core::spend_v2::ReviewPoolV2::Orchard => vault_protocol::PoolId::Orchard,
            vault_core::spend_v2::ReviewPoolV2::Ironwood => vault_protocol::PoolId::Ironwood,
            _ => panic!("unsupported required signature pool"),
        };
        assert_eq!(
            (signature.pool, signature.action_index),
            (expected_pool, required.action_index)
        );
    }

    let displayed = unsafe {
        vault_spend_render_response(
            approved.lease,
            response_bytes.as_ptr(),
            response_bytes.len(),
        )
    };
    assert_eq!(displayed.status, VaultNativeStatus::Ok, "{}", case.label());
    assert!(!copied_buffer(displayed.display).is_empty());
    assert_eq!(vault_spend_abort(approved.lease), VaultNativeStatus::Ok);
    assert_eq!(
        vault_spend_status(approved.lease),
        VaultNativeStatus::InvalidLease
    );
}

#[test]
fn immutable_native_corpus_completes_the_mobile_one_use_signing_boundary() {
    let _process_owner = lock_process_owner_for_test();
    let cases = current_corpus_cases().collect::<Vec<_>>();
    assert_eq!(cases.len(), 3);
    for case in cases {
        run_corpus_flow(case);
    }
}

#[test]
fn opposite_network_corpus_never_reaches_protected_review() {
    let _process_owner = lock_process_owner_for_test();
    for case in NativeCorpusCase::ALL
        .into_iter()
        .filter(|case| case.network() != selected_network())
    {
        reset_process_owner_for_test();
        let message =
            Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), case.request_bytes())
                .unwrap();
        let begun = vault_spend_scan_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let mut terminal = VaultNativeStatus::Pending;
        for fragment in encode_ur_fragments(&message).unwrap() {
            terminal = unsafe {
                vault_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
            };
        }
        assert_eq!(
            terminal,
            VaultNativeStatus::NetworkMismatch,
            "{}",
            case.label()
        );
        assert_eq!(
            vault_spend_phase(begun.handle).status,
            VaultNativeStatus::InvalidHandle
        );
    }
}

/// Fresh SDK outputs exercise the fee policy without editing encrypted PCZT values.
/// Optional exports are public fixtures for the parallel Dart/iOS contract tests.
#[test]
fn k4_fee_policy_real_pczt_native_reviews_and_nu7_exports() {
    use sha2::{Digest as _, Sha256};
    use vault_core::{SupportedConsensusBranch, native_operation::NativeSigningRoundLimits};
    use vault_protocol::logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    };
    use vault_protocol::signing_round::{SigningRoundRequest, SigningRoundRequestChild};
    let _guard = lock_process_owner_for_test();
    let output = std::env::var_os("VAULT_FEE_REVIEW_EXPORT_DIR").map(std::path::PathBuf::from);
    if let Some(path) = &output {
        assert!(
            !path.exists(),
            "public fee export must use a fresh destination"
        );
        std::fs::create_dir_all(path).unwrap();
    }
    let mut provenance = Vec::new();
    let network = selected_network();
    for (era, branch) in [
        ("nu6_3", SupportedConsensusBranch::Nu6_3),
        ("nu7", SupportedConsensusBranch::Nu7),
    ] {
        for (label, fee, high) in [
            ("low", 2_000, false),
            ("standard", 10_000, false),
            ("high", 50_000, true),
        ] {
            reset_process_owner_for_test();
            let mut words = [0u16; 24];
            words[23] = 102;
            let draft = vault_core::native_vault::VaultDraft::restore_for_network(
                &words,
                NetworkId::Mainnet,
            )
            .unwrap();
            let answers = draft
                .confirmation_positions()
                .map(|index| words[index as usize]);
            let material = draft.confirm(&answers).unwrap();
            let payload = material.protected_payload().unwrap();
            crate::install_viewing_for_test(payload.as_slice());
            let selected = crate::viewing_api::snapshot().unwrap();
            let mut fixture = vault_test_host::fixture::build_vault_fee_fixture_for_network(
                network, branch, fee, 0,
            )
            .unwrap();
            // Export refreshes must project the exact checked-in public PCZT,
            // not a fresh randomized Builder result. The ordinary no-export
            // regression above still exercises a newly built PCZT.
            if output.is_some() {
                fixture.signer_pczt = std::fs::read(
                    std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                        .join("../../app/test/fixtures/native_fee_reviews")
                        .join(format!("{era}-{label}/signer.pczt")),
                )
                .unwrap();
            }
            let child = vault_protocol::SigningRequest::new(
                vault_protocol::RequestId::new([0x4f; 32]),
                network,
                selected
                    .identity
                    .signing_account()
                    .account_context()
                    .account_commitment(),
                fixture.signer_pczt.clone(),
            )
            .unwrap();
            let scan = vault_spend_scan_begin();
            assert_eq!(scan.status, VaultNativeStatus::Ok);
            let mut status = VaultNativeStatus::Pending;
            for fragment in encode_ur_fragments(&Message::SigningRequest(child.clone())).unwrap() {
                status = unsafe {
                    vault_spend_scan_frame(scan.handle, fragment.as_ptr(), fragment.len())
                }
                .status;
            }
            assert_eq!(status, VaultNativeStatus::Ok, "{era}/{label}");
            assert_eq!(
                vault_spend_camera_stopped(scan.handle),
                VaultNativeStatus::Ok
            );
            let reviewed = vault_custody_spend_review(scan.handle);
            assert_eq!(reviewed.status, VaultNativeStatus::Ok, "{era}/{label}");
            let direct_json = copied_buffer(reviewed.review_json);
            let review = strict_review_json(&direct_json).unwrap();
            assert_eq!(review.fee_zat, fee);
            assert_eq!(review.conventional_fee_zat, 10_000);
            assert_eq!(review.fee_overpay_zat, fee.saturating_sub(10_000));
            assert_eq!(review.fee_above_standard, high);
            let approved = vault_spend_begin(reviewed.binding);
            assert_eq!(approved.status, VaultNativeStatus::Ok);
            let finished = unsafe {
                vault_custody_spend_finish(approved.lease, payload.as_ptr(), payload.len())
            };
            assert_eq!(finished.status, VaultNativeStatus::Ok, "{era}/{label}");
            let response_bytes = copied_buffer(finished.response);
            let Message::SigningResponse(response) =
                Message::decode_for_ur_type(UrMessageType::SignResponse.as_str(), &response_bytes)
                    .unwrap()
            else {
                panic!("signing response")
            };
            // Applying every returned signature to the original immutable PCZT
            // invokes the SDK's original shielded-sighash verification.
            let mut original =
                pczt::roles::signer::Signer::new(pczt::Pczt::parse(&fixture.signer_pczt).unwrap())
                    .unwrap();
            assert_eq!(
                response.signatures.len(),
                fixture.expected_signing_actions.len()
            );
            for signature in response.signatures {
                assert_eq!(signature.pool, vault_protocol::PoolId::Ironwood);
                original
                    .apply_ironwood_signature(
                        signature.action_index as usize,
                        signature.signature.into(),
                    )
                    .unwrap();
            }
            assert_eq!(vault_spend_abort(approved.lease), VaultNativeStatus::Ok);
            let manifest = LogicalSigningManifest::new(
                LogicalOperationId::new([0x4f; 32]),
                network,
                child.account_commitment,
                vec![LogicalManifestChild::new(
                    0,
                    child.request_id,
                    child.request_digest,
                )],
                vec![LogicalManifestRound::new(0, 0, 1)],
                vec![],
            )
            .unwrap();
            let request = SigningRoundRequest::round_zero(
                manifest,
                vec![SigningRoundRequestChild::new(0, child)],
            )
            .unwrap();
            let request_bytes = request.encode().unwrap();
            let begun = crate::round_api::prepare_round_zero(
                request,
                SpendPolicyV2::provisional_exact(network, branch),
                NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64)
                    .unwrap(),
            )
            .unwrap();
            let snapshot = crate::round_api::review(begun.review()).unwrap();
            let round_json = snapshot.review_json().to_vec();
            let round: serde_json::Value = serde_json::from_slice(&round_json).unwrap();
            assert_eq!(round["content"]["fee_above_standard"], high);
            assert_eq!(
                round["content"]["members"][0]["review"]["fee_above_standard"],
                high
            );
            assert_eq!(round["content"]["members"][0]["review"]["fee_zat"], fee);
            assert_eq!(
                round["content"]["members"][0]["review"]["consensus_branch_id"],
                u32::from(branch)
            );
            if let Some(root) = &output {
                let directory = root.join(format!("{era}-{label}"));
                std::fs::create_dir(&directory).unwrap();
                std::fs::write(directory.join("signer.pczt"), &fixture.signer_pczt).unwrap();
                std::fs::write(directory.join("spend-review.json"), &direct_json).unwrap();
                std::fs::write(directory.join("round-review.json"), &round_json).unwrap();
                std::fs::write(directory.join("round-request.cbor"), request_bytes).unwrap();
                provenance.push(serde_json::json!({
                    "case":format!("{era}-{label}"),"builder":"zakura Builder::build_for_pczt with SDK fixed FeeRule",
                    "network":format!("{network:?}"),"branch":u32::from(branch),"target_height":fixture.target_height,
                    "fee_zat":fee,"conventional_fee_zat":10_000,"fee_above_standard":high,
                    "signer_pczt_sha256":hex::encode(Sha256::digest(&fixture.signer_pczt)),
                    "spend_review_sha256":hex::encode(Sha256::digest(&direct_json)),
                    "round_review_sha256":hex::encode(Sha256::digest(&round_json)),
                    "original_pczt_signatures_verified":true,"fixture_bytes_mutated":false,
                    "proof_generation":"not needed for compact signer view; no proof/finalization claim"
                }));
            }
            drop(snapshot);
            crate::round_api::terminal_cancel(begun.terminal_cancel()).unwrap();
            assert!(
                native_api::with_owner(|owner| matches!(owner.state, SessionState::Idle)).unwrap()
            );
        }
    }
    if let Some(root) = output {
        std::fs::write(
            root.join("provenance.json"),
            serde_json::to_vec_pretty(&provenance).unwrap(),
        )
        .unwrap();
    }
}

#[test]
fn k4_fee_batch_warning_is_any_member_even_below_the_aggregate_baseline() {
    use vault_core::native_operation::NativeSigningRoundLimits;
    use vault_core::{SupportedConsensusBranch, native_vault::VaultDraft};
    use vault_protocol::logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    };
    use vault_protocol::signing_round::{SigningRoundRequest, SigningRoundRequestChild};
    use vault_protocol::{
        BatchId, EffectHash, IndependentBatchRequest, IndependentBatchRequestItem, RequestId,
        SigningRequest,
    };
    let _guard = lock_process_owner_for_test();
    reset_process_owner_for_test();
    let network = selected_network();
    let branch = SupportedConsensusBranch::Nu7;
    let mut words = [0u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, NetworkId::Mainnet).unwrap();
    let answers = draft
        .confirmation_positions()
        .map(|index| words[index as usize]);
    let material = draft.confirm(&answers).unwrap();
    let payload = material.protected_payload().unwrap();
    crate::install_viewing_for_test(payload.as_slice());
    let selected = crate::viewing_api::snapshot().unwrap();
    let account = selected.identity.signing_account();
    for (fees, high) in [
        ([2_000, 10_000], false),
        ([15_000, 0], true),
        ([50_000, 10_000], true),
    ] {
        let mut round_children = Vec::new();
        let items = fees
            .into_iter()
            .enumerate()
            .map(|(index, fee)| {
                let fixture = vault_test_host::fixture::build_vault_fee_fixture_for_network(
                    network,
                    branch,
                    fee,
                    index as u8 + 1,
                )
                .unwrap();
                let request_id = RequestId::new([index as u8 + 1; 32]);
                let request = SigningRequest::new(
                    request_id,
                    network,
                    account.account_context().account_commitment(),
                    fixture.signer_pczt.clone(),
                )
                .unwrap();
                let validated = vault_core::validate_signing_request(
                    Policy::exact(network, branch),
                    &request,
                    account.account_context(),
                )
                .unwrap();
                let review = validated.review();
                assert_eq!(review.fee_zat, fee);
                let item = IndependentBatchRequestItem::new(
                    index as u32,
                    request_id,
                    network,
                    request.account_commitment,
                    fixture.signer_pczt,
                    *validated.review_hash(),
                    EffectHash::new(*validated.effect_hash()),
                    review.external.amount_zat,
                    review.fee_zat,
                    review
                        .external
                        .amount_zat
                        .checked_add(review.fee_zat)
                        .unwrap(),
                )
                .unwrap();
                round_children.push(request);
                item
            })
            .collect();
        let request = IndependentBatchRequest::new(
            BatchId::new([0x4f; 32]),
            network,
            account.account_context().account_commitment(),
            items,
        )
        .unwrap();
        let validated = validate_independent_batch_request(
            IndependentBatchPolicy::exact(network, branch),
            &request,
            account,
        )
        .unwrap();
        assert_eq!(validated.review().fee_above_standard(), high);
        let projection = IndependentBatchReviewJson::from(validated.review());
        let json = serde_json::to_value(projection).unwrap();
        assert_eq!(json["fee_above_standard"], high);
        for (index, fee) in fees.into_iter().enumerate() {
            assert_eq!(
                json["items"][index]["review"]["fee_above_standard"],
                fee > 10_000
            );
        }
        if fees == [15_000, 0] {
            assert!(validated.review().total_fee_zat < 20_000);
            assert_eq!(json["fee_above_standard"], true);
        }
        // Core postcard serialization remains unchanged by JSON-only flags.
        let core = serde_json::to_value(validated.review()).unwrap();
        assert!(core.get("fee_above_standard").is_none());
        assert!(
            core["items"][0]["review"]
                .get("fee_above_standard")
                .is_none()
        );

        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new([0x4f; 32]),
            network,
            account.account_context().account_commitment(),
            round_children
                .iter()
                .enumerate()
                .map(|(index, child)| {
                    LogicalManifestChild::new(index as u32, child.request_id, child.request_digest)
                })
                .collect(),
            vec![LogicalManifestRound::new(0, 0, round_children.len() as u32)],
            vec![],
        )
        .unwrap();
        let request = SigningRoundRequest::round_zero(
            manifest,
            round_children
                .into_iter()
                .enumerate()
                .map(|(index, child)| SigningRoundRequestChild::new(index as u32, child))
                .collect(),
        )
        .unwrap();
        let begun = crate::round_api::prepare_round_zero(
            request,
            SpendPolicyV2::provisional_exact(network, branch),
            NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64)
                .unwrap(),
        )
        .unwrap();
        let snapshot = crate::round_api::review(begun.review()).unwrap();
        let round: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
        assert_eq!(round["content"]["fee_above_standard"], high);
        for (index, fee) in fees.into_iter().enumerate() {
            assert_eq!(
                round["content"]["members"][index]["review"]["fee_above_standard"],
                fee > 10_000
            );
        }
        drop(snapshot);
        crate::round_api::terminal_cancel(begun.terminal_cancel()).unwrap();
    }
}
