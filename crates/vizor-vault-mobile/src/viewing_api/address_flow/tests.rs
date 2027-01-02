use super::*;
use crate::viewing_api::session::tests::payload;

const FRONT: u32 = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;
const REGISTER: u32 = 0;
const RETIRE: u32 = LIFECYCLE_EFFECT_FLOW_RETIRE;
const CHANGED: u32 = SCAN_SIGNAL_FLOW_CHANGED;
const BUDGET: u64 = 120_000;

fn install_viewing() {
    crate::install_viewing_for_test(payload().as_slice());
}

fn own_address() -> String {
    crate::public_orchard_address(
        selected_network(),
        &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
        [0; 11],
    )
    .unwrap()
}

fn at(now: u64, event: u32, facts: u32, ticket: u64) -> VaultLifecycleResult {
    if event == LIFECYCLE_CAMERA_CLOSED {
        crate::viewing_api::camera::test_finish_flow_camera(ticket);
    }
    let mut result = vault_lifecycle_event(event, now, facts, ticket);
    result.dirty_owners &= !crate::viewing_api::lifecycle::VAULT_DIRTY_CAMERA;
    result.effects &=
        !(LIFECYCLE_EFFECT_CAMERA_CLOSE | crate::viewing_api::camera::SCAN_SIGNAL_CAMERA_CHANGED);
    result
}

fn send(event: u32, ticket: u64) -> VaultLifecycleResult {
    at(1, event, FRONT, ticket)
}

fn fragment(ticket: u64, text: &[u8]) -> VaultLifecycleResult {
    // SAFETY: The borrowed bytes remain readable for this call.
    unsafe { vault_flow_fragment(ticket, text.as_ptr(), text.len()) }
}

fn phase(ticket: u64) -> u32 {
    vault_flow_snapshot(ticket).phase
}

fn refusal(ticket: u64) -> u32 {
    vault_flow_snapshot(ticket).refusal
}

fn session_idle() -> bool {
    native_api::with_owner(|session| session.is_idle()).unwrap()
}

fn begun() -> u64 {
    let ticket = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    assert_ne!(ticket, 0);
    let started = send(LIFECYCLE_SCAN_START, ticket);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!(started.scan_commands(), REGISTER);
    assert_ne!(
        crate::viewing_api::camera::test_start_flow_camera(
            ticket,
            crate::viewing_api::camera::VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS
        ),
        0
    );
    ticket
}

fn scanned() -> u64 {
    let ticket = begun();
    let accepted = fragment(ticket, own_address().as_bytes());
    assert_eq!(accepted.scan_commands(), LIFECYCLE_EFFECT_CAMERA_CLOSE);
    ticket
}

fn verifying() -> u64 {
    let ticket = scanned();
    assert_eq!(send(LIFECYCLE_CAMERA_CLOSED, ticket).scan_commands(), 0);
    let verify = send(LIFECYCLE_ADDRESS_VERIFY, ticket);
    assert_eq!(verify.scan_commands(), LIFECYCLE_EFFECT_ADDRESS_VERIFY);
    ticket
}

/// A flow in each open phase, reached the way native reaches it.
fn open_in(phase_wanted: u32) -> u64 {
    let ticket = match phase_wanted {
        FLOW_SCANNING => begun(),
        FLOW_STOPPING => scanned(),
        FLOW_CANDIDATE => {
            let ticket = scanned();
            send(LIFECYCLE_CAMERA_CLOSED, ticket);
            ticket
        }
        FLOW_VERIFYING => verifying(),
        _ => {
            let ticket = verifying();
            assert_eq!(vault_address_verify(ticket).status, VaultNativeStatus::Ok);
            assert_eq!(send(LIFECYCLE_WORK_DONE, ticket).scan_commands(), CHANGED);
            ticket
        }
    };
    assert_eq!(phase(ticket), phase_wanted);
    ticket
}

/// Reports everything a closing flow still waits for, then ends the ticket.
fn finish(ticket: u64) {
    send(LIFECYCLE_WORK_DONE, ticket);
    send(LIFECYCLE_EFFECTS_DONE, ticket);
    send(LIFECYCLE_HIDDEN, ticket);
    assert_eq!(phase(ticket), FLOW_CLOSED);
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn a_check_runs_from_scan_to_result_and_closes_once_hidden() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let ticket = begun();
    for ignored in [
        b"zcash:invalid".as_slice(),
        b"not an address",
        "\u{ac00}".as_bytes(),
        b"",
        &[b'a'; address_api::MAX_CANDIDATE_BYTES + 1],
    ] {
        assert_eq!(fragment(ticket, ignored).scan_commands(), 0);
        assert_eq!(phase(ticket), FLOW_SCANNING);
    }
    assert_eq!(
        send(LIFECYCLE_ADDRESS_VERIFY, ticket).status,
        VaultNativeStatus::Pending
    );
    let address = own_address();
    assert_eq!(
        fragment(ticket, address.as_bytes()).scan_commands(),
        LIFECYCLE_EFFECT_CAMERA_CLOSE
    );
    // A second frame, or a verify before the capture drained, changes nothing.
    assert_eq!(
        fragment(ticket, address.as_bytes()).status,
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        send(LIFECYCLE_ADDRESS_VERIFY, ticket).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(phase(ticket), FLOW_STOPPING);
    send(LIFECYCLE_CAMERA_CLOSED, ticket);

    let verify = at(1_000, LIFECYCLE_ADDRESS_VERIFY, FRONT, ticket);
    assert_eq!(verify.scan_commands(), LIFECYCLE_EFFECT_ADDRESS_VERIFY);
    assert_eq!(verify.wake_ms, BUDGET);
    let result = vault_address_verify(ticket);
    assert_eq!((result.status, result.verdict), (VaultNativeStatus::Ok, 1));
    assert_eq!(
        &result.original_address[..result.address_len as usize],
        address.as_bytes()
    );
    // The candidate served its one check.
    assert_eq!(
        vault_address_verify(ticket).status,
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        phase(ticket),
        FLOW_VERIFYING,
        "only native's report shows it"
    );
    assert_eq!(send(LIFECYCLE_WORK_DONE, ticket).scan_commands(), CHANGED);
    assert_eq!(phase(ticket), FLOW_PRESENTING);
    // A shown result has no deadline.
    assert_eq!(
        at(BUDGET * 9, LIFECYCLE_WAKE, FRONT, 0).scan_commands() & RETIRE,
        0
    );

    // A hidden acknowledgement never closes a check on its own.
    assert_eq!(
        send(LIFECYCLE_HIDDEN, ticket).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(send(LIFECYCLE_SCAN_CANCEL, ticket).scan_commands(), RETIRE);
    assert_eq!(
        send(LIFECYCLE_EFFECTS_DONE, ticket).scan_commands(),
        CHANGED
    );
    assert_eq!((phase(ticket), refusal(ticket)), (FLOW_DRAINED, 0));
    assert_eq!(send(LIFECYCLE_HIDDEN, ticket).scan_commands(), CHANGED);
    assert_eq!(phase(ticket), FLOW_CLOSED);
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn a_cancel_in_every_phase_erases_at_once_and_only_a_healthy_one_skips_the_cover() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    for open in FLOW_SCANNING..=FLOW_PRESENTING {
        for (event, facts, covered) in [
            (LIFECYCLE_SCAN_CANCEL, FRONT, false),
            (LIFECYCLE_SCAN_CANCEL, VAULT_FACT_DEVICE_SAFE, true),
            (LIFECYCLE_FLOW_END, FRONT, true),
        ] {
            let ticket = open_in(open);
            let closed = at(2, event, facts, ticket);
            let expected = if covered { CLOSE_EFFECTS } else { RETIRE };
            assert_eq!(
                closed.scan_commands(),
                expected,
                "phase {open} event {event}"
            );
            assert!(session_idle(), "the candidate does not wait for native");
            assert_eq!((phase(ticket), refusal(ticket)), (FLOW_CLOSING, 0));
            // A repeated cancel owes nothing new. A later forced end covers.
            assert_eq!(send(LIFECYCLE_SCAN_CANCEL, ticket).scan_commands(), 0);
            let cover = if covered {
                0
            } else {
                LIFECYCLE_EFFECT_FLOW_COVER
            };
            assert_eq!(send(LIFECYCLE_FLOW_END, ticket).scan_commands(), cover);
            assert_eq!(send(LIFECYCLE_FLOW_END, ticket).scan_commands(), 0);
            finish(ticket);
        }
    }
}

#[test]
fn leaving_the_foreground_closes_a_private_check_in_the_same_event() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    for open in FLOW_SCANNING..=FLOW_PRESENTING {
        for event in [LIFECYCLE_INACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_LOCK_NOW] {
            let ticket = open_in(open);
            let left = at(2, event, VAULT_FACT_DEVICE_SAFE, 30);
            assert_eq!(left.scan_commands() & CLOSE_EFFECTS, CLOSE_EFFECTS);
            assert!(session_idle());
            assert_eq!(phase(ticket), FLOW_CLOSING);
            // The next event does not repeat effects native received.
            assert_eq!(
                at(3, LIFECYCLE_INACTIVE, FRONT, 0).scan_commands() & CLOSE_EFFECTS,
                0
            );
            finish(ticket);
            for now in 4..8 {
                at(now, LIFECYCLE_DRAIN, 0, 0);
                at(now, LIFECYCLE_WAKE, FRONT, 0);
            }
            install_viewing();
            at(9, LIFECYCLE_ACTIVE, FRONT, 0);
        }
    }
}

#[test]
fn an_adopted_check_survives_inactivity_and_closes_in_the_background() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let address = own_address();
    let ticket = crate::viewing_api::unified_flow::test_begin_unified(None);
    // Another work ticket and an unknown ticket cannot adopt this flow.
    let other = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    assert_eq!(
        crate::vault_unified_scan_adopt_address(other),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        crate::vault_unified_scan_adopt_address(u64::MAX),
        VaultNativeStatus::Pending
    );
    assert_eq!(vault_work_end(other), VaultNativeStatus::Ok);
    let scanned = fragment(ticket, address.as_bytes());
    assert_eq!(scanned.scan_commands(), LIFECYCLE_EFFECT_CAMERA_CLOSE);
    assert_eq!(
        crate::vault_lifecycle_event(
            crate::viewing_api::unified_flow::LIFECYCLE_UNIFIED_CAMERA_CLOSED,
            1,
            FRONT,
            ticket,
        )
        .status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_unified_scan_adopt_address(ticket),
        VaultNativeStatus::Ok
    );
    assert_eq!(phase(ticket), FLOW_CANDIDATE);

    send(LIFECYCLE_ADDRESS_VERIFY, ticket);
    assert_eq!(vault_address_verify(ticket).verdict, 1);
    send(LIFECYCLE_WORK_DONE, ticket);
    let inactive = at(2, LIFECYCLE_INACTIVE, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(inactive.scan_commands() & CLOSE_EFFECTS, 0);
    assert_eq!(phase(ticket), FLOW_PRESENTING);
    let background = at(3, LIFECYCLE_BACKGROUND, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(background.scan_commands() & CLOSE_EFFECTS, CLOSE_EFFECTS);
    finish(ticket);
}

#[test]
fn a_late_result_neither_shows_nor_drains_the_check_early() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    // The flow closes before the worker starts, and after it published.
    for published in [false, true] {
        let ticket = verifying();
        if published {
            assert_eq!(vault_address_verify(ticket).status, VaultNativeStatus::Ok);
        }
        send(LIFECYCLE_FLOW_END, ticket);
        if !published {
            let late = vault_address_verify(ticket);
            assert_eq!(late.status, VaultNativeStatus::InvalidHandle);
            assert_eq!(late.address_len, 0);
        }
        // Hidden and retired, yet the worker still holds its result.
        assert_eq!(send(LIFECYCLE_EFFECTS_DONE, ticket).scan_commands(), 0);
        assert_eq!(send(LIFECYCLE_HIDDEN, ticket).scan_commands(), 0);
        assert_eq!(phase(ticket), FLOW_CLOSING);
        assert_eq!(send(LIFECYCLE_WORK_DONE, ticket).scan_commands(), CHANGED);
        assert_eq!(phase(ticket), FLOW_CLOSED);
        crate::viewing_api::camera::test_finish_flow_camera(ticket);
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        // The old ticket cannot touch a replacement.
        let next = begun();
        for event in LIFECYCLE_CAMERA_CLOSED..=LIFECYCLE_EFFECTS_DONE {
            let stale = send(event, ticket);
            assert_eq!(
                (stale.status, stale.scan_commands()),
                (VaultNativeStatus::InvalidHandle, 0)
            );
        }
        assert_eq!(phase(next), FLOW_SCANNING);
        send(LIFECYCLE_SCAN_CANCEL, next);
        finish(next);
    }
}

#[test]
fn a_flow_that_closes_during_derivation_refuses_the_result() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let ticket = verifying();
    // Stand where the worker does between its claim and its publication.
    let (handle, candidate) = {
        let mut owner = owner().lock().unwrap();
        let flow = owner.scans.address_flows.exact(ticket).unwrap();
        flow.claimed = true;
        let candidate =
            native_api::with_owner(|session| session.address_take_candidate(&flow.handle))
                .unwrap()
                .unwrap();
        (flow.handle.clone(), candidate)
    };
    send(LIFECYCLE_SCAN_CANCEL, ticket);
    let late = address_api::verify(&handle, &candidate);
    assert_eq!(late.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(late.address_len, 0);
    finish(ticket);
}

#[test]
fn a_check_without_a_result_ends_at_its_deadline_or_at_the_workers_return() {
    let _guard = crate::global_c_abi_test_guard();
    crate::round_api::freeze_elapsed_time_for_test();
    install_viewing();
    // The worker never returns. The wake, not the worker, ends the check.
    let ticket = verifying();
    let early = at(BUDGET, LIFECYCLE_WAKE, FRONT, 0);
    assert_eq!((early.scan_commands() & RETIRE, early.wake_ms), (0, 1));
    let first_deadline = BUDGET + 1;
    let expired = at(first_deadline, LIFECYCLE_WAKE, FRONT, 0);
    assert_eq!(expired.scan_commands() & CLOSE_EFFECTS, CLOSE_EFFECTS);
    assert_eq!(refusal(ticket), VaultNativeStatus::Expired as u32);
    finish(ticket);

    // It returns after the deadline with a good result nobody may see.
    let ticket = verifying();
    assert_eq!(vault_address_verify(ticket).status, VaultNativeStatus::Ok);
    // The second check starts at the first deadline even when the test
    // driver reports its old timestamp. Give it its own full budget.
    let late = at(first_deadline + BUDGET, LIFECYCLE_WORK_DONE, FRONT, ticket);
    assert_eq!(late.scan_commands() & CLOSE_EFFECTS, CLOSE_EFFECTS);
    assert_eq!(refusal(ticket), VaultNativeStatus::Expired as u32);
    finish(ticket);

    // It never reached the check at all.
    let ticket = verifying();
    assert_eq!(
        send(LIFECYCLE_WORK_DONE, ticket).scan_commands(),
        CLOSE_EFFECTS
    );
    assert_eq!(refusal(ticket), VaultNativeStatus::InvalidHandle as u32);
    finish(ticket);
    assert_eq!(vault_work_faults(), 0, "none of these is a cleanup fault");
}

#[test]
fn a_viewing_change_is_an_ordinary_refusal() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let ticket = verifying();
    let _ = vault_viewing_invalidate();
    let refused = vault_address_verify(ticket).status;
    assert_ne!(refused, VaultNativeStatus::Ok);
    send(LIFECYCLE_WORK_DONE, ticket);
    assert_eq!(refusal(ticket), refused as u32);
    finish(ticket);
    assert_eq!(vault_work_faults(), 0);
}

/// Each debt alone keeps the flow, whichever order the others arrive in.
#[test]
fn each_missing_receipt_keeps_the_flow_open_for_lock() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let receipts = [
        LIFECYCLE_WORK_DONE,
        LIFECYCLE_EFFECTS_DONE,
        LIFECYCLE_HIDDEN,
    ];
    for missing in receipts {
        let ticket = verifying();
        send(LIFECYCLE_FLOW_END, ticket);
        for receipt in receipts.into_iter().filter(|receipt| *receipt != missing) {
            send(receipt, ticket);
        }
        assert_ne!(phase(ticket), FLOW_CLOSED, "without {missing}");
        let next = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
        assert_eq!(
            send(LIFECYCLE_SCAN_START, next).status,
            VaultNativeStatus::Pending
        );
        assert_eq!(vault_work_end(next), VaultNativeStatus::Ok);
        assert_eq!(send(missing, ticket).scan_commands(), CHANGED);
        assert_eq!(phase(ticket), FLOW_CLOSED);
        crate::viewing_api::camera::test_finish_flow_camera(ticket);
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn pir_scans_close_with_a_typed_refusal_without_a_work_fault() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    for prefix in ["zpir1", "zpirtest1"] {
        let ticket = begun();
        let mut bytes = prefix.as_bytes().to_vec();
        bytes.resize(address_api::MAX_CANDIDATE_BYTES + 1, b'q');
        fragment(ticket, &bytes);
        assert_eq!(phase(ticket), FLOW_CLOSING);
        assert_eq!(
            refusal(ticket),
            VaultNativeStatus::HybridNotSupported as u32
        );
        assert!(session_idle());
        assert_eq!(vault_work_faults(), 0);
        finish(ticket);
    }
}

#[test]
fn an_internal_classification_fault_retires_before_camera_completion() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let ticket = begun();
    CLASSIFICATION_FAULT_FOR_TEST.with(|fault| fault.set(Some(VaultNativeStatus::Internal)));
    let rejected = fragment(ticket, b"candidate");
    CLASSIFICATION_FAULT_FOR_TEST.with(|fault| fault.set(None));
    assert_eq!(
        rejected.scan_commands(),
        CLOSE_EFFECTS | LIFECYCLE_EFFECT_CAMERA_CLOSE
    );
    assert_eq!(phase(ticket), FLOW_CLOSING);
    assert_eq!(refusal(ticket), VaultNativeStatus::Internal as u32);
    assert!(session_idle());
    assert_eq!(vault_work_faults(), 1 << VAULT_WORK_ADDRESS_SCAN);
    assert_eq!(
        vault_address_verify(ticket).status,
        VaultNativeStatus::InvalidHandle
    );
    finish(ticket);
}

#[test]
fn a_failed_camera_effect_closes_without_a_fault() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    for open in [FLOW_SCANNING, FLOW_STOPPING] {
        let ticket = open_in(open);
        assert_eq!(
            send(LIFECYCLE_WORK_FAILED, ticket).scan_commands(),
            CLOSE_EFFECTS
        );
        assert_eq!(refusal(ticket), VaultNativeStatus::InvalidHandle as u32);
        finish(ticket);
    }
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn an_unconfirmed_cleanup_or_unreadable_result_is_a_sticky_covered_fault() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let faulty = FRONT | VAULT_FACT_CLEANUP_FAULT;

    let ticket = begun();
    assert_eq!(send(LIFECYCLE_SCAN_CANCEL, ticket).scan_commands(), RETIRE);
    let unconfirmed = at(2, LIFECYCLE_EFFECTS_DONE, faulty, ticket);
    assert_eq!(
        unconfirmed.scan_commands(),
        LIFECYCLE_EFFECT_FLOW_COVER | CHANGED
    );
    assert_eq!(refusal(ticket), VaultNativeStatus::Internal as u32);
    assert_eq!(vault_work_faults(), 1 << VAULT_WORK_ADDRESS_SCAN);
    finish(ticket);
    assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);

    viewing_api::reset_for_test();
    install_viewing();
    let ticket = verifying();
    assert_eq!(vault_address_verify(ticket).status, VaultNativeStatus::Ok);
    let unreadable = at(2, LIFECYCLE_WORK_DONE, faulty, ticket);
    assert_eq!(unreadable.scan_commands(), CLOSE_EFFECTS);
    assert!(session_idle());
    assert_eq!(refusal(ticket), VaultNativeStatus::Internal as u32);
    assert_eq!(vault_work_faults(), 1 << VAULT_WORK_ADDRESS_SCAN);
    finish(ticket);
}

#[test]
fn a_scan_needs_its_own_live_ticket_and_the_foreground() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let refused = |facts, ticket| at(1, LIFECYCLE_SCAN_START, facts, ticket);
    assert_eq!(refused(FRONT, 0).status, VaultNativeStatus::ViewingStale);
    let round = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    assert_eq!(refused(FRONT, round).status, VaultNativeStatus::Pending);
    assert_eq!(vault_work_end(round), VaultNativeStatus::Ok);
    let ticket = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    let hidden = refused(VAULT_FACT_DEVICE_SAFE, ticket);
    assert_eq!(hidden.status, VaultNativeStatus::ViewingStale);
    // No refusal locks the wallet or leaves a session behind.
    assert_eq!((hidden.scan_commands(), hidden.flags), (0, 0));
    assert!(session_idle());
    assert_eq!(refused(FRONT, ticket).scan_commands(), REGISTER);
    assert_eq!(refused(FRONT, ticket).status, VaultNativeStatus::Pending);
    // Ending the ticket takes a flow nobody closed with it.
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    assert!(session_idle());
    assert_eq!(phase(ticket), FLOW_NONE);
}

#[test]
fn a_lost_result_closes_the_check_and_repeats_until_native_reports() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    // The verify effect itself was lost, so no worker will ever report.
    let ticket = verifying();
    lifecycle::lifecycle_delivery_failed();
    let repeated = at(2, LIFECYCLE_WAKE, FRONT, 0);
    assert_eq!(repeated.scan_commands() & CLOSE_EFFECTS, CLOSE_EFFECTS);
    lifecycle::lifecycle_delivery_failed();
    let repeated = at(3, LIFECYCLE_WAKE, FRONT, 0);
    assert_eq!(repeated.scan_commands() & CLOSE_EFFECTS, CLOSE_EFFECTS);
    assert_eq!(
        send(LIFECYCLE_EFFECTS_DONE, ticket).scan_commands(),
        CHANGED
    );
    send(LIFECYCLE_HIDDEN, ticket);
    lifecycle::lifecycle_delivery_failed();
    // The last answer is lost after the flow closed.
    assert_ne!(at(4, LIFECYCLE_WAKE, FRONT, 0).scan_commands() & CHANGED, 0);
    assert_eq!(phase(ticket), FLOW_CLOSED);
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);

    viewing_api::reset_for_test();
    install_viewing();
    let ticket = verifying();
    assert_eq!(vault_address_verify(ticket).status, VaultNativeStatus::Ok);
    assert_eq!(result_undelivered(ticket), VaultNativeStatus::Ok);
    assert!(session_idle());
    send(LIFECYCLE_WORK_DONE, ticket);
    assert_eq!(refusal(ticket), VaultNativeStatus::Internal as u32);
    finish(ticket);
}

#[test]
fn a_poisoned_owner_still_conceals_and_answers() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let ticket = open_in(FLOW_PRESENTING);
    let _ = std::thread::spawn(|| {
        let _held = owner().lock().unwrap();
        panic!("synthetic poison");
    })
    .join();
    let cancelled = send(LIFECYCLE_SCAN_CANCEL, ticket);
    assert_eq!(cancelled.status, VaultNativeStatus::Internal);
    assert_eq!(cancelled.scan_commands(), CLOSE_EFFECTS | CHANGED);
    assert_eq!(
        send(LIFECYCLE_EFFECTS_DONE, ticket).scan_commands(),
        CHANGED
    );
    assert_eq!(
        vault_flow_snapshot(ticket),
        VaultFlowSnapshot {
            status: 0,
            kind: 0,
            phase: FLOW_DRAINED,
            revision: 0,
            unique_fragments: 0,
            expected_fragments: 0,
            guidance: 0,
            detected_network: 0,
            refusal: VaultNativeStatus::Internal as u32,
            flags: 0,
        }
    );
    assert_eq!(
        send(LIFECYCLE_HIDDEN, ticket).status,
        VaultNativeStatus::Internal
    );
}

#[test]
fn real_fragment_with_live_flow_and_no_slot_has_fixed_ignored_reply() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let ticket = begun();
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    let address = own_address();
    let result = fragment(ticket, address.as_bytes());
    assert_eq!(
        result,
        VaultLifecycleResult {
            status: VaultNativeStatus::Ok,
            effects: 0,
            dirty_owners: 0,
            reply: crate::viewing_api::camera::VAULT_CAMERA_FRAME_IGNORED,
            flags: 0,
            ticket: 0,
            wake_ms: 0,
        }
    );
    assert_eq!(phase(ticket), FLOW_SCANNING);
    assert_eq!(
        fragment(ticket, b"zcash:invalid").reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_IGNORED
    );
    send(LIFECYCLE_SCAN_CANCEL, ticket);
    finish(ticket);
}

#[test]
fn real_fragment_invalid_input_returns_progress_while_active() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let ticket = begun();
    let result = fragment(ticket, b"zcash:invalid");
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.scan_commands(), 0);
    assert_eq!(
        result.reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_PROGRESS
    );
    assert_eq!(phase(ticket), FLOW_SCANNING);
    send(LIFECYCLE_SCAN_CANCEL, ticket);
    finish(ticket);
}

#[test]
fn verified_invalid_input_retires_without_global_cover() {
    let _guard = crate::global_c_abi_test_guard();
    install_viewing();
    let ticket = verifying();
    healthy_lock()
        .unwrap()
        .scans
        .address_flows
        .exact(ticket)
        .unwrap()
        .outcome = Some(VaultNativeStatus::InvalidInput);
    let result = send(LIFECYCLE_WORK_DONE, ticket);
    assert_eq!(result.scan_commands(), RETIRE);
    assert_eq!(
        vault_flow_snapshot(ticket).refusal,
        VaultNativeStatus::InvalidInput as u32
    );
    send(LIFECYCLE_EFFECTS_DONE, ticket);
    send(LIFECYCLE_HIDDEN, ticket);
    assert_eq!(phase(ticket), FLOW_CLOSED);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}
