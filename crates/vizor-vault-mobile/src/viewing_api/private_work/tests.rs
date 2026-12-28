use super::*;

const ADDRESS: u32 = 1 << VAULT_WORK_ADDRESS_SCAN;

fn begin() -> u64 {
    let ticket = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    assert_ne!(ticket, 0);
    ticket
}

#[test]
fn inactive_retires_reveals_but_preserves_exact_retained_work() {
    let _guard = crate::lock_process_owner_for_test();
    let address = begin();
    let reveal = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
    let signing = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    let unified = vault_work_begin(VAULT_WORK_UNIFIED_SCAN);
    let credential = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let setup = vault_work_begin(VAULT_WORK_SETUP);
    assert_eq!(
        vault_work_phase(setup, VAULT_WORK_PHASE_RETAINED),
        VaultNativeStatus::Ok
    );
    let retained = [signing, unified, credential, setup];
    assert!(retained.iter().all(|ticket| *ticket != 0));
    let decision = crate::viewing_api::lifecycle::tests::auto_lock_event(
        super::super::lifecycle::LIFECYCLE_INACTIVE,
        100,
        1,
        0,
    );
    assert_eq!(decision.lock, 0);
    for ticket in [address, reveal] {
        assert_eq!(vault_work_retirement(ticket), VAULT_WORK_RETIRE_INACTIVE);
    }
    for ticket in retained {
        assert_eq!(vault_work_retirement(ticket), 0);
    }
    assert_eq!(vault_work_begin(VAULT_WORK_CREDENTIAL), 0);
    // Foreground never revives a retired ticket or silently drops debt.
    crate::viewing_api::lifecycle::tests::auto_lock_event(
        super::super::lifecycle::LIFECYCLE_ACTIVE,
        110,
        1,
        0,
    );
    assert_eq!(vault_work_retirement(address), VAULT_WORK_RETIRE_INACTIVE);
    assert_eq!(
        vault_work_phase(address, VAULT_WORK_PHASE_RETAINED),
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(vault_work_pending(), (1 << (VAULT_WORK_SETUP + 1)) - 2);
    for ticket in [address, reveal, signing, unified, credential, setup] {
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    }
    assert_eq!(vault_work_pending(), 0);
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn background_retires_retained_work_during_grace_without_claiming_cleanup() {
    let _guard = crate::lock_process_owner_for_test();
    let signing = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    let result = crate::viewing_api::lifecycle::tests::auto_lock_event(
        super::super::lifecycle::LIFECYCLE_BACKGROUND,
        1_000,
        1,
        30,
    );
    assert_eq!(result.lock, 0);
    assert_eq!(result.admitted, 0);
    assert_eq!(vault_work_retirement(signing), VAULT_WORK_RETIRE_BACKGROUND);
    assert_eq!(vault_work_pending(), 1 << VAULT_WORK_SIGNING_ROUND);
    assert_eq!(vault_work_begin(VAULT_WORK_SIGNING_ROUND), 0);
    crate::viewing_api::lifecycle::tests::auto_lock_event(
        super::super::lifecycle::LIFECYCLE_ACTIVE,
        1_100,
        1,
        0,
    );
    assert_eq!(vault_work_retirement(signing), VAULT_WORK_RETIRE_BACKGROUND);
    assert_eq!(vault_work_end(signing), VaultNativeStatus::Ok);
    assert_eq!(vault_work_retirement(signing), u32::MAX);
}

#[test]
fn lock_fences_new_registrations_and_retains_exact_cleanup_debt() {
    let _guard = crate::lock_process_owner_for_test();
    let address = begin();
    let signing = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    let result = crate::viewing_api::lifecycle::tests::auto_lock_event(
        super::super::lifecycle::LIFECYCLE_LOCK_NOW,
        1,
        1,
        0,
    );
    assert_eq!(result.lock, 1);
    for ticket in [address, signing] {
        assert_eq!(vault_work_retirement(ticket), VAULT_WORK_RETIRE_LOCK);
    }
    assert_eq!(vault_work_begin(VAULT_WORK_CREDENTIAL), 0);
    assert_eq!(
        vault_work_pending(),
        ADDRESS | 1 << VAULT_WORK_SIGNING_ROUND
    );
    for ticket in [address, signing] {
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    }
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn reveal_cannot_claim_retention_and_phase_cannot_revive_an_old_ticket() {
    let _guard = crate::lock_process_owner_for_test();
    let reveal = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
    assert_eq!(
        vault_work_phase(reveal, VAULT_WORK_PHASE_RETAINED),
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(vault_work_phase(reveal, 0), VaultNativeStatus::InvalidInput);
    assert_eq!(
        vault_work_phase(0, VAULT_WORK_PHASE_PRIVATE),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(vault_work_end(reveal), VaultNativeStatus::Ok);
    let next = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
    assert_ne!(next, reveal);
    assert_eq!(
        vault_work_phase(reveal, VAULT_WORK_PHASE_PRIVATE),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(vault_work_retirement(next), 0);
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn retained_owner_entering_private_phase_while_inactive_is_retired() {
    let _guard = crate::lock_process_owner_for_test();
    let setup = vault_work_begin(VAULT_WORK_SETUP);
    assert_eq!(
        vault_work_phase(setup, VAULT_WORK_PHASE_RETAINED),
        VaultNativeStatus::Ok
    );
    crate::viewing_api::lifecycle::tests::auto_lock_event(
        super::super::lifecycle::LIFECYCLE_INACTIVE,
        100,
        1,
        0,
    );
    assert_eq!(vault_work_retirement(setup), 0);
    assert_eq!(
        vault_work_phase(setup, VAULT_WORK_PHASE_PRIVATE),
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(vault_work_retirement(setup), VAULT_WORK_RETIRE_INACTIVE);
    assert_eq!(
        vault_work_phase(setup, VAULT_WORK_PHASE_RETAINED),
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(vault_work_pending(), 1 << VAULT_WORK_SETUP);
    assert_eq!(vault_work_end(setup), VaultNativeStatus::Ok);
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn exhausted_signed_ticket_range_does_not_reissue_the_last_ticket() {
    let _guard = crate::lock_process_owner_for_test();
    let previous = {
        let mut viewing = owner().lock().unwrap();
        std::mem::replace(
            &mut viewing.lifecycle.private_work.last_ticket,
            i64::MAX as u64,
        )
    };
    let ticket = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    owner().lock().unwrap().lifecycle.private_work.last_ticket = previous;
    assert_eq!(ticket, 0);
    assert_eq!(vault_work_pending(), 0);
}

#[test]
fn registers_and_unregisters_exact_tickets_without_fault() {
    let _guard = crate::lock_process_owner_for_test();
    let first = begin();
    let second = begin();
    assert_ne!(first, second);
    assert_eq!(vault_work_pending(), ADDRESS);
    assert_eq!(vault_work_end(first), VaultNativeStatus::Ok);
    assert_eq!(vault_work_pending(), ADDRESS);
    assert_eq!(vault_work_end(second), VaultNativeStatus::Ok);
    assert_eq!(vault_work_pending(), 0);
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn native_session_fault_refuses_work_but_preserves_its_exact_cleanup() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin();
    let projection = crate::vault_session_snapshot(1);
    assert_eq!(projection.status, VaultNativeStatus::Ok);
    assert_eq!(projection.fault, 1);
    assert_eq!(vault_work_faults(), UNATTRIBUTED);
    assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
    assert_eq!(vault_work_pending(), ADDRESS);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(vault_work_pending(), 0);
    assert_eq!(vault_work_faults(), UNATTRIBUTED);
}

#[test]
fn work_fault_fences_session_admission_and_keeps_each_reported_source() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin();
    assert_eq!(
        vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
        VaultNativeStatus::Ok
    );
    let state = crate::viewing_api::session::test_commands::session_command(
        super::super::session::SESSION_STATE,
        0,
        0,
    );
    assert_ne!(
        state.flags & super::super::session::SESSION_CLEANUP_FAULT,
        0
    );
    let refused = crate::viewing_api::session::test_commands::session_command(
        super::super::session::SESSION_ADMISSION_BEGIN,
        0,
        0,
    );
    assert_eq!(refused.status, VaultNativeStatus::Internal);
    assert_eq!(vault_work_faults(), ADDRESS);
    assert_eq!(crate::vault_session_snapshot(1).fault, 1);
    assert_eq!(vault_work_faults(), ADDRESS | UNATTRIBUTED);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(vault_work_faults(), ADDRESS | UNATTRIBUTED);
}

#[test]
fn session_cleanup_failure_is_the_same_fault_seen_by_private_work() {
    let _guard = crate::lock_process_owner_for_test();
    let failed = crate::viewing_api::session::test_commands::session_command(
        super::super::session::SESSION_CLEANUP_FAILED,
        0,
        0,
    );
    assert_eq!(failed.status, VaultNativeStatus::Internal);
    assert_ne!(
        failed.flags & super::super::session::SESSION_CLEANUP_FAULT,
        0
    );
    assert_eq!(vault_work_faults(), UNATTRIBUTED);
    assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
    assert_eq!(crate::vault_session_snapshot(0).fault, 1);
}

#[test]
fn reported_fault_refuses_new_work_and_survives_every_end() {
    let _guard = crate::lock_process_owner_for_test();
    let pending = begin();
    assert_eq!(
        vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_work_faults(), ADDRESS);
    assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
    // Ending the faulted work's registration never clears the latch.
    assert_eq!(vault_work_end(pending), VaultNativeStatus::Ok);
    assert_eq!(vault_work_pending(), 0);
    assert_eq!(vault_work_faults(), ADDRESS);
}

#[test]
fn lock_and_viewing_invalidation_do_not_clear_the_latch() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin();
    assert_eq!(
        vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
        VaultNativeStatus::Ok
    );
    let _ = crate::vault_viewing_invalidate();
    assert_eq!(vault_work_pending(), ADDRESS);
    assert_eq!(vault_work_faults(), ADDRESS);
    assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(vault_work_pending(), 0);
    assert_eq!(vault_work_faults(), ADDRESS);
}

#[test]
fn poisoned_secret_cleanup_preserves_registered_work_and_fault_receipts() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin();
    assert_eq!(
        vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
        VaultNativeStatus::Ok
    );
    let _ = std::thread::spawn(|| {
        let _held = owner().lock();
        panic!("poison the viewing owner for this test");
    })
    .join();
    assert!(super::super::cleanup_if_poisoned());
    assert!(super::super::cleanup_if_poisoned());
    let viewing = super::super::cleanup_lock();
    assert_eq!(viewing.lifecycle.private_work.pending.len(), 1);
    assert_eq!(viewing.lifecycle.private_work.pending[0].ticket, ticket);
    assert_eq!(
        viewing.lifecycle.private_work.pending[0].kind,
        VAULT_WORK_ADDRESS_SCAN
    );
    assert_eq!(viewing.lifecycle.session_control.cleanup_faults(), ADDRESS);
    drop(viewing);
    assert_eq!(vault_work_faults(), u32::MAX);
    assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
}

#[test]
fn unknown_end_or_kind_latches_an_unattributed_fault() {
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(vault_work_end(0), VaultNativeStatus::InvalidHandle);
    assert_eq!(vault_work_faults(), UNATTRIBUTED);
    reset_for_test();

    let ticket = begin();
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::InvalidHandle);
    assert_eq!(vault_work_faults(), UNATTRIBUTED);
    assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
}

#[test]
fn unknown_kind_is_refused_or_latched() {
    let _guard = crate::lock_process_owner_for_test();
    for kind in [0, VAULT_WORK_SETUP + 1, u32::MAX] {
        assert_eq!(vault_work_begin(kind), 0);
    }
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(vault_work_fault(7), VaultNativeStatus::InvalidInput);
    assert_eq!(vault_work_faults(), UNATTRIBUTED);
}

#[test]
fn pending_registrations_are_bounded() {
    let _guard = crate::lock_process_owner_for_test();
    let tickets: Vec<u64> = (0..MAX_PENDING).map(|_| begin()).collect();
    assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
    for ticket in tickets {
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    }
    assert_eq!(vault_work_faults(), 0);
    begin();
}

#[test]
fn poisoned_registry_reads_as_faulted_and_refuses_work() {
    let _guard = crate::lock_process_owner_for_test();
    let _ = std::thread::spawn(|| {
        let _held = owner().lock();
        panic!("poison the registry for this test");
    })
    .join();
    assert!(owner().is_poisoned());
    assert_eq!(vault_work_faults(), u32::MAX);
    assert_eq!(vault_work_pending(), u32::MAX);
    assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
    assert_eq!(
        vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
        VaultNativeStatus::Internal
    );
}

#[test]
fn poisoned_session_cannot_report_registered_secret_work_as_live() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
    assert_ne!(ticket, 0);
    assert_eq!(vault_work_retirement(ticket), 0);
    let _ = std::thread::spawn(|| {
        let _held = crate::OWNER.get().unwrap().lock();
        panic!("poison the session owner for this test");
    })
    .join();
    assert!(!owner().is_poisoned());
    assert_eq!(vault_work_retirement(ticket), u32::MAX);
    // Unknown liveness is not an end receipt; exact native drain still owes end.
    assert_eq!(vault_work_pending(), 1 << VAULT_WORK_SECRET_REVEAL);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(vault_work_pending(), 0);
    assert_eq!(vault_work_retirement(ticket), u32::MAX);
}
