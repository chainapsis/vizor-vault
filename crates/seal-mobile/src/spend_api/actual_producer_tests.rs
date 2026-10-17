use super::*;
use seal_protocol::{Message, NetworkId, encode_ur_fragments};
use seal_test_host::native_producer_corpus::{
    NativeCorpusCase, NativeCorpusRequest, validate_case, verify_case_response,
};
use seal_test_host::native_producer_spend_fixture::{
    NativeProducerProfile, public_vault_material, verify_response,
};

struct CompletedFlow {
    lease: SealNativeToken,
    response: Vec<u8>,
}

fn copied_buffer(buffer: SealMobileBuffer) -> Vec<u8> {
    let bytes = unsafe { std::slice::from_raw_parts(buffer.data, buffer.len).to_vec() };
    unsafe { seal_mobile_free(buffer) };
    bytes
}

fn assert_pairing_extends_frozen_schema2(exported: &[u8], frozen: &[u8]) {
    let Message::AccountPairingEnvelopeV1(envelope) = Message::decode(exported).unwrap() else {
        panic!("kind-9 pairing envelope")
    };
    assert!(envelope.transparent_context.is_some());
    seal_core::transparent_operation::TransparentOperationContext::from_pairing(&envelope).unwrap();
    let projected = envelope.with_transparent_context(None).unwrap();
    assert_eq!(
        Message::AccountPairingEnvelopeV1(Box::new(projected))
            .encode()
            .unwrap(),
        frozen
    );
}

fn assert_pairing_export(profile: NativeProducerProfile, payload: &[u8]) {
    crate::install_viewing_for_test(payload);
    let exported = unsafe { seal_vault_export_pairing_context(payload.as_ptr(), payload.len()) };
    assert_eq!(exported.status, SealNativeStatus::Ok);
    let bytes = copied_buffer(exported.response);
    assert_pairing_extends_frozen_schema2(&bytes, profile.pairing_bytes());
    let rendered = unsafe { seal_vault_render_pairing_context(bytes.as_ptr(), bytes.len()) };
    assert_eq!(rendered.status, SealNativeStatus::Ok);
    assert!(!copied_buffer(rendered.display).is_empty());
}

fn scan_to_review(profile: NativeProducerProfile, payload: &[u8]) -> SealSpendReviewResult {
    crate::install_viewing_for_test(payload);
    let message = Message::decode(profile.request_bytes()).unwrap();
    let begun = seal_spend_scan_begin();
    assert_eq!(begun.status, SealNativeStatus::Ok);
    let mut terminal = SealNativeStatus::Pending;
    for fragment in encode_ur_fragments(&message).unwrap() {
        terminal = unsafe {
            seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
        };
    }
    assert_eq!(terminal, SealNativeStatus::Ok);
    assert_eq!(seal_spend_phase(begun.handle).phase, 2);
    let premature = seal_vault_spend_review(begun.handle);
    assert_eq!(premature.status, SealNativeStatus::InvalidHandle);
    assert_eq!(
        seal_spend_camera_stopped(begun.handle),
        SealNativeStatus::Ok
    );
    assert_eq!(seal_spend_phase(begun.handle).phase, 3);
    let reviewed = seal_vault_spend_review(begun.handle);
    assert_eq!(reviewed.status, SealNativeStatus::Ok);
    reviewed
}

fn run_flow(profile: NativeProducerProfile) -> CompletedFlow {
    reset_process_owner_for_test();
    let material = public_vault_material().unwrap();
    let payload = material.protected_payload().unwrap();
    assert_pairing_export(profile, payload.as_slice());
    let reviewed = scan_to_review(profile, payload.as_slice());
    let review_bytes = copied_buffer(reviewed.review_json);
    let review = strict_review_json(&review_bytes).unwrap();
    let expected = match profile {
        NativeProducerProfile::MaximumNoChange => (6, 105_000, 15_000, 120_000, 3),
        NativeProducerProfile::V5ExternalSapling => (5, 10_000, 20_000, 30_000, 2),
        NativeProducerProfile::V5OwnedInternalSapling => (5, 0, 20_000, 20_000, 2),
    };
    assert_eq!(review.transaction_version, expected.0);
    assert_eq!(review.external_payment_zat, expected.1);
    assert_eq!(review.fee_zat, expected.2);
    assert_eq!(review.external_debit_zat, expected.3);
    assert_eq!(review.resource_usage.required_signatures, expected.4);

    let approved = seal_spend_begin(reviewed.binding);
    assert_eq!(approved.status, SealNativeStatus::Ok);
    assert_eq!(seal_spend_phase(approved.lease).phase, 6);
    let finished =
        unsafe { seal_vault_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
    assert_eq!(finished.status, SealNativeStatus::Ok);
    let response = copied_buffer(finished.response);
    match (profile, Message::decode(&response).unwrap()) {
        (NativeProducerProfile::MaximumNoChange, Message::SigningResponse(_)) => {}
        (
            NativeProducerProfile::V5ExternalSapling
            | NativeProducerProfile::V5OwnedInternalSapling,
            Message::ContextSigningResponse(_),
        ) => {}
        _ => panic!("native response kind differs from request profile"),
    }
    let verified = verify_response(profile, &response).unwrap();
    assert_eq!(
        verified.signature_count,
        usize::try_from(expected.4).unwrap()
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
    if SIGNER_NETWORK != NetworkId::Testnet {
        reset_process_owner_for_test();
        for profile in NativeProducerProfile::ALL {
            let message = Message::decode(profile.request_bytes()).unwrap();
            let begun = seal_spend_scan_begin();
            assert_eq!(begun.status, SealNativeStatus::Ok);
            let mut terminal = SealNativeStatus::Pending;
            for fragment in encode_ur_fragments(&message).unwrap() {
                terminal = unsafe {
                    seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
                };
            }
            assert_eq!(terminal, SealNativeStatus::InvalidInput);
            reset_process_owner_for_test();
        }
        return;
    }

    for profile in NativeProducerProfile::ALL {
        let completed = run_flow(profile);
        let displayed = unsafe {
            seal_spend_render_response(
                completed.lease,
                completed.response.as_ptr(),
                completed.response.len(),
            )
        };
        assert_eq!(displayed.status, SealNativeStatus::Ok);
        assert!(!copied_buffer(displayed.display).is_empty());
        assert_eq!(seal_spend_abort(completed.lease), SealNativeStatus::Ok);
        assert_eq!(
            seal_spend_abort(completed.lease),
            SealNativeStatus::InvalidLease
        );
        assert_eq!(
            seal_spend_status(completed.lease),
            SealNativeStatus::InvalidLease
        );
    }
}

#[test]
fn actual_native_flow_rejects_binding_payload_and_response_substitution() {
    let _process_owner = lock_process_owner_for_test();
    if SIGNER_NETWORK != NetworkId::Testnet {
        return;
    }

    reset_process_owner_for_test();
    let material = public_vault_material().unwrap();
    let payload = material.protected_payload().unwrap();
    let reviewed = scan_to_review(NativeProducerProfile::MaximumNoChange, payload.as_slice());
    unsafe { seal_mobile_free(reviewed.review_json) };
    let mut changed = reviewed.binding;
    changed.review_hash[0] ^= 1;
    assert_eq!(
        seal_spend_begin(changed).status,
        SealNativeStatus::BindingMismatch
    );
    assert_eq!(
        seal_spend_begin(reviewed.binding).status,
        SealNativeStatus::InvalidHandle
    );
    reset_process_owner_for_test();

    let reviewed = scan_to_review(NativeProducerProfile::MaximumNoChange, payload.as_slice());
    unsafe { seal_mobile_free(reviewed.review_json) };
    let approved = seal_spend_begin(reviewed.binding);
    assert_eq!(approved.status, SealNativeStatus::Ok);
    let mut foreign_payload = payload.to_vec();
    foreign_payload[0] ^= 1;
    let rejected = unsafe {
        seal_vault_spend_finish(
            approved.lease,
            foreign_payload.as_ptr(),
            foreign_payload.len(),
        )
    };
    assert_eq!(rejected.status, SealNativeStatus::InvalidInput);
    assert_eq!(
        seal_spend_status(approved.lease),
        SealNativeStatus::InvalidLease
    );

    let completed = run_flow(NativeProducerProfile::V5ExternalSapling);
    assert_eq!(seal_spend_abort(completed.lease), SealNativeStatus::Ok);
    let other = run_flow(NativeProducerProfile::V5OwnedInternalSapling);
    let wrong = unsafe {
        seal_spend_render_response(
            other.lease,
            completed.response.as_ptr(),
            completed.response.len(),
        )
    };
    assert_eq!(wrong.status, SealNativeStatus::BindingMismatch);
    assert_eq!(seal_spend_abort(other.lease), SealNativeStatus::Ok);
}

fn corpus_material() -> seal_core::native_vault::VaultMaterial {
    let mut words = [0_u16; seal_core::native_vault::WORD_COUNT];
    words[23] = 102;
    let draft =
        seal_core::native_vault::VaultDraft::restore_for_network(&words, SIGNER_NETWORK).unwrap();
    let answers = draft
        .confirmation_positions()
        .map(|position| words[position as usize]);
    draft.confirm(answers.as_slice()).unwrap()
}

fn current_corpus_cases() -> impl Iterator<Item = NativeCorpusCase> {
    NativeCorpusCase::ALL
        .into_iter()
        .filter(|case| case.network() == SIGNER_NETWORK)
}

fn scan_corpus_to_review(
    case: NativeCorpusCase,
    payload: &[u8],
) -> (SealNativeToken, SealSpendReviewResult) {
    crate::install_viewing_for_test(payload);
    let message = Message::decode(case.request_bytes()).unwrap();
    let begun = seal_spend_scan_begin();
    assert_eq!(begun.status, SealNativeStatus::Ok, "{}", case.label());
    let mut terminal = SealNativeStatus::Pending;
    for fragment in encode_ur_fragments(&message).unwrap() {
        terminal = unsafe {
            seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
        };
    }
    assert_eq!(terminal, SealNativeStatus::Ok, "{}", case.label());
    assert_eq!(seal_spend_phase(begun.handle).phase, 2, "{}", case.label());
    assert_eq!(
        seal_spend_camera_stopped(begun.handle),
        SealNativeStatus::Ok,
        "{}",
        case.label()
    );
    assert_eq!(seal_spend_phase(begun.handle).phase, 3, "{}", case.label());
    let reviewed = seal_vault_spend_review(begun.handle);
    assert_eq!(reviewed.status, SealNativeStatus::Ok, "{}", case.label());
    assert_eq!(seal_spend_phase(begun.handle).phase, 5, "{}", case.label());
    (begun.handle, reviewed)
}

fn run_corpus_flow(case: NativeCorpusCase) {
    reset_process_owner_for_test();
    let material = corpus_material();
    let payload = material.protected_payload().unwrap();

    crate::install_viewing_for_test(payload.as_slice());
    let exported = unsafe { seal_vault_export_pairing_context(payload.as_ptr(), payload.len()) };
    assert_eq!(exported.status, SealNativeStatus::Ok, "{}", case.label());
    let pairing = copied_buffer(exported.response);
    assert_pairing_extends_frozen_schema2(&pairing, case.pairing_bytes());
    let pairing_display =
        unsafe { seal_vault_render_pairing_context(pairing.as_ptr(), pairing.len()) };
    assert_eq!(
        pairing_display.status,
        SealNativeStatus::Ok,
        "{}",
        case.label()
    );
    assert!(!copied_buffer(pairing_display.display).is_empty());

    let (_, reviewed) = scan_corpus_to_review(case, payload.as_slice());
    assert_eq!(std::mem::size_of::<SealSpendBinding>(), 224);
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

    let approved = seal_spend_begin(reviewed.binding);
    assert_eq!(approved.status, SealNativeStatus::Ok, "{}", case.label());
    assert_eq!(
        seal_spend_begin(reviewed.binding).status,
        SealNativeStatus::InvalidHandle,
        "{}",
        case.label()
    );
    assert_eq!(
        seal_spend_phase(approved.lease).phase,
        6,
        "{}",
        case.label()
    );
    let finished =
        unsafe { seal_vault_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
    assert_eq!(finished.status, SealNativeStatus::Ok, "{}", case.label());
    assert_eq!(
        seal_spend_phase(approved.lease).phase,
        8,
        "{}",
        case.label()
    );
    let response_bytes = copied_buffer(finished.response);
    let replay =
        unsafe { seal_vault_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
    assert_eq!(
        replay.status,
        SealNativeStatus::InvalidLease,
        "{}",
        case.label()
    );

    assert_eq!(
        verify_case_response(case, &response_bytes).unwrap(),
        expected.validated.required_signatures().len(),
        "{}",
        case.label()
    );
    let response = Message::decode(&response_bytes).unwrap();
    let signatures = match (&expected.request, response) {
        (NativeCorpusRequest::Legacy(request), Message::SigningResponse(response)) => {
            response
                .verify_binding(request, *expected.validated.review_hash())
                .unwrap();
            response.signatures
        }
        (NativeCorpusRequest::Context(request), Message::ContextSigningResponse(response)) => {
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
            seal_core::spend_v2::ReviewPoolV2::Orchard => seal_protocol::PoolId::Orchard,
            seal_core::spend_v2::ReviewPoolV2::Ironwood => seal_protocol::PoolId::Ironwood,
            _ => panic!("unsupported required signature pool"),
        };
        assert_eq!(
            (signature.pool, signature.action_index),
            (expected_pool, required.action_index)
        );
    }

    let displayed = unsafe {
        seal_spend_render_response(
            approved.lease,
            response_bytes.as_ptr(),
            response_bytes.len(),
        )
    };
    assert_eq!(displayed.status, SealNativeStatus::Ok, "{}", case.label());
    assert!(!copied_buffer(displayed.display).is_empty());
    assert_eq!(seal_spend_abort(approved.lease), SealNativeStatus::Ok);
    assert_eq!(
        seal_spend_status(approved.lease),
        SealNativeStatus::InvalidLease
    );
}

#[test]
fn immutable_native_corpus_completes_the_mobile_one_use_signing_boundary() {
    let _process_owner = lock_process_owner_for_test();
    let cases = current_corpus_cases().collect::<Vec<_>>();
    assert_eq!(
        cases.len(),
        if SIGNER_NETWORK == NetworkId::Mainnet {
            5
        } else {
            3
        }
    );
    for case in cases {
        run_corpus_flow(case);
    }
}

#[test]
fn opposite_network_corpus_never_reaches_protected_review() {
    let _process_owner = lock_process_owner_for_test();
    for case in NativeCorpusCase::ALL
        .into_iter()
        .filter(|case| case.network() != SIGNER_NETWORK)
    {
        reset_process_owner_for_test();
        let message = Message::decode(case.request_bytes()).unwrap();
        let begun = seal_spend_scan_begin();
        assert_eq!(begun.status, SealNativeStatus::Ok);
        let mut terminal = SealNativeStatus::Pending;
        for fragment in encode_ur_fragments(&message).unwrap() {
            terminal = unsafe {
                seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
            };
        }
        assert_eq!(terminal, SealNativeStatus::InvalidInput, "{}", case.label());
        assert_eq!(
            seal_spend_phase(begun.handle).status,
            SealNativeStatus::InvalidHandle
        );
    }
}
