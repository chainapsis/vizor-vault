use super::*;
use crate::SessionState;
use crate::round_api::NOW_MS;
use std::mem::{align_of, offset_of, size_of};
use vizor_vault_protocol::signing_limits;

#[test]
fn closed_round_factory_uses_compiled_policy_and_finite_current_caps() {
    assert_eq!(signing_limits::MEMBERS, 64);
    assert_eq!(signing_limits::FACTS, 5_120);
    assert_eq!(signing_limits::SIGNATURES, 817);
    assert_eq!(closed_round_limits().unwrap().max_review_bytes(), 2_787_347);
    assert_eq!(signing_limits::MAX_PLAN_ORIGINALS, 64);

    let _guard = crate::global_c_abi_test_guard();
    let unavailable = vault_custody_round_scan_begin();
    assert_eq!(unavailable.status, VaultNativeStatus::ViewingUnavailable);
    assert_eq!(unavailable.scan.bytes, [0; 32]);
    assert_eq!(unavailable.unique_fragments, 0);
    assert_eq!(unavailable.expected_fragments, 0);

    assert_eq!(unavailable.frame_state, 0);

    let (existing, _) = round_api::intake_tests::abi_begin_and_fragments();
    assert_eq!(
        vault_round_cancel_intake(token_from_scan(existing.scan)),
        VaultNativeStatus::Ok
    );
    let begun = vault_custody_round_scan_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_ne!(begun.scan.bytes, [0; 32]);
    assert_eq!(begun.unique_fragments, 0);
    assert_eq!(begun.expected_fragments, 0);

    assert_eq!(begun.frame_state, 0);
    assert_eq!(vault_round_cancel_intake(begun.scan), VaultNativeStatus::Ok);
}

#[test]
fn result_layouts_are_fixed_and_failure_payloads_are_zero() {
    assert_eq!(align_of::<VaultRoundScanResult>(), align_of::<u32>());
    assert_eq!(offset_of!(VaultRoundScanResult, status), 0);
    assert_eq!(offset_of!(VaultRoundScanResult, scan), 4);
    assert_eq!(offset_of!(VaultRoundScanResult, unique_fragments), 36);
    assert_eq!(offset_of!(VaultRoundScanResult, expected_fragments), 40);
    assert_eq!(offset_of!(VaultRoundScanResult, frame_state), 44);
    assert_eq!(offset_of!(VaultRoundScanResult, frame_reply), 48);
    assert_eq!(size_of::<VaultRoundScanResult>(), 52);

    assert_eq!(align_of::<VaultRoundScanStatusResult>(), align_of::<u32>());
    assert_eq!(offset_of!(VaultRoundScanStatusResult, status), 0);
    assert_eq!(offset_of!(VaultRoundScanStatusResult, phase), 4);
    assert_eq!(offset_of!(VaultRoundScanStatusResult, unique_fragments), 8);
    assert_eq!(
        offset_of!(VaultRoundScanStatusResult, expected_fragments),
        12
    );
    assert_eq!(size_of::<VaultRoundScanStatusResult>(), 16);

    assert_eq!(align_of::<VaultRoundHiddenResult>(), align_of::<u32>());
    assert_eq!(offset_of!(VaultRoundHiddenResult, status), 0);
    assert_eq!(offset_of!(VaultRoundHiddenResult, hidden), 4);
    assert_eq!(size_of::<VaultRoundHiddenResult>(), 36);

    assert_eq!(
        align_of::<VaultRoundHiddenAcknowledgeResult>(),
        align_of::<u32>()
    );
    assert_eq!(offset_of!(VaultRoundHiddenAcknowledgeResult, status), 0);
    assert_eq!(offset_of!(VaultRoundHiddenAcknowledgeResult, outcome), 4);
    assert_eq!(offset_of!(VaultRoundHiddenAcknowledgeResult, review), 8);
    assert_eq!(
        offset_of!(VaultRoundHiddenAcknowledgeResult, request_retire),
        40
    );
    assert_eq!(
        offset_of!(VaultRoundHiddenAcknowledgeResult, terminal_cancel),
        72
    );
    assert_eq!(offset_of!(VaultRoundHiddenAcknowledgeResult, response), 104);
    assert_eq!(size_of::<VaultRoundHiddenAcknowledgeResult>(), 168);

    assert_eq!(align_of::<VaultRoundReviewResult>(), align_of::<usize>());
    assert_eq!(offset_of!(VaultRoundReviewResult, status), 0);
    assert_eq!(offset_of!(VaultRoundReviewResult, review), 4);
    assert_eq!(offset_of!(VaultRoundReviewResult, review_binding), 36);
    assert_eq!(size_of::<VaultRoundReviewResult>(), 88);
    assert_eq!(offset_of!(VaultRoundReviewResult, review_json), 72);

    assert_eq!(align_of::<VaultRoundLeaseResult>(), align_of::<u32>());
    assert_eq!(offset_of!(VaultRoundLeaseResult, status), 0);
    assert_eq!(offset_of!(VaultRoundLeaseResult, lease), 4);

    assert_eq!(size_of::<VaultRoundLeaseResult>(), 36);
    assert_eq!(align_of::<VaultRoundResponseHandle>(), 1);
    assert_eq!(offset_of!(VaultRoundResponseHandle, display), 0);
    assert_eq!(offset_of!(VaultRoundResponseHandle, acknowledgement), 32);
    assert_eq!(size_of::<VaultRoundResponseHandle>(), 64);
    assert_eq!(align_of::<VaultRoundResponseResult>(), align_of::<u32>());
    assert_eq!(offset_of!(VaultRoundResponseResult, status), 0);
    assert_eq!(offset_of!(VaultRoundResponseResult, response), 4);
    assert_eq!(size_of::<VaultRoundResponseResult>(), 68);
    assert_eq!(align_of::<VaultRoundDisplayResult>(), align_of::<usize>());
    assert_eq!(offset_of!(VaultRoundDisplayResult, status), 0);
    assert_eq!(offset_of!(VaultRoundDisplayResult, metadata_json), 8);
    assert_eq!(size_of::<VaultRoundDisplayResult>(), 24);
    assert_eq!(align_of::<VaultRoundFrameResult>(), align_of::<usize>());
    assert_eq!(offset_of!(VaultRoundFrameResult, status), 0);
    assert_eq!(offset_of!(VaultRoundFrameResult, modules), 8);
    assert_eq!(offset_of!(VaultRoundFrameResult, index), 24);
    assert_eq!(offset_of!(VaultRoundFrameResult, frame_count), 28);
    assert_eq!(offset_of!(VaultRoundFrameResult, side), 32);
    assert_eq!(size_of::<VaultRoundFrameResult>(), 40);
    assert_eq!(align_of::<VaultRoundDeliveryResult>(), align_of::<u32>());
    assert_eq!(offset_of!(VaultRoundDeliveryResult, status), 0);
    assert_eq!(offset_of!(VaultRoundDeliveryResult, delivery_state), 4);
    assert_eq!(size_of::<VaultRoundDeliveryResult>(), 8);

    let scan = VaultRoundScanResult::error(VaultNativeStatus::InvalidHandle);
    assert_eq!(scan.scan.bytes, [0; 32]);
    assert_eq!(scan.unique_fragments, 0);
    assert_eq!(scan.expected_fragments, 0);

    assert_eq!(scan.frame_state, 0);
    let status = VaultRoundScanStatusResult::error(VaultNativeStatus::InvalidHandle);
    assert_eq!(status.phase, 0);
    assert_eq!(status.unique_fragments, 0);
    assert_eq!(status.expected_fragments, 0);

    let hidden = VaultRoundHiddenResult::error(VaultNativeStatus::InvalidHandle);
    assert_eq!(hidden.hidden.bytes, [0; 32]);

    let begin = VaultRoundHiddenAcknowledgeResult::error(VaultNativeStatus::InvalidHandle);
    assert_eq!(begin.outcome, 0);
    assert_eq!(begin.review.bytes, [0; 32]);
    assert_eq!(begin.request_retire.bytes, [0; 32]);
    assert_eq!(begin.terminal_cancel.bytes, [0; 32]);
    assert_eq!(begin.response.display.bytes, [0; 32]);
    assert_eq!(begin.response.acknowledgement.bytes, [0; 32]);

    let review = VaultRoundReviewResult::error(VaultNativeStatus::InvalidHandle);
    assert_eq!(review.review.bytes, [0; 32]);
    assert_eq!(review.review_binding, [0; 32]);
    assert!(review.review_json.data.is_null());
    assert_eq!(review.review_json.len, 0);

    let lease = VaultRoundLeaseResult::error(VaultNativeStatus::InvalidInput);
    assert_eq!(lease.lease.bytes, [0; 32]);

    let response = VaultRoundResponseResult::error(VaultNativeStatus::InvalidInput);
    assert_eq!(response.response.display.bytes, [0; 32]);
    assert_eq!(response.response.acknowledgement.bytes, [0; 32]);

    let display = VaultRoundDisplayResult::error(VaultNativeStatus::InvalidInput);
    assert!(display.metadata_json.data.is_null());
    assert_eq!(display.metadata_json.len, 0);

    let frame = VaultRoundFrameResult::error(VaultNativeStatus::InvalidInput);
    assert!(frame.modules.data.is_null());
    assert_eq!(frame.modules.len, 0);
    assert_eq!(frame.index, 0);
    assert_eq!(frame.frame_count, 0);
    assert_eq!(frame.side, 0);

    let delivery = VaultRoundDeliveryResult::error(VaultNativeStatus::InvalidInput);
    assert_eq!(delivery.delivery_state, 0);
}

#[test]
fn public_header_matches_all_round_result_fields_and_prototypes() {
    let compact = include_str!("../../include/vault_mobile.h")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    for declaration in [
        "typedef struct VaultRoundScanResult { uint32_t status; VaultNativeToken scan; uint32_t unique_fragments; uint32_t expected_fragments; uint32_t frame_state; /* 0 ordinary begin, 1 incomplete, 2 duplicate, 3 request ready, 4 final replay-or-replacement begin */ uint32_t frame_reply; /* VAULT_CAMERA_FRAME_* for a frame call, 0 for begin/adopt */ } VaultRoundScanResult;",
        "typedef struct VaultRoundScanStatusResult { uint32_t status; uint32_t phase; /* 1 collecting, 2 receiving, 3 camera stop, 4 hidden ack, 5 preparing */ uint32_t unique_fragments; uint32_t expected_fragments; } VaultRoundScanStatusResult;",
        "typedef struct VaultRoundHiddenResult { uint32_t status; VaultNativeToken hidden; } VaultRoundHiddenResult;",
        "typedef struct VaultRoundHiddenAcknowledgeResult { uint32_t status; uint32_t outcome; /* 1 reviewed, 2 replay, 3 reviewed replacement */ VaultNativeToken review; VaultNativeToken request_retire; VaultNativeToken terminal_cancel; VaultRoundResponseHandle response; } VaultRoundHiddenAcknowledgeResult;",
        "typedef struct VaultRoundReviewResult { uint32_t status; VaultNativeToken review; uint8_t review_binding[32]; VaultMobileBuffer review_json; } VaultRoundReviewResult;",
        "typedef struct VaultRoundLeaseResult { uint32_t status; VaultNativeToken lease; } VaultRoundLeaseResult;",
        "typedef struct VaultRoundResponseHandle { VaultNativeToken display; VaultNativeToken acknowledgement; } VaultRoundResponseHandle;",
        "typedef struct VaultRoundResponseResult { uint32_t status; VaultRoundResponseHandle response; } VaultRoundResponseResult;",
        "typedef struct VaultRoundDisplayResult { uint32_t status; VaultMobileBuffer metadata_json; } VaultRoundDisplayResult;",
        "typedef struct VaultRoundFrameResult { uint32_t status; VaultMobileBuffer modules; /* row-major MSB-first bits, zero padding */ uint32_t index; uint32_t frame_count; uint32_t side; } VaultRoundFrameResult;",
        "typedef struct VaultRoundDeliveryResult { uint32_t status; uint32_t delivery_state; /* 4 lost */ } VaultRoundDeliveryResult;",
        "VaultRoundScanResult vault_custody_round_scan_begin(void);",
        "VaultRoundScanResult vault_round_scan_frame(VaultNativeToken scan, const uint8_t *fragment, size_t len);",
        "VaultRoundScanStatusResult vault_round_scan_status(VaultNativeToken scan);",
        "VaultRoundHiddenAcknowledgeResult vault_round_acknowledge_hidden(VaultNativeToken hidden);",
        "uint32_t vault_round_cancel_intake(VaultNativeToken scan);",
        "VaultRoundReviewResult vault_custody_round_review(VaultNativeToken review);",
        "VaultRoundLeaseResult vault_round_approve(VaultNativeToken review, const uint8_t *observed_binding, size_t observed_len, uint64_t now_ms);",
        "VaultRoundResponseResult vault_custody_round_finish(VaultNativeToken lease, const uint8_t *protected_record, size_t len, uint64_t now_ms);",
        "VaultRoundDisplayResult vault_round_redisplay(VaultRoundResponseHandle response, uint64_t now_ms);",
        "VaultRoundFrameResult vault_round_response_frame(VaultRoundResponseHandle response, uint32_t index);",
        "VaultRoundDeliveryResult vault_round_mark_delivery_lost(VaultRoundResponseHandle response);",
        "uint32_t vault_round_conceal_request(VaultNativeToken request_retire);",
        "uint32_t vault_round_terminal_cancel(VaultNativeToken terminal_cancel);",
        "uint32_t vault_unified_scan_adopt_address(uint64_t ticket);",
        "VaultRoundScanResult vault_unified_scan_adopt_round(uint64_t ticket);",
    ] {
        assert!(
            compact.contains(declaration),
            "missing header declaration: {declaration}"
        );
    }
}

fn token_from_scan(scan: round_api::RoundScanHandle) -> VaultNativeToken {
    scan.into_token()
}

fn adopt_first(fragment: &[u8]) -> VaultRoundScanResult {
    let ticket = crate::viewing_api::unified_flow::test_begin_unified(Some(fragment));
    crate::viewing_api::unified_flow::test_adopt_round(ticket)
}

fn unified_ticket_after_fragment(fragment: &[u8]) -> (u64, crate::VaultLifecycleResult) {
    let ticket = crate::viewing_api::unified_flow::test_begin_unified(None);
    // SAFETY: The owned fragment remains readable for this call.
    let result = unsafe { crate::vault_flow_fragment(ticket, fragment.as_ptr(), fragment.len()) };
    (ticket, result)
}

#[test]
fn unified_round_adoption_replays_first_fragment_once_without_camera_ack() {
    let _guard = crate::global_c_abi_test_guard();
    let fragments = round_api::intake_tests::abi_unified_fragments(80);
    assert!(fragments.len() > 1);
    let first = adopt_first(&fragments[0]);
    assert_eq!(first.status, VaultNativeStatus::Pending);
    assert_eq!(first.frame_state, FRAME_INCOMPLETE);
    assert_eq!(first.frame_reply, 0);
    assert_ne!(first.scan.bytes, [0; 32]);
    let status = vault_round_scan_status(first.scan.clone());
    assert_eq!(status.status, VaultNativeStatus::Ok);
    assert_eq!(status.phase, 1);
    let duplicate = unsafe {
        vault_round_scan_frame(
            first.scan.clone(),
            fragments[0].as_ptr(),
            fragments[0].len(),
        )
    };
    assert_eq!(duplicate.status, VaultNativeStatus::Pending);
    assert_eq!(duplicate.frame_state, FRAME_DUPLICATE);
    assert_eq!(duplicate.unique_fragments, first.unique_fragments);
    for fragment in &fragments[1..] {
        // SAFETY: Each owned string remains readable for this call.
        let _ = unsafe {
            vault_round_scan_frame(first.scan.clone(), fragment.as_ptr(), fragment.len())
        };
    }
    let ready = vault_round_scan_status(first.scan.clone());
    assert_eq!(ready.status, VaultNativeStatus::Ok);
    assert_eq!(ready.phase, 3);
    assert_eq!(vault_round_cancel_intake(first.scan), VaultNativeStatus::Ok);
}

#[test]
fn unified_one_frame_adoption_returns_ready_without_fabricating_stop_receipts() {
    let _guard = crate::global_c_abi_test_guard();
    let fragment = round_api::intake_tests::abi_unified_single_fragment();
    let adopted = adopt_first(&fragment);
    assert_eq!(adopted.status, VaultNativeStatus::Ok);
    assert_eq!(adopted.frame_state, FRAME_READY);
    assert_eq!(adopted.frame_reply, 0);
    assert_eq!(
        (adopted.unique_fragments, adopted.expected_fragments),
        (1, 1)
    );
    let status = vault_round_scan_status(adopted.scan.clone());
    assert_eq!(status.status, VaultNativeStatus::Ok);
    assert_eq!(status.phase, 3);
    assert_eq!(
        vault_round_cancel_intake(adopted.scan),
        VaultNativeStatus::Ok
    );
}

#[test]
fn unified_round_replay_failures_retire_hidden_fresh_token_before_return() {
    use vizor_vault_protocol::{Message, QrFrameEncoder};

    let _guard = crate::global_c_abi_test_guard();
    let _ = round_api::intake_tests::abi_unified_fragments(80); // Install the selected account.
    // A non-request QR closes the unified flow at classification; no round
    // owner is created and a fresh flow remains available afterwards.
    let (ticket, _) = unified_ticket_after_fragment(&[8, 1, 16, 5][..]);
    assert_eq!(
        crate::vault_unified_flow_snapshot(ticket).phase,
        crate::viewing_api::unified_flow::UNIFIED_PHASE_CLOSING
    );
    assert_eq!(
        crate::vault_unified_flow_snapshot(ticket).refusal,
        VaultNativeStatus::UnsupportedRequest as u32
    );
    assert_eq!(
        crate::vault_unified_scan_adopt_round(ticket).status,
        VaultNativeStatus::InvalidHandle
    );
    crate::viewing_api::unified_flow::test_cancel_and_end(ticket);

    let account = Message::decode_for_kind(
        vizor_vault_protocol::MessageKind::Account,
        &crate::current_account::encoded(include_bytes!(
            "../../../../fixtures/native-vault/account-export.pb"
        )),
    )
    .unwrap();
    let mut encoder = QrFrameEncoder::new(&account, 400).unwrap();
    assert_eq!(encoder.fragment_count(), 1);
    let account_fragment = encoder.next_frame().unwrap();
    let (ticket, _) = unified_ticket_after_fragment(&account_fragment);
    assert_eq!(
        crate::vault_unified_flow_snapshot(ticket).refusal,
        VaultNativeStatus::UnsupportedRequest as u32
    );
    assert_eq!(
        crate::vault_unified_scan_adopt_round(ticket).status,
        VaultNativeStatus::InvalidHandle
    );
    crate::viewing_api::unified_flow::test_cancel_and_end(ticket);

    // A structurally valid request whose expected-part count exceeds the
    // closed round limit fails during replay and returns no fresh token.
    let over: serde_json::Value = serde_json::from_slice(include_bytes!(
        "../../../../fixtures/hash-domains-v1/source-part-boundary/over-source-limit/frames.json"
    ))
    .unwrap();
    let resource_fragment: Vec<u8> = serde_json::from_value(over["frames"][0].clone()).unwrap();
    let ticket = crate::viewing_api::unified_flow::test_begin_unified(Some(&resource_fragment));
    let resource = crate::viewing_api::unified_flow::test_adopt_round(ticket);
    assert_eq!(resource.status, VaultNativeStatus::ResourceLimit);
    assert_eq!(resource.scan.bytes, [0; 32]);
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.scans.round.closing.is_none());
    assert_eq!(viewing.scans.round.worker_count(), 0);
    assert!(!viewing.scans.round.worker_faulted());
    drop(viewing);
    crate::viewing_api::unified_flow::test_fresh_flow_available();
}

#[test]
fn unified_round_pretransfer_rejections_preserve_neutral_and_cancellation_retires_it() {
    let _guard = crate::global_c_abi_test_guard();
    let valid = round_api::intake_tests::abi_unified_fragments(80);

    // Inputs that are not request candidates leave the neutral owner scanning
    // under guidance instead of transferring into the round.
    for ignored in ["unrelated", "plain-text"] {
        let (ticket, result) = unified_ticket_after_fragment(ignored.as_bytes());
        assert_eq!(result.status, VaultNativeStatus::Ok);
        let state = crate::vault_unified_flow_snapshot(ticket);
        assert!(
            state.phase == crate::viewing_api::unified_flow::UNIFIED_PHASE_SCANNING
                || state.phase == crate::viewing_api::unified_flow::UNIFIED_PHASE_CLOSING,
            "{ignored}: {state:?}"
        );
        if state.phase == crate::viewing_api::unified_flow::UNIFIED_PHASE_SCANNING {
            assert_eq!(
                crate::vault_unified_scan_adopt_round(ticket).status,
                VaultNativeStatus::InvalidHandle
            );
        }
        crate::viewing_api::unified_flow::test_cancel_and_end(ticket);
    }

    for unsupported in [&[8, 2, 16, 4][..], &[8, 1, 16, 127][..]] {
        let (ticket, _) = unified_ticket_after_fragment(unsupported);
        assert_eq!(
            crate::vault_unified_flow_snapshot(ticket).refusal,
            VaultNativeStatus::UnsupportedVersion as u32
        );
        assert_eq!(
            crate::vault_unified_scan_adopt_round(ticket).status,
            VaultNativeStatus::InvalidHandle
        );
        crate::viewing_api::unified_flow::test_cancel_and_end(ticket);
    }

    // Fragment pointer and length validation happen before classification.
    let ticket = crate::viewing_api::unified_flow::test_begin_unified(None);
    // SAFETY: A null pointer is rejected before any byte is read.
    let null = unsafe { crate::vault_flow_fragment(ticket, std::ptr::null(), 1) };
    assert_eq!((null.status, null.effects), (VaultNativeStatus::Ok, 0));
    // SAFETY: The length check rejects the oversized region before reading.
    let oversized = unsafe {
        crate::vault_flow_fragment(
            ticket,
            valid[0].as_ptr(),
            vizor_vault_protocol::MAX_QR_FRAME_BYTES + 1,
        )
    };
    assert_ne!(
        oversized.effects & crate::viewing_api::unified_flow::LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        0
    );
    assert_eq!(
        crate::vault_unified_flow_snapshot(ticket).refusal,
        VaultNativeStatus::ResourceLimit as u32
    );
    crate::viewing_api::unified_flow::test_cancel_and_end(ticket);

    // Cancellation releases the neutral session and refuses transfer.
    let cancelled = crate::viewing_api::unified_flow::test_begin_unified(None);
    let cancel = crate::vault_lifecycle_event(
        crate::viewing_api::unified_flow::LIFECYCLE_UNIFIED_CANCEL,
        3,
        crate::viewing_api::unified_flow::TEST_FRONT | crate::VAULT_FACT_DELIBERATE,
        cancelled,
    );
    assert_eq!(cancel.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_unified_scan_adopt_round(cancelled).status,
        VaultNativeStatus::InvalidHandle
    );
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    crate::viewing_api::unified_flow::test_cancel_and_end(cancelled);
    crate::viewing_api::unified_flow::test_fresh_flow_available();
}

fn c_begin_to_review(nonfinal: bool) -> (VaultRoundHiddenAcknowledgeResult, Vec<u8>) {
    let (begun, fragments, record) = if nonfinal {
        round_api::intake_tests::abi_begin_nonfinal_fragments_and_record()
    } else {
        round_api::intake_tests::abi_begin_fragments_and_record()
    };
    let scan = token_from_scan(begun.scan);
    for fragment in fragments {
        // SAFETY: the owned string is readable for this call.
        let _ = unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
    }
    let hidden = crate::round_camera_stopped_test(scan);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let begun = vault_round_acknowledge_hidden(hidden.hidden);
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(begun.outcome, 1);
    (begun, record)
}

#[test]
fn c_round_intake_copies_review_and_keeps_retirement_capabilities_distinct() {
    let _guard = crate::global_c_abi_test_guard();
    let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
    let scan = token_from_scan(begun.scan);
    let collecting = vault_round_scan_status(scan.clone());
    assert_eq!(collecting.status, VaultNativeStatus::Ok);
    assert_eq!(collecting.phase, 1);
    assert_eq!(
        (collecting.unique_fragments, collecting.expected_fragments),
        (0, 0)
    );
    let wrong_phase = vault_round_acknowledge_hidden(scan.clone());
    assert_eq!(wrong_phase.status, VaultNativeStatus::Pending);
    assert_eq!(wrong_phase.review.bytes, [0; 32]);
    for (index, fragment) in fragments.iter().enumerate() {
        // SAFETY: the string remains readable for this call.
        let result =
            unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
        if index + 1 == fragments.len() {
            assert_eq!(result.status, VaultNativeStatus::Ok);
            assert_eq!(result.frame_state, FRAME_READY);
        } else {
            assert_eq!(result.status, VaultNativeStatus::Pending);
            assert_eq!(result.frame_state, FRAME_INCOMPLETE);
        }
        assert!(result.unique_fragments > 0);
        assert!(result.expected_fragments > 0);
        if index == 0 && fragments.len() > 1 {
            // SAFETY: the string remains readable for this call.
            let duplicate =
                unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
            assert_eq!(duplicate.status, VaultNativeStatus::Pending);
            assert_eq!(duplicate.frame_state, FRAME_DUPLICATE);
            assert_eq!(duplicate.unique_fragments, result.unique_fragments);
        }
    }
    let decoded = vault_round_scan_status(scan.clone());
    assert_eq!(decoded.status, VaultNativeStatus::Ok);
    assert_eq!(decoded.phase, 3);
    let hidden = crate::round_camera_stopped_test(scan);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);

    let begun = vault_round_acknowledge_hidden(hidden.hidden);
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_ne!(begun.request_retire.bytes, begun.terminal_cancel.bytes);

    let copied = vault_custody_round_review(begun.review);
    assert_eq!(copied.status, VaultNativeStatus::Ok);
    assert!(!copied.review_json.data.is_null());
    assert!(copied.review_json.len > 0);
    assert_ne!(copied.review_binding, [0; 32]);
    // SAFETY: ownership of this exact Rust allocation is released once.
    unsafe { crate::vault_mobile_free(copied.review_json) };

    assert_eq!(
        vault_round_terminal_cancel(begun.request_retire),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        vault_round_conceal_request(begun.terminal_cancel.clone()),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        vault_round_terminal_cancel(begun.terminal_cancel),
        VaultNativeStatus::Ok
    );
}

#[test]
fn c_round_review_copy_failure_is_empty_and_retryable() {
    let _guard = crate::global_c_abi_test_guard();
    let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
    let scan = token_from_scan(begun.scan);
    for fragment in &fragments {
        // SAFETY: the string remains readable for this call.
        let _ = unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
    }
    let hidden = crate::round_camera_stopped_test(scan);
    let begun = vault_round_acknowledge_hidden(hidden.hidden);
    FAIL_REVIEW_COPY.with(|fault| fault.set(true));
    let failed = vault_custody_round_review(begun.review.clone());
    assert_eq!(failed.status, VaultNativeStatus::ResourceLimit);
    assert!(failed.review_json.data.is_null());
    assert_eq!(failed.review_json.len, 0);
    assert_eq!(failed.review_binding, [0; 32]);

    let retried = vault_custody_round_review(begun.review);
    assert_eq!(retried.status, VaultNativeStatus::Ok);
    // SAFETY: ownership of this exact Rust allocation is released once.
    unsafe { crate::vault_mobile_free(retried.review_json) };
    assert_eq!(
        vault_round_conceal_request(begun.request_retire),
        VaultNativeStatus::Ok
    );
}

#[test]
fn c_round_frame_rejects_pointer_length_and_non_frame_before_codec_with_zero_payload() {
    let bad = [0xff];
    for (result, expected_status) in [
        // SAFETY: null is rejected before dereference.
        (
            unsafe { vault_round_scan_frame(empty_token(), std::ptr::null(), 1) },
            VaultNativeStatus::InvalidInput,
        ),
        // SAFETY: non-null region is readable and zero is rejected before slicing.
        (
            unsafe { vault_round_scan_frame(empty_token(), bad.as_ptr(), 0) },
            VaultNativeStatus::InvalidInput,
        ),
        // SAFETY: the length cap is rejected before dereference.
        (
            unsafe { vault_round_scan_frame(empty_token(), bad.as_ptr(), MAX_QR_FRAME_BYTES + 1) },
            VaultNativeStatus::ResourceLimit,
        ),
        // SAFETY: the one-byte region is readable; it is not a protocol frame.
        (
            unsafe { vault_round_scan_frame(empty_token(), bad.as_ptr(), 1) },
            VaultNativeStatus::InvalidInput,
        ),
    ] {
        assert_eq!(result.status, expected_status);
        assert_eq!(result.scan.bytes, [0; 32]);
        assert_eq!(result.unique_fragments, 0);
        assert_eq!(result.expected_fragments, 0);

        assert_eq!(result.frame_state, 0);
    }
}

#[test]
fn c_round_status_after_cancellation_rejects_exact_intake_and_zeros_payload() {
    let _guard = crate::global_c_abi_test_guard();
    let (begun, _) = round_api::intake_tests::abi_begin_and_fragments();
    round_api::intake_tests::abi_cancel_collecting(begun.scan.clone());
    let expired = vault_round_scan_status(token_from_scan(begun.scan));
    assert_eq!(expired.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(expired.phase, 0);
    assert_eq!(expired.unique_fragments, 0);
    assert_eq!(expired.expected_fragments, 0);
}

#[test]
fn c_round_cancel_is_exact_and_stale_status_outputs_are_zero() {
    let _guard = crate::global_c_abi_test_guard();
    let (begun, _) = round_api::intake_tests::abi_begin_and_fragments();
    let scan = token_from_scan(begun.scan);
    let mut foreign = scan.clone();
    foreign.bytes[0] ^= 1;
    assert_eq!(
        vault_round_cancel_intake(foreign),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        vault_round_scan_status(scan.clone()).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_round_cancel_intake(scan.clone()),
        VaultNativeStatus::Ok
    );

    let stale = vault_round_scan_status(scan);
    assert_eq!(stale.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(stale.phase, 0);
    assert_eq!(stale.unique_fragments, 0);
    assert_eq!(stale.expected_fragments, 0);
}

#[test]
fn c_failed_hidden_and_begin_exports_zero_every_payload_field() {
    let _guard = crate::global_c_abi_test_guard();
    let hidden = crate::round_camera_stopped_test(empty_token());
    assert_eq!(hidden.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(hidden.hidden.bytes, [0; 32]);

    let begin = vault_round_acknowledge_hidden(empty_token());
    assert_eq!(begin.status, VaultNativeStatus::ViewingUnavailable);
    assert_eq!(begin.review.bytes, [0; 32]);
    assert_eq!(begin.request_retire.bytes, [0; 32]);
    assert_eq!(begin.terminal_cancel.bytes, [0; 32]);
}

#[test]
fn c_scan_status_maps_all_five_native_phases_with_committed_progress() {
    let _guard = crate::global_c_abi_test_guard();
    let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
    assert!(fragments.len() > 1);
    let scan = token_from_scan(begun.scan);
    let collecting = vault_round_scan_status(scan.clone());
    assert_eq!(collecting.phase, 1);
    assert_eq!(
        (collecting.unique_fragments, collecting.expected_fragments),
        (0, 0)
    );

    round_api::intake_tests::abi_arm_receive_pause();
    let first = fragments[0].clone();
    let worker_scan = scan.clone();
    let receiving_worker = std::thread::spawn(move || {
        // SAFETY: the thread-owned string remains readable for this call.
        unsafe { vault_round_scan_frame(worker_scan, first.as_ptr(), first.len()) }
    });
    round_api::intake_tests::abi_wait_receive_pause();
    let receiving = vault_round_scan_status(scan.clone());
    assert_eq!(receiving.phase, 2);
    assert_eq!(
        (receiving.unique_fragments, receiving.expected_fragments),
        (0, 0)
    );
    round_api::intake_tests::abi_release_receive_pause();
    let first = receiving_worker.join().unwrap();
    assert_eq!(first.status, VaultNativeStatus::Pending);

    for fragment in &fragments[1..] {
        // SAFETY: the borrowed string remains readable for this call.
        let _ = unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
    }
    let decoded = vault_round_scan_status(scan.clone());
    assert_eq!(decoded.phase, 3);
    assert!(decoded.unique_fragments > 1);
    assert!(decoded.expected_fragments > 1);

    let hidden = crate::round_camera_stopped_test(scan.clone());
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let awaiting_ack = vault_round_scan_status(scan.clone());
    assert_eq!(awaiting_ack.phase, 4);
    assert_eq!(awaiting_ack.unique_fragments, decoded.unique_fragments);
    assert_eq!(awaiting_ack.expected_fragments, decoded.expected_fragments);

    round_api::intake_tests::abi_arm_prepare_pause();
    let hidden_token = hidden.hidden;
    let preparing_worker = std::thread::spawn(move || vault_round_acknowledge_hidden(hidden_token));
    round_api::intake_tests::abi_wait_prepare_pause();
    let preparing = vault_round_scan_status(scan);
    assert_eq!(preparing.phase, 5);
    assert_eq!(preparing.unique_fragments, decoded.unique_fragments);
    assert_eq!(preparing.expected_fragments, decoded.expected_fragments);
    round_api::intake_tests::abi_release_prepare_pause();
    let begin = preparing_worker.join().unwrap();
    assert_eq!(begin.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_round_terminal_cancel(begin.terminal_cancel),
        VaultNativeStatus::Ok
    );
}

#[test]
fn an_address_check_never_acquires_spending_authority() {
    let _guard = crate::global_c_abi_test_guard();
    let (existing, _) = round_api::intake_tests::abi_begin_and_fragments();
    assert_eq!(
        vault_round_cancel_intake(token_from_scan(existing.scan)),
        VaultNativeStatus::Ok
    );
    let address = crate::address_api::address_scan_begin();
    assert_eq!(address.status, VaultNativeStatus::Ok);
    let binding = [0; 32];
    // SAFETY: the binding stays readable for its exact length during the call.
    let denied =
        unsafe { vault_round_approve(address.lease.clone(), binding.as_ptr(), 32, NOW_MS) };
    assert_eq!(denied.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(denied.lease.bytes, [0; 32]);
    assert_eq!(
        crate::vault_native_cancel_handle(address.lease),
        VaultNativeStatus::Ok
    );
}

#[test]
fn c_round_approval_finish_redisplay_and_final_ack_are_exact_and_retryable() {
    let _guard = crate::global_c_abi_test_guard();
    let (begun, record) = c_begin_to_review(false);
    let reviewed = vault_custody_round_review(begun.review.clone());
    assert_eq!(reviewed.status, VaultNativeStatus::Ok);
    // SAFETY: this review owns a readable allocation until it is freed below.
    let review: serde_json::Value = serde_json::from_slice(unsafe {
        std::slice::from_raw_parts(reviewed.review_json.data, reviewed.review_json.len)
    })
    .unwrap();
    // SAFETY: ownership of this exact Rust allocation is released once.
    unsafe { crate::vault_mobile_free(reviewed.review_json) };

    let null = unsafe { vault_round_approve(begun.review.clone(), std::ptr::null(), 32, NOW_MS) };
    assert_eq!(null.status, VaultNativeStatus::InvalidInput);
    assert_eq!(null.lease.bytes, [0; 32]);
    let short = unsafe {
        vault_round_approve(
            begun.review.clone(),
            reviewed.review_binding.as_ptr(),
            31,
            NOW_MS,
        )
    };
    assert_eq!(short.status, VaultNativeStatus::InvalidInput);
    let long = unsafe {
        vault_round_approve(
            begun.review.clone(),
            reviewed.review_binding.as_ptr(),
            33,
            NOW_MS,
        )
    };
    assert_eq!(long.status, VaultNativeStatus::InvalidInput);

    let mut wrong_binding = reviewed.review_binding;
    wrong_binding[0] ^= 1;
    let wrong =
        unsafe { vault_round_approve(begun.review.clone(), wrong_binding.as_ptr(), 32, NOW_MS) };
    assert_eq!(wrong.status, VaultNativeStatus::BindingMismatch);
    assert_eq!(wrong.lease.bytes, [0; 32]);

    let approved =
        unsafe { vault_round_approve(begun.review, reviewed.review_binding.as_ptr(), 32, NOW_MS) };
    assert_eq!(approved.status, VaultNativeStatus::Ok);
    assert_ne!(approved.lease.bytes, [0; 32]);

    let invalid_record = unsafe {
        vault_custody_round_finish(
            approved.lease.clone(),
            record.as_ptr(),
            record.len() - 1,
            NOW_MS,
        )
    };
    assert_eq!(invalid_record.status, VaultNativeStatus::InvalidInput);
    assert_eq!(invalid_record.response.display.bytes, [0; 32]);

    let null_record = unsafe {
        vault_custody_round_finish(
            approved.lease.clone(),
            std::ptr::null(),
            vizor_vault_store::native_vault::PAYLOAD_BYTES,
            NOW_MS,
        )
    };
    assert_eq!(null_record.status, VaultNativeStatus::InvalidInput);

    let oversized = [0u8; vizor_vault_store::native_vault::PAYLOAD_BYTES + 1];
    let long_record = unsafe {
        vault_custody_round_finish(
            approved.lease.clone(),
            oversized.as_ptr(),
            oversized.len(),
            NOW_MS,
        )
    };
    assert_eq!(long_record.status, VaultNativeStatus::InvalidInput);

    let finished = unsafe {
        vault_custody_round_finish(approved.lease, record.as_ptr(), record.len(), NOW_MS)
    };
    assert_eq!(finished.status, VaultNativeStatus::Ok);
    assert_ne!(finished.response.display.bytes, [0; 32]);
    assert_ne!(finished.response.acknowledgement.bytes, [0; 32]);

    assert_ne!(
        finished.response.display.bytes,
        finished.response.acknowledgement.bytes
    );

    let swapped = VaultRoundResponseHandle {
        display: finished.response.acknowledgement.clone(),
        acknowledgement: finished.response.display.clone(),
    };
    let swapped_display = vault_round_redisplay(swapped.clone(), NOW_MS);
    assert_eq!(swapped_display.status, VaultNativeStatus::InvalidHandle);
    assert!(swapped_display.metadata_json.data.is_null());
    assert_eq!(swapped_display.metadata_json.len, 0);

    let swapped_lost = vault_round_mark_delivery_lost(swapped);
    assert_eq!(swapped_lost.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(swapped_lost.delivery_state, 0);

    FAIL_RESPONSE_COPY.with(|fault| fault.set(true));
    let failed_copy = vault_round_redisplay(finished.response.clone(), NOW_MS);
    assert_eq!(failed_copy.status, VaultNativeStatus::ResourceLimit);
    assert!(failed_copy.metadata_json.data.is_null());
    let displayed = vault_round_redisplay(finished.response.clone(), NOW_MS);
    assert_eq!(displayed.status, VaultNativeStatus::Ok);
    assert!(!displayed.metadata_json.data.is_null());
    assert!(displayed.metadata_json.len > 0);

    // SAFETY: this result owns a readable allocation until it is freed below.
    let metadata: serde_json::Value = serde_json::from_slice(unsafe {
        std::slice::from_raw_parts(displayed.metadata_json.data, displayed.metadata_json.len)
    })
    .unwrap();
    assert_eq!(
        metadata
            .as_object()
            .unwrap()
            .keys()
            .cloned()
            .collect::<std::collections::BTreeSet<_>>(),
        [
            "aggregateReviewHash",
            "canonicalBytes",
            "coarserFrameCounts",
            "frameCount",
            "itemCount",
            "kind",
            "maxSide",
            "ok",
            "operationId",
            "protocolVersion",
            "repairFrameCount",
            "requestDigest",
        ]
        .into_iter()
        .map(str::to_owned)
        .collect()
    );
    assert_eq!(metadata["operationId"], review["operation_id"]);
    assert_eq!(metadata["requestDigest"], review["request_digest"]);
    assert_eq!(metadata["aggregateReviewHash"], review["review_binding"]);
    assert_eq!(
        metadata["aggregateReviewHash"],
        hex::encode(reviewed.review_binding)
    );
    assert_eq!(metadata["itemCount"], review["member_count"]);
    assert_eq!(
        metadata["canonicalBytes"],
        review["projected_response_geometry"]["canonical_bytes"]
    );
    assert_eq!(
        metadata["frameCount"],
        review["projected_response_geometry"]["fragment_count"]
    );
    assert!(metadata.get("frames").is_none());
    let frame_count = u32::try_from(metadata["frameCount"].as_u64().unwrap()).unwrap();
    assert!((1..=12).contains(&frame_count));
    assert!(
        metadata["maxSide"]
            .as_u64()
            .is_some_and(|side| side <= crate::display::MAX_SIDE as u64)
    );

    // Every slot of the schedule Rust sends: primary repairs, then the coarser
    // originals and their repairs. The slot after it is refused.
    let count_of = |value: &serde_json::Value| u32::try_from(value.as_u64().unwrap()).unwrap();
    let coarser: Vec<u32> = metadata["coarserFrameCounts"]
        .as_array()
        .unwrap()
        .iter()
        .map(count_of)
        .collect();
    let repair = count_of(&metadata["repairFrameCount"]);
    let cycles = coarser
        .iter()
        .flat_map(|&cycle| std::iter::repeat_n(cycle, 2 * cycle as usize));
    let mut slot = frame_count;
    for count in std::iter::repeat_n(frame_count, repair as usize).chain(cycles) {
        let frame = vault_round_response_frame(finished.response.clone(), slot);
        assert_eq!(frame.status, VaultNativeStatus::Ok, "slot {slot}");
        assert_eq!(frame.index, slot);
        assert_eq!(frame.frame_count, count);
        assert_eq!(
            (frame.side as usize * frame.side as usize).div_ceil(8),
            frame.modules.len
        );
        // SAFETY: This result owns the exact Rust allocation.
        unsafe { crate::vault_mobile_free(frame.modules) };
        slot += 1;
    }
    assert!(slot > frame_count);

    let invalid = vault_round_response_frame(finished.response.clone(), slot);
    assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);
    assert!(invalid.modules.data.is_null());
    assert_eq!(invalid.modules.len, 0);
    assert_eq!(invalid.index, 0);
    assert_eq!(invalid.frame_count, 0);
    assert_eq!(invalid.side, 0);

    FAIL_RESPONSE_COPY.with(|fault| fault.set(true));
    let failed_frame = vault_round_response_frame(finished.response.clone(), 0);
    assert_eq!(failed_frame.status, VaultNativeStatus::ResourceLimit);
    assert!(failed_frame.modules.data.is_null());
    let first = vault_round_response_frame(finished.response.clone(), 0);
    assert_eq!(first.status, VaultNativeStatus::Ok);
    assert_eq!(first.index, 0);
    assert_eq!(first.frame_count, frame_count);
    assert_eq!(
        (first.side as usize * first.side as usize).div_ceil(8),
        first.modules.len
    );
    // SAFETY: this result owns a readable allocation until it is freed below.
    let first_modules =
        unsafe { std::slice::from_raw_parts(first.modules.data, first.modules.len).to_vec() };
    assert_eq!(first_modules.last().unwrap() & 0x7f, 0);
    unsafe { crate::vault_mobile_free(first.modules) };

    let last = vault_round_response_frame(finished.response.clone(), frame_count - 1);
    assert_eq!(last.status, VaultNativeStatus::Ok);
    assert_eq!(last.index, frame_count - 1);
    assert_eq!(last.frame_count, frame_count);
    assert_eq!(
        (last.side as usize * last.side as usize).div_ceil(8),
        last.modules.len
    );
    assert!(last.side <= metadata["maxSide"].as_u64().unwrap() as u32);
    // SAFETY: this result owns a readable allocation until it is freed below.
    let last_modules =
        unsafe { std::slice::from_raw_parts(last.modules.data, last.modules.len).to_vec() };
    assert_eq!(last_modules.last().unwrap() & 0x7f, 0);
    unsafe { crate::vault_mobile_free(last.modules) };

    let repeated = vault_round_response_frame(finished.response, frame_count - 1);
    assert_eq!(repeated.status, VaultNativeStatus::Ok);
    // SAFETY: this result owns a readable allocation until it is freed below.
    assert_eq!(
        unsafe { std::slice::from_raw_parts(repeated.modules.data, repeated.modules.len) },
        last_modules
    );
    unsafe { crate::vault_mobile_free(repeated.modules) };
    // SAFETY: ownership of this exact Rust allocation is released once.
    unsafe { crate::vault_mobile_free(displayed.metadata_json) };
}

#[test]
fn c_abi_rejects_saturating_now_without_poisoning_later_round_calls() {
    let _guard = crate::global_c_abi_test_guard();
    let (begun, record) = c_begin_to_review(false);
    let reviewed = vault_custody_round_review(begun.review.clone());
    assert_eq!(reviewed.status, VaultNativeStatus::Ok);
    // SAFETY: ownership of this exact Rust allocation is released once.
    unsafe { crate::vault_mobile_free(reviewed.review_json) };

    let saturating = u64::MAX - 1;
    let safe = crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    let rejected_lifecycle = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_ACTIVE,
        saturating,
        safe,
        0,
    );
    assert_eq!(rejected_lifecycle.status, VaultNativeStatus::InvalidInput);
    let accepted_lifecycle = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_ACTIVE,
        NOW_MS,
        safe,
        0,
    );
    assert_eq!(accepted_lifecycle.status, VaultNativeStatus::Ok);

    // SAFETY: the returned binding remains readable for its exact length.
    let rejected_approve = unsafe {
        vault_round_approve(
            begun.review.clone(),
            reviewed.review_binding.as_ptr(),
            32,
            u64::MAX,
        )
    };
    assert_eq!(rejected_approve.status, VaultNativeStatus::InvalidInput);
    assert_eq!(rejected_approve.lease.bytes, [0; 32]);
    // SAFETY: the returned binding remains readable for its exact length.
    let approved =
        unsafe { vault_round_approve(begun.review, reviewed.review_binding.as_ptr(), 32, NOW_MS) };
    assert_eq!(approved.status, VaultNativeStatus::Ok);
    assert_ne!(approved.lease.bytes, [0; 32]);

    let rejected_finish = unsafe {
        vault_custody_round_finish(
            approved.lease.clone(),
            record.as_ptr(),
            record.len(),
            saturating,
        )
    };
    assert_eq!(rejected_finish.status, VaultNativeStatus::InvalidInput);
    let finished = unsafe {
        vault_custody_round_finish(approved.lease, record.as_ptr(), record.len(), NOW_MS)
    };
    assert_eq!(finished.status, VaultNativeStatus::Ok);

    let rejected_redisplay = vault_round_redisplay(finished.response.clone(), saturating);
    assert_eq!(rejected_redisplay.status, VaultNativeStatus::InvalidInput);
    assert!(rejected_redisplay.metadata_json.data.is_null());
    let displayed = vault_round_redisplay(finished.response, NOW_MS);
    assert_eq!(displayed.status, VaultNativeStatus::Ok);
    // SAFETY: ownership of this exact Rust allocation is released once.
    unsafe { crate::vault_mobile_free(displayed.metadata_json) };
    assert_eq!(
        vault_round_terminal_cancel(begun.terminal_cancel),
        VaultNativeStatus::Ok
    );
}

#[test]
fn c_round_product_done_retains_the_exact_response_for_replay_intake() {
    let _guard = crate::global_c_abi_test_guard();
    let (begun, fragments, record) = round_api::intake_tests::abi_begin_app_fragments_and_record();
    assert_eq!(fragments.len(), 8);
    let scan = token_from_scan(begun.scan);
    feed_next_request(scan.clone(), &fragments);
    let hidden = crate::round_camera_stopped_test(scan);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let reviewed = vault_round_acknowledge_hidden(hidden.hidden);
    assert_eq!(reviewed.status, VaultNativeStatus::Ok);
    assert_eq!(reviewed.outcome, 1);
    let projected = vault_custody_round_review(reviewed.review.clone());
    assert_eq!(projected.status, VaultNativeStatus::Ok);
    // SAFETY: ownership of this exact Rust allocation is released once.
    unsafe { crate::vault_mobile_free(projected.review_json) };
    let approved = unsafe {
        vault_round_approve(
            reviewed.review,
            projected.review_binding.as_ptr(),
            32,
            NOW_MS,
        )
    };
    assert_eq!(approved.status, VaultNativeStatus::Ok);
    let finished = unsafe {
        vault_custody_round_finish(approved.lease, record.as_ptr(), record.len(), NOW_MS)
    };
    assert_eq!(finished.status, VaultNativeStatus::Ok);
    let displayed = vault_round_redisplay(finished.response.clone(), NOW_MS);
    assert_eq!(displayed.status, VaultNativeStatus::Ok);
    // Product Done hides its copied display bytes without changing native
    // delivery state; the exact request must remain replayable.
    unsafe { crate::vault_mobile_free(displayed.metadata_json) };

    let replay = vault_custody_round_scan_begin();
    assert_eq!(replay.status, VaultNativeStatus::Ok);
    assert_eq!(replay.frame_state, 4);
    let replay_scan = replay.scan;
    for (index, fragment) in fragments.iter().enumerate() {
        // SAFETY: each borrowed string remains readable for this call.
        let result = unsafe {
            vault_round_scan_frame(replay_scan.clone(), fragment.as_ptr(), fragment.len())
        };
        assert_eq!(
            result.status,
            if index + 1 == fragments.len() {
                VaultNativeStatus::Ok
            } else {
                VaultNativeStatus::Pending
            },
            "replay fragment {} of {}",
            index + 1,
            fragments.len(),
        );
    }
    let hidden = crate::round_camera_stopped_test(replay_scan);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let replayed = vault_round_acknowledge_hidden(hidden.hidden);
    assert_eq!(replayed.status, VaultNativeStatus::Ok);
    assert_eq!(replayed.outcome, 2);
    assert_eq!(
        replayed.response.display.bytes,
        finished.response.display.bytes
    );
    assert_eq!(
        replayed.response.acknowledgement.bytes,
        finished.response.acknowledgement.bytes,
    );
    assert_eq!(
        vault_round_terminal_cancel(reviewed.terminal_cancel),
        VaultNativeStatus::Ok,
    );
}

#[test]
fn c_round_owned_transparent_replacement_finishes_both_app_requests() {
    let _guard = crate::global_c_abi_test_guard();
    let (begun, [first_fragments, second_fragments], record) =
        round_api::intake_tests::abi_begin_app_owned_transparent_rounds_and_record();
    assert_eq!((first_fragments.len(), second_fragments.len()), (11, 3));

    let first_scan = token_from_scan(begun.scan);
    feed_next_request(first_scan.clone(), &first_fragments);
    let first_hidden = crate::round_camera_stopped_test(first_scan);
    assert_eq!(first_hidden.status, VaultNativeStatus::Ok);
    let first = vault_round_acknowledge_hidden(first_hidden.hidden);
    assert_eq!(first.status, VaultNativeStatus::Ok);
    assert_eq!(first.outcome, 1);
    let first_review = vault_custody_round_review(first.review.clone());
    assert_eq!(first_review.status, VaultNativeStatus::Ok);
    assert!(!first_review.review_json.data.is_null());
    assert!(first_review.review_json.len > 0);
    // SAFETY: ownership of this exact Rust allocation is released once.
    unsafe { crate::vault_mobile_free(first_review.review_json) };
    let first_approved = unsafe {
        vault_round_approve(
            first.review,
            first_review.review_binding.as_ptr(),
            32,
            NOW_MS,
        )
    };
    assert_eq!(first_approved.status, VaultNativeStatus::Ok);
    let first_finished = unsafe {
        vault_custody_round_finish(first_approved.lease, record.as_ptr(), record.len(), NOW_MS)
    };
    assert_eq!(first_finished.status, VaultNativeStatus::Ok);
    let first_display = vault_round_redisplay(first_finished.response.clone(), NOW_MS);
    assert_eq!(first_display.status, VaultNativeStatus::Ok);
    // Product Done releases only the copied display bytes.
    unsafe { crate::vault_mobile_free(first_display.metadata_json) };

    let second_begin = vault_custody_round_scan_begin();
    assert_eq!(second_begin.status, VaultNativeStatus::Ok);
    assert_eq!(second_begin.frame_state, 4);
    let second_scan = second_begin.scan;
    feed_next_request(second_scan.clone(), &second_fragments);
    let second_hidden = crate::round_camera_stopped_test(second_scan);
    assert_eq!(second_hidden.status, VaultNativeStatus::Ok);
    let second = vault_round_acknowledge_hidden(second_hidden.hidden);
    assert_eq!(second.status, VaultNativeStatus::Ok);
    assert_eq!(second.outcome, 3);
    assert_ne!(second.terminal_cancel.bytes, first.terminal_cancel.bytes);
    assert_eq!(
        vault_round_terminal_cancel(first.terminal_cancel),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        vault_round_redisplay(first_finished.response, NOW_MS).status,
        VaultNativeStatus::ViewingStale
    );
    let second_review = vault_custody_round_review(second.review.clone());
    assert_eq!(second_review.status, VaultNativeStatus::Ok);
    assert!(!second_review.review_json.data.is_null());
    assert!(second_review.review_json.len > 0);
    // SAFETY: ownership of this exact Rust allocation is released once.
    unsafe { crate::vault_mobile_free(second_review.review_json) };
    let second_approved = unsafe {
        vault_round_approve(
            second.review,
            second_review.review_binding.as_ptr(),
            32,
            NOW_MS,
        )
    };
    assert_eq!(second_approved.status, VaultNativeStatus::Ok);
    let second_finished = unsafe {
        vault_custody_round_finish(second_approved.lease, record.as_ptr(), record.len(), NOW_MS)
    };
    assert_eq!(second_finished.status, VaultNativeStatus::Ok);
    let second_display = vault_round_redisplay(second_finished.response, NOW_MS);
    assert_eq!(second_display.status, VaultNativeStatus::Ok);
    assert!(!second_display.metadata_json.data.is_null());
    assert!(second_display.metadata_json.len > 0);
    // SAFETY: ownership of this exact Rust allocation is released once.
    unsafe { crate::vault_mobile_free(second_display.metadata_json) };
    assert_eq!(
        vault_round_terminal_cancel(second.terminal_cancel),
        VaultNativeStatus::Ok,
    );
}

#[test]
fn c_round_redisplay_worker_blocks_loss_retirement_until_exact_drain() {
    let _guard = crate::global_c_abi_test_guard();
    let (begun, record) = c_begin_to_review(false);
    let reviewed = vault_custody_round_review(begun.review.clone());
    unsafe { crate::vault_mobile_free(reviewed.review_json) };
    let approved =
        unsafe { vault_round_approve(begun.review, reviewed.review_binding.as_ptr(), 32, NOW_MS) };
    let finished = unsafe {
        vault_custody_round_finish(approved.lease, record.as_ptr(), record.len(), NOW_MS)
    };
    round_api::intake_tests::abi_arm_redisplay_pause();
    let response = finished.response.clone();
    let redisplay = std::thread::spawn(move || {
        let value = vault_round_redisplay(response, NOW_MS);
        let result = (
            value.status,
            value.metadata_json.data.is_null(),
            value.metadata_json.len,
        );
        if !value.metadata_json.data.is_null() {
            // SAFETY: this thread owns the exact returned allocation.
            unsafe { crate::vault_mobile_free(value.metadata_json) };
        }
        result
    });
    round_api::intake_tests::abi_wait_redisplay_pause();
    let pending = vault_round_mark_delivery_lost(finished.response.clone());
    assert_eq!(pending.status, VaultNativeStatus::Pending);
    assert_eq!(pending.delivery_state, 0);
    round_api::intake_tests::abi_release_redisplay_pause();
    let (stale_status, stale_null, stale_len) = redisplay.join().unwrap();
    assert_ne!(stale_status, VaultNativeStatus::Ok);
    assert!(stale_null);
    assert_eq!(stale_len, 0);
    let lost = vault_round_mark_delivery_lost(finished.response);
    assert_eq!(lost.status, VaultNativeStatus::Ok);
    assert_eq!(lost.delivery_state, 4);
    assert_eq!(
        vault_round_terminal_cancel(begun.terminal_cancel),
        VaultNativeStatus::Ok
    );
}
fn feed_next_request(scan: VaultNativeToken, fragments: &[zeroize::Zeroizing<Vec<u8>>]) {
    for fragment in fragments {
        // SAFETY: each owned string is readable for this call.
        let result =
            unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
        assert!(matches!(
            result.status,
            VaultNativeStatus::Ok | VaultNativeStatus::Pending
        ));
    }
}

#[test]
fn next_request_c_hidden_result_discriminates_replay_and_promotion() {
    let _guard = crate::global_c_abi_test_guard();
    let (staged, fragments, old_response, old_terminal) =
        round_api::intake_tests::abi_next_request_successor();
    let scan = token_from_scan(staged.scan);
    feed_next_request(scan.clone(), &fragments);
    let hidden = crate::round_camera_stopped_test(scan);
    let promoted = vault_round_acknowledge_hidden(hidden.hidden);
    assert_eq!(promoted.status, VaultNativeStatus::Ok);
    assert_eq!(promoted.outcome, 3);
    assert_ne!(promoted.review.bytes, [0; 32]);
    assert_ne!(promoted.request_retire.bytes, [0; 32]);
    assert_ne!(promoted.terminal_cancel.bytes, [0; 32]);
    assert_ne!(
        promoted.terminal_cancel.bytes,
        old_terminal.into_token().bytes
    );
    assert_eq!(promoted.response.display.bytes, [0; 32]);
    assert_eq!(promoted.response.acknowledgement.bytes, [0; 32]);

    assert_eq!(
        vault_round_redisplay(old_response.into(), NOW_MS).status,
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(
        vault_round_terminal_cancel(promoted.terminal_cancel),
        VaultNativeStatus::Ok
    );

    let (staged, fragments, old_response, old_terminal) =
        round_api::intake_tests::abi_next_request_replacement();
    let scan = token_from_scan(staged.scan);
    feed_next_request(scan.clone(), &fragments);
    let hidden = crate::round_camera_stopped_test(scan);
    let replacement = vault_round_acknowledge_hidden(hidden.hidden);
    assert_eq!(replacement.status, VaultNativeStatus::Ok);
    assert_eq!(replacement.outcome, 3);
    assert_ne!(
        replacement.terminal_cancel.bytes,
        old_terminal.into_token().bytes
    );
    assert_ne!(
        vault_round_redisplay(old_response.into(), NOW_MS).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_round_terminal_cancel(replacement.terminal_cancel),
        VaultNativeStatus::Ok
    );

    let (staged, fragments, response, terminal) =
        round_api::intake_tests::abi_next_request_replay();
    let scan = token_from_scan(staged.scan);
    feed_next_request(scan.clone(), &fragments);
    let hidden = crate::round_camera_stopped_test(scan);
    let replayed = vault_round_acknowledge_hidden(hidden.hidden);
    assert_eq!(replayed.status, VaultNativeStatus::Ok);
    assert_eq!(replayed.outcome, 2);
    assert_eq!(replayed.review.bytes, [0; 32]);
    assert_eq!(replayed.request_retire.bytes, [0; 32]);
    assert_eq!(replayed.terminal_cancel.bytes, [0; 32]);
    let (display, acknowledgement) = response.parts();
    assert_eq!(replayed.response.display, display);
    assert_eq!(replayed.response.acknowledgement, acknowledgement);
    assert_eq!(
        vault_round_terminal_cancel(terminal.into_token()),
        VaultNativeStatus::Ok
    );
}

#[test]
fn next_request_c_errors_zero_replay_and_review_payloads() {
    let _guard = crate::global_c_abi_test_guard();
    let result = vault_round_acknowledge_hidden(empty_token());
    assert_ne!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.outcome, 0);
    assert_eq!(result.review.bytes, [0; 32]);
    assert_eq!(result.request_retire.bytes, [0; 32]);
    assert_eq!(result.terminal_cancel.bytes, [0; 32]);
    assert_eq!(result.response.display.bytes, [0; 32]);
    assert_eq!(result.response.acknowledgement.bytes, [0; 32]);
}
