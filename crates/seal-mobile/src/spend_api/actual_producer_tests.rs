use super::*;
use seal_protocol::{Message, NetworkId, encode_ur_fragments};
use seal_test_host::native_producer_spend_fixture::{
    NativeProducerProfile, public_vault_material, verify_response,
};

static TEST_OWNER: std::sync::Mutex<()> = std::sync::Mutex::new(());

struct CompletedFlow {
    lease: SealNativeToken,
    response: Vec<u8>,
}

fn reset_owner() {
    native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();
}

fn copied_buffer(buffer: SealMobileBuffer) -> Vec<u8> {
    let bytes = unsafe { std::slice::from_raw_parts(buffer.data, buffer.len).to_vec() };
    unsafe { seal_mobile_free(buffer) };
    bytes
}

fn assert_pairing_export(profile: NativeProducerProfile, payload: &[u8]) {
    let exported = unsafe { seal_vault_export_pairing_context(payload.as_ptr(), payload.len()) };
    assert_eq!(exported.status, SealNativeStatus::Ok);
    let bytes = copied_buffer(exported.response);
    assert_eq!(bytes, profile.pairing_bytes());
    let rendered = unsafe { seal_vault_render_pairing_context(bytes.as_ptr(), bytes.len()) };
    assert_eq!(rendered.status, SealNativeStatus::Ok);
    assert!(!copied_buffer(rendered.display).is_empty());
}

fn scan_to_review(profile: NativeProducerProfile, payload: &[u8]) -> SealSpendReviewResult {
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
    let premature =
        unsafe { seal_vault_spend_review(begun.handle, payload.as_ptr(), payload.len()) };
    assert_eq!(premature.status, SealNativeStatus::InvalidHandle);
    assert_eq!(
        seal_spend_camera_stopped(begun.handle),
        SealNativeStatus::Ok
    );
    assert_eq!(seal_spend_phase(begun.handle).phase, 3);
    let reviewed =
        unsafe { seal_vault_spend_review(begun.handle, payload.as_ptr(), payload.len()) };
    assert_eq!(reviewed.status, SealNativeStatus::Ok);
    reviewed
}

fn run_flow(profile: NativeProducerProfile) -> CompletedFlow {
    reset_owner();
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
    let _test_owner = TEST_OWNER.lock().unwrap();
    if SIGNER_NETWORK != NetworkId::Testnet {
        reset_owner();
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
            reset_owner();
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
    let _test_owner = TEST_OWNER.lock().unwrap();
    if SIGNER_NETWORK != NetworkId::Testnet {
        return;
    }

    reset_owner();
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
    reset_owner();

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
