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
