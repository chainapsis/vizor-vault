//! Rust coverage for unified classification, selection mailbox and retirement.

use super::*;
use crate::{OWNER, SessionState, round_api::intake_tests::abi_unified_fragments};
use vault_store::native_vault::{PAYLOAD_BYTES, VaultDraft, WORD_COUNT};

const FRONT: u32 = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;

fn install_viewing() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(words.as_slice(), selected_network()).unwrap();
    let payload = draft
        .complete_restore()
        .unwrap()
        .protected_payload()
        .unwrap();
    crate::install_viewing_for_test(payload.as_slice());
    payload
}

fn own_address() -> String {
    crate::public_orchard_address(
        selected_network(),
        &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
        [0; 11],
    )
    .unwrap()
}

fn start(address_only: bool) -> (u64, VaultLifecycleResult) {
    let ticket = crate::vault_work_begin(VAULT_WORK_UNIFIED_SCAN);
    assert_ne!(ticket, 0);
    let facts = FRONT
        | if address_only {
            VAULT_FACT_ADDRESS_ONLY
        } else {
            0
        };
    let result = crate::vault_lifecycle_event(LIFECYCLE_UNIFIED_SCAN_START, 1, facts, ticket);
    (ticket, result)
}

fn fragment(ticket: u64, text: &str) -> VaultLifecycleResult {
    // SAFETY: The owned string remains readable for this call.
    unsafe { crate::vault_flow_fragment(ticket, text.as_ptr(), text.len()) }
}

fn event(ticket: u64, event: u32, facts: u32) -> VaultLifecycleResult {
    crate::vault_lifecycle_event(event, 2, facts, ticket)
}

fn report(ticket: u64, report: u32, value: u32, extra: u32) -> VaultLifecycleResult {
    crate::vault_unified_report(ticket, report, value, extra)
}

fn snapshot(ticket: u64) -> VaultFlowSnapshot {
    crate::vault_unified_flow_snapshot(ticket)
}

fn request_candidate(ticket: u64) -> String {
    let fragments = abi_unified_fragments(80);
    assert!(fragments.len() > 1);
    let first = fragments[0].clone();
    let accepted = fragment(ticket, &first);
    assert_eq!(accepted.effects, LIFECYCLE_EFFECT_UNIFIED_CAMERA_FENCE);
    let quiet = event(ticket, LIFECYCLE_UNIFIED_CAMERA_QUIET, FRONT);
    assert_eq!(quiet.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CANDIDATE);
    assert_eq!(state.kind, UNIFIED_KIND_REQUEST);
    first
}

fn address_candidate(ticket: u64, address: &str) {
    let accepted = fragment(ticket, address);
    assert_eq!(accepted.effects, LIFECYCLE_EFFECT_UNIFIED_CAMERA_CLOSE);
    let closed = event(ticket, LIFECYCLE_UNIFIED_CAMERA_CLOSED, FRONT);
    assert_eq!(closed.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CANDIDATE);
    assert_eq!(state.kind, UNIFIED_KIND_ADDRESS);
}

fn finish_close(ticket: u64, deliberate: bool, hidden_first: bool) -> u32 {
    let facts = FRONT | if deliberate { VAULT_FACT_DELIBERATE } else { 0 };
    let cancel = crate::vault_lifecycle_event(LIFECYCLE_UNIFIED_CANCEL, 3, facts, ticket);
    if hidden_first {
        let hidden = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
    }
    let done = event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT);
    assert_eq!(done.status, VaultNativeStatus::Ok);
    if !hidden_first {
        let hidden = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
    }
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    cancel.effects
}

#[test]
fn classification_guidance_dedupes_and_keeps_scanning() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, started) = start(false);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!(started.effects, LIFECYCLE_EFFECT_UNIFIED_CAMERA_REGISTER);

    let unsupported = fragment(ticket, "unrelated");
    assert_eq!(unsupported.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_SCANNING);
    assert_eq!(state.guidance, FLOW_CODE_UNSUPPORTED_QR);
    assert_eq!(state.detected_network, 0);
    assert_eq!(fragment(ticket, "still unrelated").effects, 0);

    let payment = fragment(ticket, "zcash:utest1example?amount=1");
    assert_eq!(payment.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.guidance, FLOW_CODE_PAYMENT_LINK);
    assert_eq!(state.kind, UNIFIED_KIND_NONE);

    let closed = fragment(ticket, " malformed ");
    assert_eq!(closed.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    assert_eq!(snapshot(ticket).guidance, FLOW_CODE_ADDRESS_MALFORMED);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn classification_purpose_errors_and_oversized_frames_retire_without_selection() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let fragments = abi_unified_fragments(80);

    let (ticket, _) = start(true);
    let rejected = fragment(ticket, &fragments[0]);
    assert_eq!(
        rejected.effects,
        LIFECYCLE_EFFECT_UNIFIED_COVER
            | LIFECYCLE_EFFECT_UNIFIED_RETIRE
            | LIFECYCLE_EFFECT_UNIFIED_CHANGED
    );
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(state.guidance, FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);

    let (ticket, _) = start(false);
    let retired = fragment(ticket, "ur:vv-sign-request/public");
    assert_eq!(
        retired.effects & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    assert_eq!(
        snapshot(ticket).refusal,
        VaultNativeStatus::RetiredRequest as u32
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);

    let (ticket, _) = start(false);
    let oversized = vec![b'a'; MAX_FRAGMENT_BYTES + 1];
    // SAFETY: The bounded owned vector remains readable for the call.
    let rejected =
        unsafe { crate::vault_flow_fragment(ticket, oversized.as_ptr(), oversized.len()) };
    assert_eq!(
        rejected.effects & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    assert_eq!(
        snapshot(ticket).refusal,
        VaultNativeStatus::ResourceLimit as u32
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn selection_request_mailbox_revisions_consume_and_retirement() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);

    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_TRANSFERRING);
    assert_eq!(state.kind, UNIFIED_KIND_REQUEST);
    assert_eq!(
        crate::vault_flow_consume(ticket, state.revision),
        FLOW_CONSUME_BUSY
    );

    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(selected.status, VaultNativeStatus::Ok);
    assert_eq!(selected.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_HANDOFF);
    assert_eq!(state.revision, 1);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_SCANNING,
        FLOW_FLAG_MAILBOX_SCANNING
    );
    assert_eq!(state.unique_fragments, 1);
    assert!(state.expected_fragments > 1);

    assert_eq!(crate::vault_flow_consume(ticket, 0), FLOW_CONSUME_ABSENT);
    let progressed = report(ticket, FLOW_REPORT_PROGRESS, 2, state.expected_fragments);
    assert_eq!(progressed.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    assert_eq!(snapshot(ticket).revision, 2);
    assert_eq!(
        report(ticket, FLOW_REPORT_PROGRESS, 2, state.expected_fragments).effects,
        0
    );
    assert_eq!(crate::vault_flow_consume(ticket, 1), FLOW_CONSUME_CHANGED);
    let ready = report(
        ticket,
        FLOW_REPORT_READY,
        state.expected_fragments,
        state.expected_fragments,
    );
    assert_eq!(ready.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.revision, 3);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_READY,
        FLOW_FLAG_MAILBOX_READY
    );
    assert_eq!(crate::vault_flow_consume(ticket, 3), FLOW_CONSUME_CONSUMED);
    assert_eq!(crate::vault_flow_consume(ticket, 3), FLOW_CONSUME_CONSUMED);
    assert_eq!(
        snapshot(ticket).flags & FLOW_FLAG_CONSUMED,
        FLOW_FLAG_CONSUMED
    );

    let ack = event(ticket, LIFECYCLE_UNIFIED_SELECTION_SEEN, FRONT);
    assert_eq!(ack.status, VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_PASSIVE);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTION_SEEN, FRONT).status,
        VaultNativeStatus::InvalidHandle
    );

    let retired = event(ticket, LIFECYCLE_UNIFIED_SELECTED_RETIRED, FRONT);
    assert_eq!(retired.status, VaultNativeStatus::Ok);
    assert_eq!(
        snapshot(ticket).flags & FLOW_FLAG_MAILBOX_RETIRED,
        FLOW_FLAG_MAILBOX_RETIRED
    );

    let cancel = crate::vault_lifecycle_event(
        LIFECYCLE_UNIFIED_CANCEL,
        3,
        FRONT | VAULT_FACT_DELIBERATE,
        ticket,
    );
    assert_eq!(
        cancel.effects,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE | LIFECYCLE_EFFECT_UNIFIED_CHANGED
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
    let done = event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT);
    assert_eq!(done.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_DRAINED);
    let hidden = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
    assert_eq!(hidden.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_NONE);
}

#[test]
fn selection_ready_first_request_publishes_ready_only_with_capture_closed_fact() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let single = crate::round_api::intake_tests::abi_unified_single_fragment();
    let accepted = fragment(ticket, &single);
    assert_eq!(accepted.effects, LIFECYCLE_EFFECT_UNIFIED_CAMERA_FENCE);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CAMERA_QUIET, FRONT).effects,
        LIFECYCLE_EFFECT_UNIFIED_CHANGED
    );
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Ok);
    assert_eq!(adopted.frame_state, 3);
    let phase = snapshot(ticket).phase;
    assert_eq!(phase, UNIFIED_PHASE_TRANSFERRING);
    // Missing the capture-closed fact leaves the scanning mailbox unready.
    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(selected.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_HANDOFF);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_SCANNING,
        FLOW_FLAG_MAILBOX_SCANNING
    );
    assert_eq!(state.revision, 1);
    assert_eq!(crate::vault_flow_consume(ticket, 1), FLOW_CONSUME_BUSY);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn selection_ready_request_publishes_ready_with_capture_closed_fact() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let single = crate::round_api::intake_tests::abi_unified_single_fragment();
    let _single = fragment(ticket, &single);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CAMERA_QUIET, FRONT).effects,
        LIFECYCLE_EFFECT_UNIFIED_CHANGED
    );
    assert_eq!(
        crate::round_abi::adopt_unified_round_ticket(ticket).frame_state,
        3
    );
    let selected = event(
        ticket,
        LIFECYCLE_UNIFIED_SELECTED,
        FRONT | VAULT_FACT_CAPTURE_CLOSED,
    );
    assert_eq!(selected.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_HANDOFF);
    assert_eq!(state.revision, 2);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_READY,
        FLOW_FLAG_MAILBOX_READY
    );
    assert_eq!((state.unique_fragments, state.expected_fragments), (1, 1));
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn selected_ready_event_uses_final_fragment_count() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    assert_eq!(
        crate::round_abi::adopt_unified_round_ticket(ticket).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
        VaultNativeStatus::Ok
    );
    let state = snapshot(ticket);
    let expected = state.expected_fragments;
    let handle = "aa".repeat(32);
    let event_json = format!(
        "{{\"version\":1,\"kind\":\"sharedSpend\",\"id\":\"bb\",\"phase\":\"scanReady\",\"result\":{{\"handle\":\"{handle}\",\"uniqueFragments\":{expected},\"expectedFragments\":{expected}}}}}"
    );
    // SAFETY: The owned string and handle remain readable for this call.
    let applied = unsafe {
        crate::vault_flow_selected_event(
            ticket,
            event_json.as_ptr(),
            event_json.len(),
            handle.as_ptr(),
            handle.len(),
            u64::MAX,
        )
    };
    assert_eq!(applied.status, VaultNativeStatus::Ok);
    assert_eq!(applied.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let ready = snapshot(ticket);
    assert_eq!(ready.revision, 2);
    assert_eq!(
        ready.flags & FLOW_FLAG_MAILBOX_READY,
        FLOW_FLAG_MAILBOX_READY
    );
    assert_eq!(
        (ready.unique_fragments, ready.expected_fragments),
        (expected, expected)
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn mailbox_failure_is_stable_and_contract_faults_are_flag_reported() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    assert_eq!(
        crate::round_abi::adopt_unified_round_ticket(ticket).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
        VaultNativeStatus::Ok
    );
    let state = snapshot(ticket);
    let expected = state.expected_fragments;

    let failed = report(ticket, FLOW_REPORT_FAILURE, FLOW_CODE_NATIVE, 11);
    assert_eq!(failed.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.revision, 2);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_ERROR,
        FLOW_FLAG_MAILBOX_ERROR
    );
    assert_eq!(state.guidance, FLOW_CODE_NATIVE);
    assert_eq!(state.refusal, 11);
    assert_eq!(
        report(ticket, FLOW_REPORT_FAILURE, FLOW_CODE_NATIVE, 11).effects,
        0
    );
    assert_eq!(snapshot(ticket).revision, state.revision);

    let conflicting = report(ticket, FLOW_REPORT_REVOKED, FLOW_CODE_CANCELLED, 0);
    assert_eq!(conflicting.status, VaultNativeStatus::Ok);
    assert_eq!(conflicting.effects, 0);
    assert_eq!(snapshot(ticket).flags & FLOW_FLAG_MAILBOX_FAULT, 0);
    assert_eq!(snapshot(ticket).revision, state.revision);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let _ = expected;
}

#[test]
fn mailbox_rejects_impossible_progress_ready_and_consume_transitions() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    assert_eq!(
        crate::round_abi::adopt_unified_round_ticket(ticket).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
        VaultNativeStatus::Ok
    );
    let expected = snapshot(ticket).expected_fragments;
    let invalid = report(ticket, FLOW_REPORT_PROGRESS, 0, expected);
    assert_eq!(invalid.status, VaultNativeStatus::Internal);
    let state = snapshot(ticket);
    assert_eq!(state.revision, 1);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_FAULT,
        FLOW_FLAG_MAILBOX_FAULT
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn adopt_address_transfers_once_and_selection_rejects_wrong_phase() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let address = own_address();
    let (ticket, _) = start(false);
    address_candidate(ticket, &address);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTION_SEEN, FRONT).status,
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(super::adopt_address(ticket), Ok(()));
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_TRANSFERRING);
    assert_eq!(snapshot(ticket).kind, UNIFIED_KIND_ADDRESS);
    assert_eq!(
        super::adopt_address(ticket),
        Err(VaultNativeStatus::InvalidHandle)
    );
    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(selected.status, VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_HANDOFF);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTION_SEEN, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_PASSIVE);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn retirement_omits_cover_for_healthy_deliberate_cancel_and_covers_interrupts_and_faults() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();

    let (ticket, _) = start(false);
    let effects = finish_close(ticket, true, false);
    assert_eq!(
        effects,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE | LIFECYCLE_EFFECT_UNIFIED_CHANGED
    );

    let (ticket, _) = start(false);
    let interrupted = finish_close(ticket, false, true);
    assert_eq!(
        interrupted,
        LIFECYCLE_EFFECT_UNIFIED_COVER
            | LIFECYCLE_EFFECT_UNIFIED_RETIRE
            | LIFECYCLE_EFFECT_UNIFIED_CHANGED
    );

    let (ticket, _) = start(false);
    let cancel = crate::vault_lifecycle_event(
        LIFECYCLE_UNIFIED_CANCEL,
        3,
        FRONT | VAULT_FACT_DELIBERATE,
        ticket,
    );
    assert_eq!(cancel.effects & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
    let done = crate::vault_lifecycle_event(
        LIFECYCLE_UNIFIED_EFFECTS_DONE,
        4,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
        ticket,
    );
    assert_eq!(done.status, VaultNativeStatus::Ok);
    assert_eq!(
        done.effects & LIFECYCLE_EFFECT_UNIFIED_COVER,
        LIFECYCLE_EFFECT_UNIFIED_COVER
    );
    let state = snapshot(ticket);
    assert_eq!(state.refusal, VaultNativeStatus::Internal as u32);
    assert_eq!(state.phase, UNIFIED_PHASE_DRAINED);
    let _ = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn cancellation_during_transfer_waits_for_selected_outcome() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let address = own_address();
    let (ticket, _) = start(false);
    address_candidate(ticket, &address);
    assert_eq!(super::adopt_address(ticket), Ok(()));
    let pending = event(ticket, LIFECYCLE_UNIFIED_CANCEL, FRONT);
    assert_eq!(pending.effects, 0);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_TRANSFERRING);
    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(
        selected.effects & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

fn finish_open_for_fixture(ticket: u64) {
    let cancel = crate::vault_lifecycle_event(
        LIFECYCLE_UNIFIED_CANCEL,
        3,
        FRONT | VAULT_FACT_DELIBERATE,
        ticket,
    );
    assert_eq!(cancel.status, VaultNativeStatus::Ok);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

fn fixture_snapshot(ticket: u64) -> String {
    let state = snapshot(ticket);
    format!(
        "{{\"status\": {}, \"kind\": {}, \"phase\": {}, \"revision\": {}, \"uniqueFragments\": {}, \"expectedFragments\": {}, \"guidance\": {}, \"detectedNetwork\": {}, \"refusal\": {}, \"flags\": {}}}",
        state.status,
        state.kind,
        state.phase,
        state.revision,
        state.unique_fragments,
        state.expected_fragments,
        state.guidance,
        state.detected_network,
        state.refusal,
        state.flags
    )
}

#[test]
fn scan_flow_fixture_matches_rust() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let mut cases = Vec::new();
    let mut case = |name: &str, fragment_text: &str, facts: u32| {
        let (ticket, started) = start(facts & VAULT_FACT_ADDRESS_ONLY != 0);
        assert_eq!(started.status, VaultNativeStatus::Ok);
        let scanned = fragment(ticket, fragment_text);
        let state = fixture_snapshot(ticket);
        cases.push(format!(
            "    {{\"name\": \"{name}\", \"fragment\": {fragment_text:?}, \"facts\": {}, \"event\": {{\"status\": {}, \"effects\": {}, \"reply\": {}, \"flags\": {}}}, \"fragmentResult\": {{\"status\": {}, \"effects\": {}, \"reply\": {}, \"flags\": {}}}, \"snapshot\": {state}}}",
            facts | FRONT,
            started.status as u32,
            started.effects,
            started.reply,
            started.flags,
            scanned.status as u32,
            scanned.effects,
            scanned.reply,
            scanned.flags
        ));
        if state.contains(&format!("\"phase\": {}", UNIFIED_PHASE_CLOSING)) {
            assert_eq!(
                event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT).status,
                VaultNativeStatus::Ok
            );
            assert_eq!(
                event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT).status,
                VaultNativeStatus::Ok
            );
            assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
            assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        } else {
            finish_open_for_fixture(ticket);
        }
    };
    case("guidance_unsupported", "unrelated", 0);
    case("guidance_payment_link", "zcash:u1publicfixture?amount=1", 0);
    let fragments = abi_unified_fragments(80);
    case("request_candidate", &fragments[0], 0);
    case("purpose_rejected", &fragments[0], VAULT_FACT_ADDRESS_ONLY);
    case("retired_request", "ur:vv-sign-request/public", 0);
    case("address_candidate", &own_address(), 0);
    let expected = format!(
        "{{\n  \"version\": 1,\n  \"events\": {{\"unifiedScanStart\": {}, \"cameraQuiet\": {}, \"cameraClosed\": {}, \"selected\": {}, \"workFailed\": {}, \"selectionSeen\": {}, \"cancel\": {}, \"cancelledHidden\": {}, \"selectedRetired\": {}, \"effectsDone\": {}}},\n  \"effects\": {{\"cameraRegister\": {}, \"cameraFence\": {}, \"cameraClose\": {}, \"cover\": {}, \"retire\": {}, \"changed\": {}}},\n  \"facts\": {{\"foreground\": {}, \"addressOnly\": {}, \"deliberate\": {}, \"captureClosed\": {}}},\n  \"phases\": {{\"scanning\": {}, \"stopping\": {}, \"candidate\": {}, \"handoff\": {}, \"passive\": {}, \"closing\": {}, \"drained\": {}, \"closed\": {}}},\n  \"codes\": {{\"unsupportedQr\": {}, \"paymentLink\": {}, \"scanPurposeRequestNotAllowed\": {}}},\n  \"flags\": {{\"consumed\": {}, \"mailboxScanning\": {}, \"mailboxReady\": {}, \"mailboxError\": {}, \"mailboxRevoked\": {}, \"mailboxRetired\": {}, \"mailboxFault\": {}}},\n  \"cases\": [\n{}\n  ]\n}}\n",
        LIFECYCLE_UNIFIED_SCAN_START,
        LIFECYCLE_UNIFIED_CAMERA_QUIET,
        LIFECYCLE_UNIFIED_CAMERA_CLOSED,
        LIFECYCLE_UNIFIED_SELECTED,
        LIFECYCLE_UNIFIED_WORK_FAILED,
        LIFECYCLE_UNIFIED_SELECTION_SEEN,
        LIFECYCLE_UNIFIED_CANCEL,
        LIFECYCLE_UNIFIED_CANCELLED_HIDDEN,
        LIFECYCLE_UNIFIED_SELECTED_RETIRED,
        LIFECYCLE_UNIFIED_EFFECTS_DONE,
        LIFECYCLE_EFFECT_UNIFIED_CAMERA_REGISTER,
        LIFECYCLE_EFFECT_UNIFIED_CAMERA_FENCE,
        LIFECYCLE_EFFECT_UNIFIED_CAMERA_CLOSE,
        LIFECYCLE_EFFECT_UNIFIED_COVER,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_CHANGED,
        VAULT_FACT_FOREGROUND,
        VAULT_FACT_ADDRESS_ONLY,
        VAULT_FACT_DELIBERATE,
        VAULT_FACT_CAPTURE_CLOSED,
        UNIFIED_PHASE_SCANNING,
        UNIFIED_PHASE_STOPPING,
        UNIFIED_PHASE_CANDIDATE,
        UNIFIED_PHASE_HANDOFF,
        UNIFIED_PHASE_PASSIVE,
        UNIFIED_PHASE_CLOSING,
        UNIFIED_PHASE_DRAINED,
        UNIFIED_PHASE_CLOSED,
        FLOW_CODE_UNSUPPORTED_QR,
        FLOW_CODE_PAYMENT_LINK,
        FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED,
        FLOW_FLAG_CONSUMED,
        FLOW_FLAG_MAILBOX_SCANNING,
        FLOW_FLAG_MAILBOX_READY,
        FLOW_FLAG_MAILBOX_ERROR,
        FLOW_FLAG_MAILBOX_REVOKED,
        FLOW_FLAG_MAILBOX_RETIRED,
        FLOW_FLAG_MAILBOX_FAULT,
        cases.join(",\n")
    );
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/app/scan_flow_v1.json");
    if std::env::var_os("VAULT_WRITE_ADAPTER_CONTRACTS").is_some() {
        std::fs::write(&path, &expected).unwrap();
    }
    assert_eq!(std::fs::read_to_string(path).unwrap(), expected);
}

#[test]
fn native_failure_report_closes_with_its_local_code_or_storage_fault() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let failed = report(ticket, FLOW_REPORT_FLOW_FAILURE, FLOW_CODE_UNAVAILABLE, 0);
    assert_eq!(
        failed.effects,
        LIFECYCLE_EFFECT_UNIFIED_COVER
            | LIFECYCLE_EFFECT_UNIFIED_RETIRE
            | LIFECYCLE_EFFECT_UNIFIED_CHANGED
    );
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(state.guidance, FLOW_CODE_UNAVAILABLE);
    assert_eq!(state.refusal, 0);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);

    let (ticket, _) = start(false);
    let storage = report(ticket, FLOW_REPORT_FLOW_FAILURE, FLOW_CODE_STORAGE, 9);
    assert_eq!(
        storage.effects & LIFECYCLE_EFFECT_UNIFIED_COVER,
        LIFECYCLE_EFFECT_UNIFIED_COVER
    );
    assert_eq!(snapshot(ticket).refusal, VaultNativeStatus::Internal as u32);
    assert_eq!(snapshot(ticket).guidance, FLOW_CODE_STORAGE);
    assert_ne!(crate::vault_work_faults(), 0);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn typed_native_failure_keeps_refusal_without_work_fault() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    crate::viewing_api::private_work::reset_for_test();
    let (ticket, _) = start(false);
    let failed = report(ticket, FLOW_REPORT_FLOW_FAILURE, FLOW_CODE_NATIVE, 13);
    assert_eq!(
        failed.effects & LIFECYCLE_EFFECT_UNIFIED_COVER,
        LIFECYCLE_EFFECT_UNIFIED_COVER
    );
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(state.refusal, 13);
    assert_eq!(crate::vault_work_faults(), 0);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn camera_fence_and_close_keep_candidate_without_foreground_facts() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let fragments = abi_unified_fragments(80);
    let (ticket, started) = start(false);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    let scanned = fragment(ticket, &fragments[0]);
    assert_eq!(scanned.effects, LIFECYCLE_EFFECT_UNIFIED_CAMERA_FENCE);
    let quiet = event(
        ticket,
        LIFECYCLE_UNIFIED_CAMERA_QUIET,
        VAULT_FACT_DEVICE_SAFE,
    );
    assert_eq!(quiet.status, VaultNativeStatus::Ok);
    assert_eq!(quiet.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CANDIDATE);
    assert_eq!(state.kind, UNIFIED_KIND_REQUEST);
    finish_close(ticket, false, false);

    let address = own_address();
    let (ticket, _) = start(false);
    assert_eq!(
        fragment(ticket, &address).effects,
        LIFECYCLE_EFFECT_UNIFIED_CAMERA_CLOSE
    );
    let closed = event(
        ticket,
        LIFECYCLE_UNIFIED_CAMERA_CLOSED,
        VAULT_FACT_DEVICE_SAFE,
    );
    assert_eq!(closed.status, VaultNativeStatus::Ok);
    assert_eq!(closed.effects, LIFECYCLE_EFFECT_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CANDIDATE);
    assert_eq!(state.kind, UNIFIED_KIND_ADDRESS);
    finish_close(ticket, false, false);
}

#[test]
fn camera_fence_cleanup_fault_closes_with_one_terminal_failure() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let fragments = abi_unified_fragments(80);
    let (ticket, _) = start(false);
    assert_eq!(
        fragment(ticket, &fragments[0]).effects,
        LIFECYCLE_EFFECT_UNIFIED_CAMERA_FENCE
    );
    let quiet = event(
        ticket,
        LIFECYCLE_UNIFIED_CAMERA_QUIET,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
    );
    assert_eq!(quiet.status, VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(snapshot(ticket).refusal, VaultNativeStatus::Internal as u32);
    let notice = crate::vault_flow_notice(ticket);
    let text = unsafe { std::slice::from_raw_parts(notice.data, notice.len) };
    assert!(
        std::str::from_utf8(text)
            .unwrap()
            .contains("\"phase\":\"error\"")
    );
    unsafe { crate::vault_mobile_free(notice) };
    finish_close(ticket, false, false);
}

#[test]
fn round_adoption_after_retirement_is_pending_without_storage_fault() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    crate::viewing_api::private_work::reset_for_test();
    let (ticket, _) = start(false);
    request_candidate(ticket);
    let retired = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_BACKGROUND,
        5,
        VAULT_FACT_DEVICE_SAFE,
        30,
    );
    assert_eq!(
        retired.effects & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    let adopted = crate::vault_unified_scan_adopt_round(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);
    assert_eq!(crate::vault_work_faults(), 0);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn cancelled_hidden_open_scan_is_refused() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let hidden = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
    assert_eq!(hidden.status, VaultNativeStatus::Pending);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_SCANNING);
    finish_close(ticket, false, false);
}

#[test]
fn cancelled_flow_failure_is_not_an_error_event() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let failed = report(ticket, FLOW_REPORT_FLOW_FAILURE, FLOW_CODE_CANCELLED, 0);
    assert_eq!(failed.status, VaultNativeStatus::Ok);
    let notice = crate::vault_flow_notice(ticket);
    // SAFETY: The buffer is released once below.
    let text = unsafe { std::slice::from_raw_parts(notice.data, notice.len) };
    assert!(!std::str::from_utf8(text).unwrap().contains("error"));
    // SAFETY: The pointer came from this library and is released once here.
    unsafe { crate::vault_mobile_free(notice) };
    finish_close(ticket, false, false);
}

#[test]
fn unknown_protocol_and_uppercase_retired_headers_close_with_their_refusal() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    for address_only in [false, true] {
        let (ticket, _) = start(address_only);
        let retired = fragment(ticket, "UR:VV-SIGN-REQUEST/public");
        assert_eq!(
            retired.effects & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
            LIFECYCLE_EFFECT_UNIFIED_RETIRE
        );
        assert_eq!(
            snapshot(ticket).refusal,
            VaultNativeStatus::RetiredRequest as u32
        );
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
    let (ticket, _) = start(false);
    let unknown = fragment(ticket, "ur:vv-future/a");
    assert_eq!(
        unknown.effects & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    assert_eq!(
        snapshot(ticket).refusal,
        VaultNativeStatus::UnsupportedVersion as u32
    );
    let notice = crate::vault_flow_notice(ticket);
    // SAFETY: The buffer is released once below.
    let text = unsafe { std::slice::from_raw_parts(notice.data, notice.len) };
    assert!(
        std::str::from_utf8(text)
            .unwrap()
            .contains("unsupported_version")
    );
    // SAFETY: The pointer came from this library and is released once here.
    unsafe { crate::vault_mobile_free(notice) };
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn consumed_ready_state_ignores_later_mailbox_failure() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    assert_eq!(
        crate::round_abi::adopt_unified_round_ticket(ticket).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
        VaultNativeStatus::Ok
    );
    let expected = snapshot(ticket).expected_fragments;
    assert_eq!(
        report(ticket, FLOW_REPORT_READY, expected, expected).effects,
        LIFECYCLE_EFFECT_UNIFIED_CHANGED
    );
    let ready = snapshot(ticket);
    assert_eq!(
        crate::vault_flow_consume(ticket, ready.revision),
        FLOW_CONSUME_CONSUMED
    );
    let failed = report(ticket, FLOW_REPORT_FAILURE, FLOW_CODE_CANCELLED, 0);
    assert_eq!(failed.status, VaultNativeStatus::Ok);
    assert_eq!(failed.effects, 0);
    let after = snapshot(ticket);
    assert_eq!(after.flags & FLOW_FLAG_MAILBOX_FAULT, 0);
    assert_eq!(after.revision, ready.revision);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn cancelled_during_adoption_accepts_hidden_and_allows_fresh_scan() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);
    let pending = event(
        ticket,
        LIFECYCLE_UNIFIED_CANCEL,
        FRONT | VAULT_FACT_DELIBERATE,
    );
    assert_eq!(pending.effects, 0);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_TRANSFERRING);
    let hidden = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(
        selected.effects & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    let done = event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT);
    assert_eq!(done.status, VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(
        crate::vault_round_cancel_intake(adopted.scan),
        VaultNativeStatus::Ok
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let (next, started) = start(false);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    finish_close(next, true, false);
}

#[test]
fn background_retirement_closes_an_open_scan_and_drops_the_neutral_owner() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    // Leave foreground facts off: the lifecycle event retires the work ticket.
    let retired = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_BACKGROUND,
        5,
        VAULT_FACT_DEVICE_SAFE,
        30,
    );
    assert_eq!(
        retired.effects & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
    // The neutral owner was released so a later start is not blocked.
    let session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .unwrap();
    assert!(matches!(session.state, SessionState::Idle));
    drop(session);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}
