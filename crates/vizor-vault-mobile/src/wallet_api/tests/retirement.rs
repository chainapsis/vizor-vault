use super::*;

#[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
#[test]
fn read_grant_retirement_clears_the_original_owner_slot() {
    let _serial = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (mut current, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let mut intent = [42; 33];
    intent[0] = 1;
    for retirement in 0..4 {
        let session = call(15, [&[]; 8]).extra;
        let (next, granted) = reauthorize(
            &root,
            &current.doc,
            &current.counter,
            b"012345",
            &intent,
            &session,
        );
        assert_eq!(granted.code, OK);
        let (address, deadline) = {
            let gate = gate().unwrap();
            let (token, auth) = gate.read.as_ref().unwrap();
            assert_eq!(token.as_slice(), granted.token.as_slice());
            (token.as_ptr(), auth.deadline)
        };
        match retirement {
            0 => assert_eq!(
                call(
                    5,
                    [
                        &root,
                        &next.doc,
                        &[],
                        &[],
                        &intent,
                        &[],
                        &[],
                        &granted.token
                    ],
                )
                .code,
                OK,
            ),
            1 => assert_eq!(
                call(10, [&[], &[], &[], &[], &[], &[], &granted.token, &[]]).code,
                OK,
            ),
            2 => expire_pending(deadline).unwrap(),
            3 => invalidate_pending(),
            _ => unreachable!(),
        }
        let retired = gate().unwrap();
        assert!(retired.read.is_none());
        // SAFETY: The process-wide Gate remains allocated, and its mutex
        // excludes mutation. Observe storage, never a moved Rust value.
        let bytes = unsafe { crate::secret_memory::snapshot(address, 32) };
        assert!(
            bytes.iter().all(|byte| *byte == 0),
            "read-grant retirement {retirement} left the original owner slot uncleared",
        );
        drop(retired);
        current = next;
    }
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn replacement_lock_waits_for_detached_recovery_draft_destruction() {
    for release_event in [4, 5] {
        let _serial = crate::global_c_abi_test_guard();
        let draft = crate::vault_custody_create();
        assert_eq!(draft.status, VaultNativeStatus::Ok);
        let transition = crate::viewing_api::session::test_commands::session_command;
        let original = transition(2, 0, 0);
        assert_eq!(original.status, VaultNativeStatus::Ok);
        let original_id = original.ticket;
        let (state, wake) = RETIREMENT_PAUSE.get_or_init(Default::default);
        *state.lock().unwrap() = RetirementPause {
            armed: true,
            ..RetirementPause::default()
        };
        let worker = std::thread::spawn(move || transition(3, 1, original_id).status);
        let paused = state.lock().unwrap();
        let (paused, timeout) = wake
            .wait_timeout_while(paused, Duration::from_secs(10), |state| !state.reached)
            .unwrap();
        let reached = !timeout.timed_out();
        drop(paused);
        let observed = std::panic::catch_unwind(|| {
            assert!(reached);
            assert!(workers_pending());
            assert!(!crate::vault_api::has_draft(Instant::now()));
            let words = crate::vault_custody_words(draft.lease);
            let status = words.status;
            // SAFETY: This failed ABI result is owned and released once.
            unsafe { crate::vault_mobile_free(words.response) };
            assert_eq!(status, VaultNativeStatus::InvalidLease);
            assert_eq!(
                transition(release_event, 2, original_id).status,
                VaultNativeStatus::Ok
            );
            let now = 3;
            let replacement = transition(2, now, 0);
            assert_eq!(replacement.status, VaultNativeStatus::Ok);
            assert_ne!(replacement.ticket, original_id);
            assert_eq!(
                transition(3, now + 1, replacement.ticket).status,
                VaultNativeStatus::Pending
            );
            assert_eq!(
                transition(12, now + 1, replacement.ticket).status,
                VaultNativeStatus::ViewingStale
            );
            assert_eq!(
                crate::vault_custody_create().status,
                VaultNativeStatus::Pending
            );
            (replacement.ticket, now)
        });
        state.lock().unwrap().released = true;
        wake.notify_all();
        let old_status = worker.join().unwrap();
        let (replacement, now) = observed.unwrap();
        assert_eq!(old_status, VaultNativeStatus::ViewingStale);
        assert!(!workers_pending());
        assert_eq!(
            transition(3, now + 2, replacement).status,
            VaultNativeStatus::Ok
        );
        assert_eq!(
            transition(12, now + 3, replacement).status,
            VaultNativeStatus::Ok
        );
    }
}

#[test]
fn expired_executor_keeps_detached_recovery_draft_in_the_successor_drain() {
    let _serial = crate::global_c_abi_test_guard();
    let draft = crate::vault_custody_create();
    assert_eq!(draft.status, VaultNativeStatus::Ok);
    let transition = crate::viewing_api::session::test_commands::session_command;
    let original = transition(2, 0, 0);
    assert_eq!(original.status, VaultNativeStatus::Ok);
    // Retain a real production-detached draft while its executor is idle
    // between polls; expiration must not mistake the empty Draft slot for drain.
    let retired = transition_gate().unwrap().invalidate_for_lock();
    assert!(workers_pending());
    assert_eq!(
        transition(3, 120_000, original.ticket).status,
        VaultNativeStatus::Expired
    );
    let replacement = transition(2, 120_001, 0);
    assert_eq!(replacement.status, VaultNativeStatus::Ok);
    assert_eq!(
        transition(3, 120_002, replacement.ticket).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        transition(12, 120_003, replacement.ticket).status,
        VaultNativeStatus::ViewingStale
    );
    drop(retired);
    assert_eq!(
        transition(3, 120_004, replacement.ticket).status,
        VaultNativeStatus::Ok
    );
    let fresh = crate::vault_custody_create();
    assert_eq!(fresh.status, VaultNativeStatus::Ok);
    assert_eq!(
        transition(3, 120_005, original.ticket).status,
        VaultNativeStatus::ViewingStale
    );
    let words = crate::vault_custody_words(fresh.lease.clone());
    let status = words.status;
    // SAFETY: Release this exact result once, without exposing the word packet.
    unsafe { crate::vault_mobile_free(words.response) };
    assert_eq!(status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_custody_abort(fresh.lease),
        VaultNativeStatus::Ok
    );
}

#[test]
fn replacement_lock_waits_for_detached_staged_unlock_payload() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
    let _prepared = staged_action(&root, &added.doc, &added.counter, b"012345", 1, &[]);
    assert!(matches!(
        gate().unwrap().entry.as_ref(),
        Some((
            _,
            Entry::Prepared(Prepared {
                publication: Publication::Open(..),
                ..
            })
        ))
    ));
    assert!(!workers_pending());
    let transition = crate::viewing_api::session::test_commands::session_command;
    let original = transition(2, 0, 0);
    assert_eq!(original.status, VaultNativeStatus::Ok);
    let (state, wake) = RETIREMENT_PAUSE.get_or_init(Default::default);
    *state.lock().unwrap() = RetirementPause {
        armed: true,
        ..RetirementPause::default()
    };
    let original_id = original.ticket;
    let worker = std::thread::spawn(move || transition(3, 1, original_id).status);
    let paused = state.lock().unwrap();
    let (paused, timeout) = wake
        .wait_timeout_while(paused, Duration::from_secs(10), |state| !state.reached)
        .unwrap();
    let reached = !timeout.timed_out();
    drop(paused);
    // Do not strand the paused worker if an assertion fails.
    let observed = std::panic::catch_unwind(|| {
        assert!(reached);
        assert!(gate().unwrap().entry.is_none());
        assert!(
            workers_pending(),
            "detached opened wallet still owns a drain claim"
        );
        assert_eq!(transition(4, 2, original_id).status, VaultNativeStatus::Ok);
        let replacement = transition(2, 3, 0);
        assert_eq!(replacement.status, VaultNativeStatus::Ok);
        assert_ne!(replacement.ticket, original_id);
        assert_eq!(
            transition(3, 4, replacement.ticket).status,
            VaultNativeStatus::Pending
        );
        assert_eq!(
            transition(12, 4, replacement.ticket).status,
            VaultNativeStatus::ViewingStale
        );
        replacement.ticket
    });
    state.lock().unwrap().released = true;
    wake.notify_all();
    let old_status = worker.join().unwrap();
    let replacement = observed.unwrap();
    assert_eq!(old_status, VaultNativeStatus::ViewingStale);
    assert!(!workers_pending());
    assert_eq!(transition(3, 5, replacement).status, VaultNativeStatus::Ok);
    assert_eq!(transition(12, 6, replacement).status, VaultNativeStatus::Ok);
    assert!(gate().unwrap().entry.is_none());
}

#[test]
fn lock_waits_for_claimed_ack_material_outside_gate() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
    let now = clock();
    let reserved = call(
        2,
        [&root, &added.doc, &added.counter, &[], &[], &now, &[], &[1]],
    );
    let prepared = call(
        3,
        [
            &root,
            &added.doc,
            &reserved.counter,
            b"012345",
            &[],
            &now,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(prepared.code, PENDING);
    // Freeze at the actual claim boundary, before ACK begins deriving/publishing.
    let (worker, _, _, claimed) = claim(&prepared.token).unwrap();
    assert_eq!(
        call(6, [&[]; 8]).code,
        PENDING,
        "Lock must drain the detached ACK entropy owner"
    );
    drop(claimed);
    drop(worker);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

fn assert_poisoned_lock_drops_prepared_wallet(event: Option<u32>) {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
    let _prepared = staged_action(&root, &added.doc, &added.counter, b"012345", 1, &[]);
    assert!(matches!(
        gate().unwrap().entry.as_ref(),
        Some((
            _,
            Entry::Prepared(Prepared {
                publication: Publication::Open(..) | Publication::Opening(..),
                ..
            })
        ))
    ));
    let ticket = if event == Some(3) {
        let claim = crate::viewing_api::session::test_commands::session_command(2, 0, 0);
        assert_eq!(claim.status, VaultNativeStatus::Ok);
        claim.ticket
    } else {
        0
    };
    crate::vault_api::poison_with_draft_for_test();
    let status = match event {
        Some(event) => {
            crate::viewing_api::session::test_commands::session_command(event, 1, ticket).status
        }
        None => selection::lock(),
    };
    assert_eq!(status, VaultNativeStatus::Internal);
    assert!(
        gate().unwrap().entry.is_none(),
        "failed Lock must drop the prepared decrypted wallet"
    );
    crate::vault_api::assert_draft_empty_for_test();
    assert!(crate::ensure_custody_healthy().is_err());
}

#[test]
fn poisoned_lock_sync_drops_prepared_wallet() {
    assert_poisoned_lock_drops_prepared_wallet(None);
}
#[test]
fn poisoned_lock_claim_drops_prepared_wallet() {
    assert_poisoned_lock_drops_prepared_wallet(Some(2));
}
#[test]
fn poisoned_lock_step_drops_prepared_wallet() {
    assert_poisoned_lock_drops_prepared_wallet(Some(3));
}

fn assert_poisoned_lock_gate_erases_viewing_and_recovery_draft(event: Option<u32>) {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    crate::install_viewing_for_test(material().as_slice());
    let draft = crate::vault_custody_create();
    assert_eq!(draft.status, VaultNativeStatus::Ok);
    // Lock now: the product path that fences before any claim.
    let fence = crate::viewing_api::lifecycle::tests::auto_lock_event(4, 0, 1, 0);
    assert_eq!(fence.lock, 1);
    let ticket = if event == Some(3) {
        let claim = crate::viewing_api::session::test_commands::session_command(2, 0, 0);
        assert_eq!(claim.status, VaultNativeStatus::Ok);
        claim.ticket
    } else {
        0
    };
    assert!(
        std::panic::catch_unwind(|| {
            let _gate = GATE.get().unwrap().lock().unwrap();
            panic!("test-only wallet gate poison");
        })
        .is_err()
    );
    let status = match event {
        Some(event) => {
            crate::viewing_api::session::test_commands::session_command(event, 1, ticket).status
        }
        None => selection::lock(),
    };
    let viewing = crate::vault_viewing_status();
    // Restore only the test-owned poison after recording the real cleanup.
    // Other tests share this process; normal admission never clears it.
    GATE.get().unwrap().clear_poison();
    assert_eq!(status, VaultNativeStatus::Internal);
    assert_eq!(viewing, VaultNativeStatus::ViewingUnavailable);
    crate::vault_api::assert_draft_empty_for_test();
}

#[test]
fn poisoned_lock_gate_still_erases_viewing_and_recovery_draft() {
    assert_poisoned_lock_gate_erases_viewing_and_recovery_draft(None);
}

#[test]
fn poisoned_lock_gate_abi_step_erases_viewing_and_recovery_draft() {
    assert_poisoned_lock_gate_erases_viewing_and_recovery_draft(Some(3));
}

#[test]
fn poisoned_lock_gate_abi_claim_erases_viewing_and_recovery_draft() {
    assert_poisoned_lock_gate_erases_viewing_and_recovery_draft(Some(2));
}

#[test]
fn poisoned_lock_claim_retires_registered_setup_without_erasing_its_debt() {
    use crate::viewing_api::private_work::{
        VAULT_WORK_RETIRE_LOCK, VAULT_WORK_SETUP, vault_work_begin, vault_work_end,
        vault_work_pending, vault_work_retirement,
    };
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    crate::install_viewing_for_test(material().as_slice());
    let setup = vault_work_begin(VAULT_WORK_SETUP);
    assert_ne!(setup, 0);
    assert_eq!(vault_work_retirement(setup), 0);
    assert!(
        std::panic::catch_unwind(|| {
            let _gate = GATE.get().unwrap().lock().unwrap();
            panic!("test-only wallet gate poison");
        })
        .is_err()
    );
    let status = crate::viewing_api::session::test_commands::session_command(2, 0, 0).status;
    let retirement = vault_work_retirement(setup);
    let pending = vault_work_pending();
    let still_poisoned = GATE.get().unwrap().is_poisoned();
    // Only this fixture may clear its own poison after observations.
    GATE.get().unwrap().clear_poison();
    assert_eq!(status, VaultNativeStatus::Internal);
    assert!(still_poisoned);
    assert_eq!(retirement, VAULT_WORK_RETIRE_LOCK);
    assert_eq!(pending, 1 << VAULT_WORK_SETUP);
    assert_eq!(vault_work_end(setup), VaultNativeStatus::Ok);
}

fn assert_failed_managed_lock_erases_gate_and_draft(failure: u8) {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
    let _prepared = staged_action(&root, &added.doc, &added.counter, b"012345", 1, &[]);
    assert!(gate().unwrap().entry.is_some());
    assert_eq!(crate::vault_custody_create().status, VaultNativeStatus::Ok);
    let claim = crate::viewing_api::session::test_commands::session_command(
        2,
        if failure == 2 { u64::MAX } else { 0 },
        0,
    );
    if failure == 3 {
        assert_eq!(claim.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::viewing_api::session::test_commands::session_command(3, 1, claim.ticket + 1)
                .status,
            VaultNativeStatus::ViewingStale
        );
        assert!(
            gate().unwrap().entry.is_some(),
            "A stale executor cannot erase the current executor's owner"
        );
        assert_eq!(
            crate::viewing_api::session::test_commands::session_command(3, 2, claim.ticket).status,
            VaultNativeStatus::Ok
        );
        crate::vault_api::assert_draft_empty_for_test();
        return;
    }
    let status = if failure == 2 {
        claim.status
    } else {
        assert_eq!(claim.status, VaultNativeStatus::Ok);
        if failure == 0 {
            crate::viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .set_worker_fault_for_test(true);
        }
        crate::viewing_api::session::test_commands::session_command(
            3,
            if failure == 1 { 120_000 } else { 1 },
            claim.ticket,
        )
        .status
    };
    assert_eq!(
        status,
        if failure == 1 {
            VaultNativeStatus::Expired
        } else {
            VaultNativeStatus::Internal
        }
    );
    assert!(
        gate().unwrap().entry.is_none(),
        "A failed managed Lock must erase prepared Gate authorization"
    );
    crate::vault_api::assert_draft_empty_for_test();
    let state = crate::viewing_api::session::test_commands::session_command(8, 120_001, 0);
    assert_ne!(
        state.flags & 1,
        0,
        "A failed Lock retains its admission fence"
    );
    if failure == 0 {
        assert!(
            crate::viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .worker_faulted()
        );
        assert_ne!(
            crate::viewing_api::session::test_commands::session_command(12, 120_001, claim.ticket)
                .status,
            VaultNativeStatus::Ok
        );
        let retry = crate::viewing_api::session::test_commands::session_command(2, 120_002, 0);
        assert_eq!(retry.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::viewing_api::session::test_commands::session_command(3, 120_003, retry.ticket)
                .status,
            VaultNativeStatus::Internal
        );
    }
}

#[test]
fn failed_managed_lock_round_preflight_erases_gate_and_draft() {
    assert_failed_managed_lock_erases_gate_and_draft(0);
}

#[test]
fn failed_managed_lock_expiry_erases_gate_and_draft() {
    assert_failed_managed_lock_erases_gate_and_draft(1);
}

#[test]
fn failed_managed_lock_claim_overflow_erases_gate_and_draft() {
    assert_failed_managed_lock_erases_gate_and_draft(2);
}

#[test]
fn failed_managed_lock_stale_step_preserves_the_current_executor() {
    assert_failed_managed_lock_erases_gate_and_draft(3);
}

#[test]
fn draining_removal_cancel_or_wrong_command_cleans_exact_transition() {
    let _serial = crate::global_c_abi_test_guard();
    for command in [10, 3, 4] {
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let document = VaultDocument::open(
            &RootRecord::from_protected_record(&root).unwrap(),
            &added.doc,
        )
        .unwrap();
        let read = selection::read_selected(&document).unwrap();
        let staged = staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[]);
        let pending = call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[],
            ],
        );
        assert_eq!(pending.code, PENDING);
        let stopped = call(command, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
        assert_eq!(
            stopped.code, PENDING,
            "a pending ACK keeps its receipt across polls"
        );
        drop(read);
        let cleaned = call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
        assert_eq!(cleaned.code, OK);
        assert_eq!(cleaned.extra.as_slice(), &[COMMITTED_CHANGED]);
        assert!(
            selection::begin_setup().is_ok(),
            "discarded removal must not leave transition set"
        );
    }
    call(6, [&[]; 8]);
}

#[test]
fn next_abi_access_finishes_a_cancelled_keyless_drain_after_worker_release() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let document = VaultDocument::open(
        &RootRecord::from_protected_record(&root).unwrap(),
        &added.doc,
    )
    .unwrap();
    let read = selection::read_selected(&document).unwrap();
    let staged = staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[]);
    assert_eq!(
        call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[]
            ]
        )
        .code,
        PENDING
    );
    assert_eq!(
        call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]).code,
        PENDING
    );
    assert!(matches!(
        gate().unwrap().entry,
        Some((_, Entry::Cancelling(..)))
    ));
    assert_eq!(
        call(7, [&[], &added.doc, &[], &[], &[], &[], &[], &[]]).code,
        OK
    );
    assert!(matches!(
        gate().unwrap().entry,
        Some((_, Entry::Cancelling(..)))
    ));
    drop(read);
    // The original cancel callback can be gone; ordinary admission polls its exact ticket.
    assert_eq!(
        call(7, [&[], &added.doc, &[], &[], &[], &[], &[], &[]]).code,
        OK
    );
    assert!(gate().unwrap().entry.is_none());
    assert!(selection::begin_setup().is_ok());
    call(6, [&[]; 8]);
}

#[test]
fn native_lock_and_inexact_readback_never_publish_wallet_material() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
    let prepared = staged_action(&root, &added.doc, &added.counter, b"012345", 1, &[]);
    assert!(
        matches!(
            gate().unwrap().entry.as_ref(),
            Some((
                _,
                Entry::Prepared(Prepared {
                    publication: Publication::Open(..),
                    ..
                })
            ))
        ),
        "the ABI reached a real opened entropy owner, not a duplicate check"
    );
    let wrong = raw_call(
        4,
        [&[], &prepared.doc, &[], &[], &[], &[], &prepared.token, &[]],
    );
    assert_eq!(wrong.code, INVALID);
    assert!(selection::begin_action().is_err());
    assert_eq!(
        call(10, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
        OK
    );
    let prepared = staged_action(&root, &added.doc, &prepared.counter, b"012345", 1, &[]);
    assert!(matches!(
        gate().unwrap().entry.as_ref(),
        Some((
            _,
            Entry::Prepared(Prepared {
                publication: Publication::Open(..),
                ..
            })
        ))
    ));
    call(6, [&[]; 8]);
    let stale = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    assert_eq!(stale.code, STALE);
    assert!(selection::begin_action().is_err());
}

#[test]
fn staged_unlock_entropy_expires_before_the_next_abi_call() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
    let staged = staged_action(&root, &added.doc, &added.counter, b"012345", 1, &[]);
    assert!(gate().unwrap().entry.is_some());
    gate().unwrap().entry_deadline = Some(Instant::now());
    assert_eq!(
        call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[]
            ]
        )
        .code,
        STALE
    );
    assert!(gate().unwrap().entry.is_none());
    assert!(selection::begin_action().is_err());
    let (_, opened) = round(&root, &staged.doc, &staged.counter, b"012345", &[], 1, &[]);
    assert_eq!(opened.code, OK);
    call(6, [&[]; 8]);
}
