use super::*;
use crate::viewing_api::private_work::{VAULT_WORK_ADDRESS_SCAN, vault_work_begin, vault_work_end};
use vizor_vault_store::native_vault::{VaultDraft, WORD_COUNT};

const FRONT: u32 = VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE | VAULT_FACT_UNCOVERED;

fn payload() -> Zeroizing<Vec<u8>> {
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet).unwrap();
    Zeroizing::new(
        draft
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
            .to_vec(),
    )
}

fn setup_base(now_ms: u64) -> (u64, Zeroizing<Vec<u8>>) {
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, now_ms, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    (ticket, payload)
}

fn read_token(ticket: u64) -> [u8; 32] {
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { vault_passphrase_account_token(ticket, out.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    assert!(out.iter().any(|byte| *byte != 0));
    out
}

fn submit(
    ticket: u64,
    token: &[u8; 32],
    first: &[u8],
    confirmation: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    unsafe {
        vault_passphrase_account_submit(
            ticket,
            token.as_ptr(),
            token.len(),
            if first.is_empty() {
                std::ptr::null()
            } else {
                first.as_ptr()
            },
            first.len(),
            if confirmation.is_empty() {
                std::ptr::null()
            } else {
                confirmation.as_ptr()
            },
            confirmation.len(),
            now_ms,
            FRONT,
        )
    }
}

fn prepare(ticket: u64, revision: u32, payload: &[u8], now_ms: u64) -> VaultLifecycleResult {
    unsafe {
        vault_passphrase_account_prepare(ticket, revision, payload.as_ptr(), payload.len(), now_ms)
    }
}

fn finish_clean(ticket: u64) {
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

fn effects_done(ticket: u64, facts: u32, now_ms: u64) -> VaultLifecycleResult {
    let revision = vault_passphrase_account_snapshot(ticket).revision;
    vault_passphrase_account_effects_done(ticket, revision, facts, now_ms)
}

#[test]
fn root_prepare_stale_reply_preserves_pending_lifecycle_wake() {
    let _global = crate::global_c_abi_test_guard();
    crate::round_api::freeze_elapsed_time_for_test();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    let submitted = submit(ticket, &token, b"first", b"first", 1_001);
    assert!(submitted.wake_ms > 1);
    let root = [0u8; 64];
    let _nested = crate::network_api::entry();
    // SAFETY: root remains readable and the stale revision cannot consume it.
    let result = unsafe {
        vault_passphrase_account_prepare_from_root(ticket, 0, root.as_ptr(), root.len(), 1_002)
    };
    assert_eq!(result.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE);
    assert_eq!(result.wake_ms, submitted.wake_ms - 1);
    drop(_nested);
    vault_passphrase_account_cancel(ticket, 1_003);
    effects_done(ticket, 0, 1_004);
    finish_clean(ticket);
}

#[test]
fn ready_lifecycle_and_direct_close_wakes_survive_owner_merges() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    // DRAIN asks for the ready answer wake even while an owner exists; follow
    // must not replace it with zero when no other owner has a timer.
    let drained = vault_lifecycle_event(LIFECYCLE_DRAIN, 1_001, FRONT, 0);
    assert_eq!(drained.wake_ms, 1);
    assert_eq!(vault_passphrase_account_cancel(ticket, 1_002).reply, 0);
    assert_eq!(
        effects_done(ticket, 0, 1_003).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED
    );
    finish_clean(ticket);
    // The no-flow close advertises a ready answer with 1 ms through guarded.
    let close = vault_passphrase_account_close(987_654, 1_010);
    assert_eq!(close.reply, LIFECYCLE_REPLY_NOT_OPEN);
    assert_eq!(close.wake_ms, 1);
    let hidden = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 1_011, FRONT, 0);
    assert_eq!(hidden.wake_ms, 1);
}

#[test]
fn effects_done_requires_the_exact_revision_for_clean_and_fault_reports() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"first", b"second", 1_001);
    let retry = vault_passphrase_account_snapshot(ticket);
    assert_eq!(retry.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_RETRY_CLEANUP);
    let stale = vault_passphrase_account_effects_done(ticket, retry.revision + 1, 0, 1_002);
    assert_eq!(stale.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_RETRY_CLEANUP
    );
    assert_eq!(vault_work_faults(), 0);
    let cleaned = vault_passphrase_account_effects_done(ticket, retry.revision, 0, 1_003);
    assert_eq!(cleaned.reply, 0);
    let ready = vault_passphrase_account_snapshot(ticket);
    assert_eq!(ready.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_INPUT);
    assert_eq!(ready.feedback, VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_MISMATCH);
    assert!(vault_passphrase_account_effects_done(ticket, retry.revision, 0, 1_004).reply != 0);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_INPUT
    );
    finish_clean(ticket);
}

#[test]
fn stale_fault_report_changes_nothing() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"exact", b"exact", 1_001);
    let snap = vault_passphrase_account_snapshot(ticket);
    let claim = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    // Move the revision by cancelling, then replay the earlier report.
    assert_eq!(vault_passphrase_account_cancel(ticket, 1_002).reply, 0);
    let stale = vault_passphrase_account_effects_done(
        ticket,
        snap.revision,
        VAULT_FACT_CLEANUP_FAULT,
        1_003,
    );
    assert_eq!(stale.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE);
    assert_eq!(vault_work_faults(), 0);
    assert!(healthy_lock().unwrap().selection.closing_hidden.is_some());
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING
    );
    drop(claim);
    finish_clean(ticket);
}

#[test]
fn snapshot_geometry_and_debug_carry_no_secret_fields() {
    let snapshot = VaultPassphraseAccountSnapshot {
        ticket: 7,
        phase: VAULT_PASSPHRASE_ACCOUNT_PHASE_INPUT,
        action: VAULT_PASSPHRASE_ACCOUNT_ACTION_INPUT,
        revision: 1,
        outcome: 0,
        feedback: 0,
        flags: VAULT_PASSPHRASE_ACCOUNT_FLAG_CAPABILITY_READY,
        close_ticket: 0,
        reserved: 0,
        retry_delay_ms: 0,
    };
    let debug = format!("{snapshot:?}");
    assert!(!debug.contains("token"));
    assert!(!debug.contains("passphrase"));
    assert!(!debug.contains("secret"));
    assert_eq!(std::mem::size_of::<VaultPassphraseAccountSnapshot>(), 56);
    assert_eq!(
        std::mem::offset_of!(VaultPassphraseAccountSnapshot, retry_delay_ms),
        48
    );
}

#[test]
fn capability_is_one_use_and_wrong_token_preserves_it() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    let mut wrong = token;
    wrong[0] ^= 0xff;
    assert_eq!(
        submit(ticket, &wrong, b"alpha", b"alpha", 1_001).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED
    );
    // Wrong token must not spend the capability.
    assert_eq!(read_token(ticket), token);

    let accepted = submit(ticket, &token, b"alpha", b"alpha", 1_002);
    assert_eq!(accepted.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_PREPARING
    );
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).flags
            & VAULT_PASSPHRASE_ACCOUNT_FLAG_CAPABILITY_READY,
        0,
        "accepted submit wipes the one-use capability"
    );
    // Replaying the spent capability is refused.
    assert_eq!(
        submit(ticket, &token, b"alpha", b"alpha", 1_003).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED
    );
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { vault_passphrase_account_token(ticket, out.as_mut_ptr()) },
        VaultNativeStatus::Pending
    );
    assert_eq!(vault_passphrase_account_cancel(ticket, 1_004).reply, 0);
    assert_eq!(
        effects_done(ticket, 0, 1_005).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED
    );
    finish_clean(ticket);
}

#[test]
fn retry_after_mismatch_invalid_and_limit_mints_new_capability_only_after_cleanup() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );

    let nfkd_over = format!("{}ab", "\u{fdfa}".repeat(31));
    let raw_over = vec![b'x'; 257];
    let cases: [(&[u8], &[u8], u32); 4] = [
        (
            b"first",
            b"second",
            VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_MISMATCH,
        ),
        (&[0xff], &[0xff], VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_INVALID),
        (
            nfkd_over.as_bytes(),
            nfkd_over.as_bytes(),
            VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_LIMIT,
        ),
        (
            raw_over.as_slice(),
            raw_over.as_slice(),
            VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_LIMIT,
        ),
    ];

    let mut previous = read_token(ticket);
    let mut now = 1_010;
    for (first, confirmation, expected_feedback) in cases {
        let res = submit(ticket, &previous, first, confirmation, now);
        assert_eq!(res.status, VaultNativeStatus::Ok);
        assert_ne!(
            res.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
            0
        );
        let snap = vault_passphrase_account_snapshot(ticket);
        assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_RETRY_CLEANUP);
        assert_eq!(snap.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL);
        assert_ne!(snap.flags & VAULT_PASSPHRASE_ACCOUNT_FLAG_RETRYING, 0);
        // No pending_hidden was left behind.
        assert!(healthy_lock().unwrap().selection.pending_hidden.is_none());
        // Cannot read a fresh capability before cleanup completes.
        let mut blocked = [0u8; 32];
        assert_eq!(
            unsafe { vault_passphrase_account_token(ticket, blocked.as_mut_ptr()) },
            VaultNativeStatus::Pending
        );
        // Complete native input cleanup -> fresh capability minted with feedback.
        let cleaned = effects_done(ticket, 0, now + 1);
        assert_eq!(cleaned.status, VaultNativeStatus::Ok);
        let retry_snap = vault_passphrase_account_snapshot(ticket);
        assert_eq!(retry_snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_INPUT);
        assert_eq!(retry_snap.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_INPUT);
        assert_eq!(retry_snap.feedback, expected_feedback);
        let next = read_token(ticket);
        assert_ne!(next, previous);
        previous = next;
        now += 10;
    }
    assert_eq!(vault_passphrase_account_cancel(ticket, now).reply, 0);
    effects_done(ticket, 0, now + 1);
    finish_clean(ticket);
}

#[test]
fn input_is_untimed_and_300s_attempt_expires_on_sleep_inclusive_clock() {
    let _global = crate::global_c_abi_test_guard();
    crate::round_api::freeze_elapsed_time_for_test();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    // Hours of typing must not expire the untimed input phase.
    let wake_idle = vault_lifecycle_event(LIFECYCLE_WAKE, 36_000_000, FRONT, 0);
    assert_eq!(wake_idle.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_INPUT
    );

    // Submitting at t = 36_000_000 starts the 300s attempt deadline.
    let sub = submit(ticket, &token, b"sleep test", b"sleep test", 36_000_000);
    assert_eq!(sub.wake_ms, 300_000);
    assert_eq!(CANCEL_TIMEOUT_MS, 120_000);
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_PREPARING);

    // Jump now_ms past 300s while Instant barely moves.
    let expired = vault_lifecycle_event(LIFECYCLE_WAKE, 36_300_000, FRONT, 0);
    assert_ne!(
        expired.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
        0
    );
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_none());
    let done = effects_done(ticket, 0, 36_300_001);
    assert_eq!(done.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED
    );
    assert_eq!(
        vault_work_faults(),
        0,
        "a plain 300-second expiry whose cleanup completed must not latch a fault"
    );
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).flags
            & VAULT_PASSPHRASE_ACCOUNT_FLAG_CLEANUP_UNCERTAIN,
        0
    );
    finish_clean(ticket);

    // Also prove expiry at COMMITTING phase.
    let (ticket2, _) = setup_base(50_000_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket2, 50_000_000, FRONT).reply,
        0
    );
    let token2 = read_token(ticket2);
    submit(ticket2, &token2, b"commit exp", b"commit exp", 50_000_000);
    let rev = vault_passphrase_account_snapshot(ticket2).revision;
    let prep = prepare(ticket2, rev, &payload, 50_000_005);
    assert_eq!(prep.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE);
    let commit_rev = vault_passphrase_account_snapshot(ticket2).revision;
    let commit_exp = vault_passphrase_account_commit(ticket2, commit_rev, 50_300_000);
    assert_eq!(commit_exp.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED);
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_none());
    assert!(healthy_lock().unwrap().selection.active_hidden.is_none());
    assert_eq!(
        effects_done(ticket2, 0, 50_300_001).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED
    );
    finish_clean(ticket2);
}

#[test]
fn backward_reports_do_not_extend_the_attempt_or_allow_late_prepare_or_commit() {
    let _global = crate::global_c_abi_test_guard();
    crate::round_api::freeze_elapsed_time_for_test();
    for (t, committing) in [(1_000, false), (501_000, true)] {
        let (ticket, payload) = setup_base(t);
        assert_eq!(vault_passphrase_account_begin(ticket, t, FRONT).reply, 0);
        let token = read_token(ticket);
        assert_eq!(submit(ticket, &token, b"test", b"test", t).wake_ms, 300_000);
        let revision = vault_passphrase_account_snapshot(ticket).revision;
        let wake = vault_lifecycle_event(LIFECYCLE_WAKE, t + 60_000, FRONT, 0);
        assert_eq!(wake.wake_ms, 240_000);
        assert_eq!(
            vault_passphrase_account_ack(ticket, revision, u64::MAX).status,
            VaultNativeStatus::InvalidInput
        );
        assert_eq!(
            vault_passphrase_account_ack(ticket, revision, t).wake_ms,
            240_000
        );
        assert_eq!(
            vault_lifecycle_event(LIFECYCLE_WAKE, t, FRONT, 0).wake_ms,
            240_000
        );
        if committing {
            assert_eq!(prepare(ticket, revision, &payload, t).wake_ms, 240_000);
        }
        let revision = vault_passphrase_account_snapshot(ticket).revision;
        // An ACK advances the shared clock but does not run the expiry
        // transition. A stale worker must reject at the original deadline.
        assert_eq!(
            vault_passphrase_account_ack(ticket, revision, t + 300_000).wake_ms,
            1
        );
        let step = if committing {
            vault_passphrase_account_commit(ticket, revision, t)
        } else {
            prepare(ticket, revision, &payload, t)
        };
        assert_eq!(step.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED);
        assert_eq!(
            effects_done(ticket, 0, t).reply,
            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED
        );
        let owner = healthy_lock().unwrap();
        assert!(owner.selection.pending_hidden.is_none());
        assert!(owner.selection.active_hidden.is_none());
        drop(owner);
        finish_clean(ticket);
    }
}

#[test]
fn elapsed_submission_time_is_not_reset_after_context_install() {
    let _global = crate::global_c_abi_test_guard();
    crate::round_api::freeze_elapsed_time_for_test();
    let (ticket, _) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    AFTER_SUBMIT_INSTALL.with(|hook| {
        *hook.borrow_mut() = Some(Box::new(|| {
            assert_eq!(
                vault_lifecycle_event(LIFECYCLE_WAKE, 301_000, FRONT, 0).status,
                VaultNativeStatus::Ok
            );
        }));
    });
    let result = submit(ticket, &token, b"test", b"test", 1_000);
    assert_eq!(result.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED);
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_none());
    assert_eq!(
        effects_done(ticket, 0, 1_000).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED
    );
    finish_clean(ticket);
}

#[test]
fn prepare_then_commit_order_opens_hidden_context() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"open me", b"open me", 1_001);
    let prep_rev = vault_passphrase_account_snapshot(ticket).revision;
    // Commit before prepare is refused as stale.
    assert_eq!(
        vault_passphrase_account_commit(ticket, prep_rev, 1_002).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE
    );
    // Prepare with wrong revision is refused as stale.
    assert_eq!(
        prepare(ticket, prep_rev + 99, &payload, 1_003).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE
    );
    let prepared = prepare(ticket, prep_rev, &payload, 1_004);
    assert_eq!(prepared.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE);
    let commit_snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(commit_snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_COMMITTING);
    assert_eq!(commit_snap.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_COMMIT);
    let committed = vault_passphrase_account_commit(ticket, commit_snap.revision, 1_005);
    assert_eq!(committed.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_OPENED
    );
    assert_eq!(vault_passphrase_context_status().kind, 2);
    finish_clean(ticket);
}

#[test]
fn pending_commit_retries_with_backoff_inside_the_attempt_then_opens() {
    let _global = crate::global_c_abi_test_guard();
    crate::round_api::freeze_elapsed_time_for_test();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"commit retry", b"commit retry", 1_001);
    let prep_rev = vault_passphrase_account_snapshot(ticket).revision;
    let prepared = prepare(ticket, prep_rev, &payload, 1_002);
    assert_eq!(prepared.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE);
    assert!(prepared.wake_ms > 100_000);
    let prepared_snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(
        prepared_snap.phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_COMMITTING
    );
    assert_eq!(prepared_snap.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_COMMIT);
    assert_eq!(
        prepared_snap.retry_delay_ms, 0,
        "the next commit action is due at once"
    );
    let commit_rev = prepared_snap.revision;
    // A live export worker makes commit_inner answer Pending, not a failure.
    healthy_lock().unwrap().selection.export_worker_claims = 1;
    let pending = vault_passphrase_account_commit(ticket, commit_rev, 1_003);
    assert_eq!(pending.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE);
    assert_eq!(pending.wake_ms, 10);
    assert_eq!(vault_work_faults(), 0);
    let waiting = vault_passphrase_account_snapshot(ticket);
    assert_eq!(waiting.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_COMMITTING);
    assert_eq!(waiting.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_COMMIT);
    assert_eq!(waiting.retry_delay_ms, 10);
    assert_ne!(waiting.revision, commit_rev);
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_some());
    // A repeat before the back-off wake does not call commit again.
    let early = vault_passphrase_account_commit(ticket, waiting.revision, 1_004);
    assert_eq!(early.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE);
    assert_eq!(early.wake_ms, 9);
    healthy_lock().unwrap().selection.export_worker_claims = 0;
    let woke = vault_lifecycle_event(LIFECYCLE_WAKE, 1_013, FRONT, 0);
    assert_ne!(
        woke.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
        0
    );
    let ready_snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(ready_snap.retry_delay_ms, 0, "WAKE consumes the retry hold");
    let retry_rev = ready_snap.revision;
    assert_ne!(retry_rev, waiting.revision);
    let opened = vault_passphrase_account_commit(ticket, retry_rev, 1_014);
    assert_eq!(opened.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_OPENED
    );
    assert_eq!(vault_work_faults(), 0);
    finish_clean(ticket);
}

#[test]
fn failed_commit_with_proved_cleanup_does_not_block_a_new_flow() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"commit fail", b"commit fail", 1_001);
    let prep_rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(prepare(ticket, prep_rev, &payload, 1_002).reply, 0);
    let commit_rev = vault_passphrase_account_snapshot(ticket).revision;
    // Move the viewing generation so commit_inner refuses the stale staged
    // record and drops the pending context before returning an error.
    let generation = healthy_lock().unwrap().selection.generation;
    healthy_lock().unwrap().selection.generation = generation.wrapping_add(1);
    let failed = vault_passphrase_account_commit(ticket, commit_rev, 1_003);
    assert_eq!(failed.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE);
    assert_eq!(
        vault_work_faults(),
        0,
        "cleanup of the uncommitted context is proved"
    );
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_none());
    assert!(healthy_lock().unwrap().selection.active_hidden.is_none());
    let done = effects_done(ticket, 0, 1_004);
    assert_eq!(done.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED
    );
    assert_eq!(vault_work_faults(), 0);
    finish_clean(ticket);

    // The same process admits the user's next attempt.
    let next = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(next, 0);
    assert_eq!(vault_passphrase_account_begin(next, 1_010, FRONT).reply, 0);
    assert_eq!(vault_passphrase_account_cancel(next, 1_011).reply, 0);
    assert_eq!(
        effects_done(next, 0, 1_012).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED
    );
    finish_clean(next);
}

#[test]
fn long_sleep_before_cancel_drain_tries_cleanup_once_without_a_fault() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"sleep cancel", b"sleep cancel", 1_001);
    let claim = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    assert_eq!(vault_passphrase_account_cancel(ticket, 1_002).reply, 0);
    assert_eq!(effects_done(ticket, 0, 1_003).reply, 0);
    // The worker claim drops while the app is suspended past the 120 s drain
    // deadline. The first wake still tries cancel once and settles cleanly.
    drop(claim);
    let woke = vault_lifecycle_event(LIFECYCLE_WAKE, 121_002, FRONT, 0);
    assert_ne!(
        woke.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
        0
    );
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLED);
    assert_eq!(snap.outcome, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED);
    assert_eq!(vault_work_faults(), 0);
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_none());
    assert!(healthy_lock().unwrap().selection.closing_hidden.is_none());
    finish_clean(ticket);
}

#[test]
fn long_sleep_with_claimed_context_cleans_up_inside_one_new_budget() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"sleep grace", b"sleep grace", 1_001);
    let claim = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    assert_eq!(vault_passphrase_account_cancel(ticket, 1_002).reply, 0);
    assert_eq!(effects_done(ticket, 0, 1_003).reply, 0);
    // The suspension crossed the 120 s deadline while the worker still held
    // the claim. The first Pending answer starts one 10 s budget, not a fault.
    let woke = vault_lifecycle_event(LIFECYCLE_WAKE, 121_002, FRONT, 0);
    let waiting = vault_passphrase_account_snapshot(ticket);
    assert_eq!(waiting.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
    assert_eq!(
        waiting.flags & VAULT_PASSPHRASE_ACCOUNT_FLAG_CLEANUP_UNCERTAIN,
        0
    );
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(woke.wake_ms, 20);
    // The claim drops inside the new budget and the next back-off settles clean.
    drop(claim);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 121_022, FRONT, 0);
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLED);
    assert_eq!(snap.outcome, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED);
    assert_eq!(vault_work_faults(), 0);
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_none());
    assert!(healthy_lock().unwrap().selection.closing_hidden.is_none());
    finish_clean(ticket);
    let next = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(next, 0);
    assert_eq!(vault_passphrase_account_begin(next, 1_030, FRONT).reply, 0);
    assert_eq!(vault_passphrase_account_cancel(next, 1_031).reply, 0);
    effects_done(next, 0, 1_032);
    finish_clean(next);
}

#[test]
fn long_sleep_budget_is_not_renewed_by_a_second_gap_and_latches_at_its_end() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"budget end", b"budget end", 1_001);
    let claim = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    assert_eq!(vault_passphrase_account_cancel(ticket, 1_002).reply, 0);
    assert_eq!(effects_done(ticket, 0, 1_003).reply, 0);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 121_002, FRONT, 0);
    assert_eq!(vault_work_faults(), 0);
    // A second large gap inside the first budget must not renew it.
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 131_001, FRONT, 0);
    assert_eq!(vault_work_faults(), 0);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 131_002, FRONT, 0);
    let ended = vault_passphrase_account_snapshot(ticket);
    assert_eq!(ended.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
    assert_eq!(
        ended.outcome,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_ne!(
        ended.flags & VAULT_PASSPHRASE_ACCOUNT_FLAG_CLEANUP_UNCERTAIN,
        0
    );
    assert_ne!(vault_work_faults(), 0);
    drop(claim);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 131_082, FRONT, 0);
    let final_snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(final_snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED);
    assert_eq!(
        final_snap.outcome,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert!(healthy_lock().unwrap().selection.closing_hidden.is_none());
    finish_clean(ticket);
}

#[test]
fn cancel_waits_by_wake_with_backoff_and_timeout_latches_uncertain() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"drain me", b"drain me", 1_001);
    // Hold a real Arc<HiddenAuthorization> claim like an in-flight prepare worker.
    let claim = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    let cancelled = vault_passphrase_account_cancel(ticket, 1_010);
    assert_eq!(cancelled.status, VaultNativeStatus::Ok);
    assert_eq!(cancelled.wake_ms, 10);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING
    );
    assert_eq!(effects_done(ticket, 0, 1_011).reply, 0);
    // Backoff doubles via wake without polling.
    let w1 = vault_lifecycle_event(LIFECYCLE_WAKE, 1_020, FRONT, 0);
    assert_eq!(w1.wake_ms, 20);
    let w2 = vault_lifecycle_event(LIFECYCLE_WAKE, 1_040, FRONT, 0);
    assert_eq!(w2.wake_ms, 40);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING
    );
    // Dropping the worker claim lets the next wake settle cleanly.
    drop(claim);
    let settled = vault_lifecycle_event(LIFECYCLE_WAKE, 1_080, FRONT, 0);
    assert_ne!(
        settled.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
        0
    );
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLED);
    assert_eq!(snap.outcome, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED);
    finish_clean(ticket);

    // Timeout while claim is still held latches CLEANUP_UNCERTAIN + fault.
    let (ticket2, _) = setup_base(2_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket2, 2_000, FRONT).reply,
        0
    );
    let token2 = read_token(ticket2);
    submit(ticket2, &token2, b"stuck", b"stuck", 2_001);
    let stuck = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    vault_passphrase_account_cancel(ticket2, 2_010);
    effects_done(ticket2, 0, 2_011);
    // Normal wake cadence reaches the deadline: no sleep gap, so today's
    // immediate cleanup-fault rule stays.
    let mut now = 2_020;
    while now < 122_010 {
        let _ = vault_lifecycle_event(LIFECYCLE_WAKE, now, FRONT, 0);
        now += 1_000;
    }
    let timed_out = vault_lifecycle_event(LIFECYCLE_WAKE, 122_010, FRONT, 0);
    assert_ne!(
        timed_out.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
        0
    );
    let snap2 = vault_passphrase_account_snapshot(ticket2);
    // The claimed context is still owned and drained; only its absence ends.
    assert_eq!(snap2.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
    assert_eq!(
        snap2.outcome,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_ne!(
        snap2.flags & VAULT_PASSPHRASE_ACCOUNT_FLAG_CLEANUP_UNCERTAIN,
        0
    );
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_none());
    assert!(healthy_lock().unwrap().selection.closing_hidden.is_some());
    assert_ne!(vault_work_faults(), 0);
    drop(stuck);
    assert_eq!(timed_out.wake_ms, 1_000);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 123_010, FRONT, 0);
    let final_snap = vault_passphrase_account_snapshot(ticket2);
    assert_eq!(final_snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED);
    assert_eq!(
        final_snap.outcome,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert!(healthy_lock().unwrap().selection.closing_hidden.is_none());
    finish_clean(ticket2);
}

#[test]
fn cleanup_fault_in_prepare_and_commit_cancels_pending_context_first() {
    for commit_phase in [false, true] {
        let _global = crate::global_c_abi_test_guard();
        let (ticket, payload) = setup_base(1_000);
        assert_eq!(
            vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
            0
        );
        let token = read_token(ticket);
        assert_eq!(
            submit(ticket, &token, b"fault secret", b"fault secret", 1_001).reply,
            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE
        );
        if commit_phase {
            let rev = vault_passphrase_account_snapshot(ticket).revision;
            assert_eq!(prepare(ticket, rev, &payload, 1_002).reply, 0);
        }
        assert!(healthy_lock().unwrap().selection.pending_hidden.is_some());
        let failed = effects_done(ticket, VAULT_FACT_CLEANUP_FAULT, 1_003);
        assert_eq!(
            failed.reply,
            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
        );
        let owner = healthy_lock().unwrap();
        assert!(
            owner.selection.pending_hidden.is_none(),
            "pending words must leave the owner before the token is wiped"
        );
        assert!(owner.selection.closing_hidden.is_none());
        drop(owner);
        let snap = vault_passphrase_account_snapshot(ticket);
        assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED);
        assert_eq!(
            snap.outcome,
            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
        );
        assert_eq!(
            snap.flags & VAULT_PASSPHRASE_ACCOUNT_FLAG_CAPABILITY_READY,
            0
        );
        assert_ne!(vault_work_faults(), 0);
        finish_clean(ticket);
    }
}

#[test]
fn cleanup_fault_with_a_claimed_context_keeps_draining_until_gone() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    assert_eq!(
        submit(ticket, &token, b"claimed secret", b"claimed secret", 1_001).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE
    );
    let claim = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    let failed = effects_done(ticket, VAULT_FACT_CLEANUP_FAULT, 1_002);
    assert_eq!(
        failed.reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
    );
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.pending_hidden.is_none());
    assert!(owner.selection.closing_hidden.is_some());
    drop(owner);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING
    );
    assert_ne!(vault_work_faults(), 0);
    drop(claim);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 1_012, FRONT, 0);
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED);
    assert_eq!(
        snap.outcome,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert!(healthy_lock().unwrap().selection.closing_hidden.is_none());
    finish_clean(ticket);
}

#[test]
fn cleanup_fault_after_opened_keeps_the_open_hidden_wallet() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"open secret", b"open secret", 1_001);
    let rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(prepare(ticket, rev, &payload, 1_002).reply, 0);
    let commit_rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(
        vault_passphrase_account_commit(ticket, commit_rev, 1_003).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED
    );
    let faulted = effects_done(ticket, VAULT_FACT_CLEANUP_FAULT, 1_004);
    assert_eq!(faulted.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED);
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_OPENED);
    assert_eq!(snap.outcome, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED);
    assert!(healthy_lock().unwrap().selection.active_hidden.is_some());
    assert_ne!(vault_work_faults(), 0);
    finish_clean(ticket);
}

#[test]
fn user_close_closes_input_first_then_context_and_blocks_on_cleanup_fault() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let close = vault_passphrase_account_close(ticket, 1_005);
    assert_eq!(close.status, VaultNativeStatus::Ok);
    let snap = vault_passphrase_account_snapshot(ticket);
    // Input closes first; no close_ticket is requested yet.
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
    assert_eq!(snap.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL);
    assert_eq!(snap.close_ticket, 0);
    assert_ne!(
        snap.flags & VAULT_PASSPHRASE_ACCOUNT_FLAG_CLOSING_AFTER_INPUT,
        0
    );
    // Confirm input closed -> now context close begins.
    let after_input = effects_done(ticket, 0, 1_006);
    assert_eq!(after_input.status, VaultNativeStatus::Ok);
    let snap2 = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap2.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSING_CONTEXT);
    assert_eq!(snap2.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_CLOSE_CONTEXT);
    assert_ne!(snap2.close_ticket, 0);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 1_007, FRONT, 0);
    let snap3 = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap3.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSED);
    finish_clean(ticket);

    // Fault during input cleanup blocks context close and latches fault.
    let (ticket2, _) = setup_base(2_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket2, 2_000, FRONT).reply,
        0
    );
    vault_passphrase_account_close(ticket2, 2_005);
    let faulted = effects_done(ticket2, VAULT_FACT_CLEANUP_FAULT, 2_006);
    assert_eq!(
        faulted.reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
    );
    let snap_f = vault_passphrase_account_snapshot(ticket2);
    assert_eq!(snap_f.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED);
    assert_eq!(snap_f.close_ticket, 0);
    assert_ne!(vault_work_faults(), 0);
    finish_clean(ticket2);
}

#[test]
fn auth_failures_drain_pending_context_before_terminal() {
    for outcome in [
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_DENIED,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE,
    ] {
        let _global = crate::global_c_abi_test_guard();
        let (ticket, _payload) = setup_base(1_000);
        assert_eq!(
            vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
            0
        );
        let token = read_token(ticket);
        submit(ticket, &token, b"auth fail", b"auth fail", 1_001);
        let rev = vault_passphrase_account_snapshot(ticket).revision;
        let claim = Arc::clone(
            healthy_lock()
                .unwrap()
                .selection
                .pending_hidden
                .as_ref()
                .unwrap()
                .authorization
                .as_ref()
                .unwrap(),
        );
        let res = vault_passphrase_account_fail(ticket, rev, outcome, 1_002);
        assert_eq!(res.wake_ms, 10);
        assert_eq!(
            vault_passphrase_account_snapshot(ticket).phase,
            VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING
        );
        effects_done(ticket, 0, 1_003);
        assert_eq!(
            vault_passphrase_account_snapshot(ticket).phase,
            VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING
        );
        drop(claim);
        vault_lifecycle_event(LIFECYCLE_WAKE, 1_012, FRONT, 0);
        let snap = vault_passphrase_account_snapshot(ticket);
        assert_eq!(snap.outcome, outcome);
        finish_clean(ticket);
    }
}

#[test]
fn transient_inactive_preserves_unsubmitted_input_while_background_cancels_it() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    crate::viewing_api::set_auto_lock_delay_seconds(30);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    for (event, time) in [(LIFECYCLE_INACTIVE, 1_001), (LIFECYCLE_ACTIVE, 1_005)] {
        let facts = if event == LIFECYCLE_ACTIVE {
            FRONT
        } else {
            VAULT_FACT_DEVICE_SAFE
        };
        assert_eq!(
            vault_lifecycle_event(event, time, facts, 0).status,
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_account_snapshot(ticket).phase,
            VAULT_PASSPHRASE_ACCOUNT_PHASE_INPUT
        );
    }
    assert_eq!(read_token(ticket), token);
    // Actual backgrounding cancels unsubmitted input immediately even during
    // the base wallet's auto-lock grace period.
    vault_lifecycle_event(LIFECYCLE_BACKGROUND, 2_000, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING
    );
    assert_eq!(
        effects_done(ticket, 0, 2_001).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE
    );
    finish_clean(ticket);
}

#[test]
fn inactivity_during_preparing_or_committing_expires_published_hidden_account_after_15s() {
    for during_commit in [false, true] {
        for return_expired in [true, false] {
            let _global = crate::global_c_abi_test_guard();
            // Key preparation can take longer than the scripted 50 ms between events.
            // Test the exact 14,999/15,000 ms boundary on the reported native clock.
            crate::round_api::freeze_elapsed_time_for_test();
            let (ticket, payload) = setup_base(1_000);
            crate::viewing_api::set_auto_lock_delay_seconds(60);
            assert_eq!(
                vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
                0
            );
            let token = read_token(ticket);
            assert_eq!(submit(ticket, &token, b"alpha", b"alpha", 1_100).reply, 0);
            assert_eq!(
                vault_passphrase_account_snapshot(ticket).phase,
                VAULT_PASSPHRASE_ACCOUNT_PHASE_PREPARING
            );
            let inactive_at = if during_commit { 2_100 } else { 2_000 };
            if !during_commit {
                let inactive = vault_lifecycle_event(
                    LIFECYCLE_INACTIVE,
                    inactive_at,
                    VAULT_FACT_DEVICE_SAFE,
                    0,
                );
                assert_eq!(inactive.status, VaultNativeStatus::Ok);
                assert!(
                    !healthy_lock()
                        .unwrap()
                        .lifecycle
                        .session_control
                        .lock_pending()
                );
                assert!(inactive.wake_ms > 0 && inactive.wake_ms <= 15_000);
            }
            let rev = vault_passphrase_account_snapshot(ticket).revision;
            assert_eq!(prepare(ticket, rev, &payload, 2_050).reply, 0);
            assert_eq!(
                vault_passphrase_account_snapshot(ticket).phase,
                VAULT_PASSPHRASE_ACCOUNT_PHASE_COMMITTING
            );
            if during_commit {
                let inactive = vault_lifecycle_event(
                    LIFECYCLE_INACTIVE,
                    inactive_at,
                    VAULT_FACT_DEVICE_SAFE,
                    0,
                );
                assert_eq!(inactive.status, VaultNativeStatus::Ok);
                assert!(
                    !healthy_lock()
                        .unwrap()
                        .lifecycle
                        .session_control
                        .lock_pending()
                );
                assert!(inactive.wake_ms > 0 && inactive.wake_ms <= 15_000);
            }
            let rev = vault_passphrase_account_snapshot(ticket).revision;
            let committed = vault_passphrase_account_commit(ticket, rev, 2_200);
            assert_eq!(committed.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED);
            assert!(committed.wake_ms > 0 && committed.wake_ms <= 15_000);
            assert!(healthy_lock().unwrap().selection.active_hidden.is_some());
            finish_clean(ticket);

            let return_at = if return_expired {
                inactive_at + 15_000
            } else {
                inactive_at + 14_999
            };
            let returned = vault_lifecycle_event(LIFECYCLE_ACTIVE, return_at, FRONT, 0);
            assert_eq!(returned.status, VaultNativeStatus::Ok);
            if return_expired {
                assert!(
                    healthy_lock()
                        .unwrap()
                        .lifecycle
                        .session_control
                        .lock_pending()
                );
                assert_ne!(returned.effects & LIFECYCLE_EFFECT_RETIRE, 0);
            } else {
                assert!(
                    !healthy_lock()
                        .unwrap()
                        .lifecycle
                        .session_control
                        .lock_pending()
                );
                assert!(healthy_lock().unwrap().selection.active_hidden.is_some());
            }
        }
    }
}

#[test]
fn lock_background_and_destroy_wipe_capability_and_context() {
    for event in [LIFECYCLE_BACKGROUND, LIFECYCLE_LOCK_NOW, LIFECYCLE_DETACHED] {
        let _global = crate::global_c_abi_test_guard();
        let (ticket, _payload) = setup_base(1_000);
        assert_eq!(
            vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
            0
        );
        crate::viewing_api::set_auto_lock_delay_seconds(0);
        let res = vault_lifecycle_event(event, 1_010, FRONT, 0);
        assert_ne!(
            res.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
            0
        );
        let snap = vault_passphrase_account_snapshot(ticket);
        assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
        assert_eq!(
            snap.flags & VAULT_PASSPHRASE_ACCOUNT_FLAG_CAPABILITY_READY,
            0
        );
        let mut out = [0u8; 32];
        assert_eq!(
            unsafe { vault_passphrase_account_token(ticket, out.as_mut_ptr()) },
            VaultNativeStatus::Pending
        );
        let done = effects_done(ticket, 0, 1_011);
        assert_eq!(done.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE);
        finish_clean(ticket);
    }
}

fn public_fields(snapshot: VaultPassphraseAccountSnapshot) -> [u64; 9] {
    [
        snapshot.ticket,
        u64::from(snapshot.phase),
        u64::from(snapshot.action),
        u64::from(snapshot.revision),
        u64::from(snapshot.outcome),
        u64::from(snapshot.feedback),
        u64::from(snapshot.flags),
        snapshot.close_ticket,
        snapshot.reserved,
    ]
}

fn public_result(result: VaultLifecycleResult) -> [u64; 7] {
    [
        result.status as u64,
        u64::from(result.effects),
        u64::from(result.dirty_owners),
        u64::from(result.reply),
        u64::from(result.flags),
        result.ticket,
        result.wake_ms,
    ]
}

#[test]
fn hidden_wallet_existence_does_not_leak_in_public_outputs() {
    let mut snapshots: Vec<Vec<u64>> = Vec::new();
    for phrase in [&b""[..], b"ordinary passphrase", b"never-used-hidden-98765"] {
        let _global = crate::global_c_abi_test_guard();
        crate::round_api::freeze_elapsed_time_for_test();
        let (ticket, payload) = setup_base(1_000);
        let mut seen = Vec::new();
        let b = vault_passphrase_account_begin(ticket, 1_000, FRONT);
        seen.extend(public_result(b));
        let token = read_token(ticket);
        // Mismatch/retry is public too and must not branch on the phrase.
        let mismatch = submit(ticket, &token, phrase, b"other phrase", 1_001);
        seen.extend(public_result(mismatch));
        seen.extend(public_fields(vault_passphrase_account_snapshot(ticket)));
        let cleaned = effects_done(ticket, 0, 1_002);
        seen.extend(public_result(cleaned));
        seen.extend(public_fields(vault_passphrase_account_snapshot(ticket)));
        let token = read_token(ticket);
        let s = submit(ticket, &token, phrase, phrase, 1_003);
        seen.extend(public_result(s));
        let snap_p = vault_passphrase_account_snapshot(ticket);
        seen.extend(public_fields(snap_p));
        let p = prepare(ticket, snap_p.revision, &payload, 1_004);
        seen.extend(public_result(p));
        let snap_c = vault_passphrase_account_snapshot(ticket);
        seen.extend(public_fields(snap_c));
        let c = vault_passphrase_account_commit(ticket, snap_c.revision, 1_005);
        seen.extend(public_result(c));
        let snap_o = vault_passphrase_account_snapshot(ticket);
        seen.extend(public_fields(snap_o));
        let debug = format!("{snap_o:?}");
        let phrase_text = std::str::from_utf8(phrase).unwrap_or("");
        if !phrase_text.is_empty() {
            assert!(!debug.contains(phrase_text));
        }
        snapshots.push(seen);
        finish_clean(ticket);
    }
    assert_eq!(snapshots[0], snapshots[1]);
    assert_eq!(snapshots[1], snapshots[2]);
}

#[test]
fn user_close_of_an_opened_flow_with_live_ticket_finishes_closed() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    assert_eq!(
        submit(ticket, &token, b"close opened", b"close opened", 1_001).reply,
        0
    );
    let rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(prepare(ticket, rev, &payload, 1_002).reply, 0);
    let commit_rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(
        vault_passphrase_account_commit(ticket, commit_rev, 1_003).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED
    );
    let close = vault_passphrase_account_close(ticket, 1_010);
    assert_eq!(close.status, VaultNativeStatus::Ok);
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSING_CONTEXT);
    assert_eq!(snap.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_CLOSE_CONTEXT);
    assert_ne!(snap.close_ticket, 0);
    assert_eq!(
        vault_passphrase_account_cancel(ticket, 1_011).status,
        VaultNativeStatus::Ok
    );
    let retained = vault_passphrase_account_snapshot(ticket);
    assert_eq!(retained.close_ticket, snap.close_ticket);
    assert_eq!(retained.revision, snap.revision);
    assert_eq!(retained.phase, snap.phase);
    // While the session owes the close step its own wake drives the answer,
    // never a repeated 1 ms passphrase-account wake.
    let first_drain = vault_lifecycle_event(LIFECYCLE_DRAIN, 1_015, FRONT, 0);
    assert_ne!(first_drain.wake_ms, 1);
    let first_wake = vault_lifecycle_event(LIFECYCLE_WAKE, 1_018, FRONT, snap.close_ticket);
    assert_ne!(first_wake.wake_ms, 1);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSING_CONTEXT
    );
    let mut now = 1_020;
    for _ in 0..32 {
        let _ = vault_lifecycle_event(LIFECYCLE_DRAIN, now, FRONT, 0);
        let _ = vault_lifecycle_event(LIFECYCLE_WAKE, now + 1, FRONT, snap.close_ticket);
        let current = vault_passphrase_account_snapshot(ticket);
        if current.phase == VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSED {
            assert_eq!(current.outcome, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLOSED);
            break;
        }
        now += 20;
    }
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSED
    );
    assert_eq!(vault_passphrase_context_status().kind, 1);
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn native_work_end_while_active_drains_context_and_finishes_terminal() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    assert_eq!(
        submit(ticket, &token, b"work ended", b"work ended", 1_001).reply,
        0
    );
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_some());
    // Native ends its registered passphrase-account input work before the effects
    // confirmation; Rust makes the words and owner absent at once, with no
    // wake or later lifecycle event required.
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(vault_passphrase_account_snapshot(ticket).ticket, 0);
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.pending_hidden.is_none());
    assert!(owner.selection.active_hidden.is_none());
    assert!(owner.selection.closing_hidden.is_none());
    assert!(owner.flows.passphrase_account.flow.is_none());
    drop(owner);
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn ending_a_ticket_keeps_a_claimed_context_draining_before_lock_answers() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    assert_eq!(
        submit(ticket, &token, b"claimed end", b"claimed end", 1_001).reply,
        0
    );
    let claim = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    let owner = healthy_lock().unwrap();
    assert!(owner.flows.passphrase_account.flow.is_none());
    assert!(owner.selection.pending_hidden.is_none());
    let closing = owner
        .selection
        .closing_hidden
        .as_ref()
        .expect("a claimed context stays until its claim drains");
    assert!(matches!(closing.kind, ClosingKind::ContextCancel));
    drop(owner);
    assert_eq!(vault_passphrase_account_snapshot(ticket).ticket, 0);
    // Lock waits for the real worker claim instead of answering LOCKED.
    let lock = vault_lifecycle_event(LIFECYCLE_USER_LOCK, 1_010, FRONT, 0);
    assert_ne!(lock.ticket, 0);
    let mut now = 1_010;
    for _ in 0..8 {
        let _ = vault_lifecycle_event(LIFECYCLE_DRAIN, now, FRONT, 0);
        let woke = vault_lifecycle_event(LIFECYCLE_WAKE, now + 5, FRONT, lock.ticket);
        assert_ne!(
            woke.reply, LIFECYCLE_REPLY_LOCKED,
            "Lock must not answer before the claim drops"
        );
        assert!(healthy_lock().unwrap().selection.closing_hidden.is_some());
        now += 20;
    }
    drop(claim);
    let mut reply = 0;
    for _ in 0..16 {
        let _ = vault_lifecycle_event(LIFECYCLE_DRAIN, now, FRONT, 0);
        reply = vault_lifecycle_event(LIFECYCLE_WAKE, now + 5, FRONT, lock.ticket).reply;
        if reply == LIFECYCLE_REPLY_LOCKED {
            break;
        }
        now += 20;
    }
    assert_eq!(reply, LIFECYCLE_REPLY_LOCKED);
    assert!(healthy_lock().unwrap().selection.closing_hidden.is_none());
    assert_eq!(vault_work_faults(), 0);

    // Without a Lock, the ownerless closing slot still drains once the claim
    // drops so the same process can start a fresh flow.
    let (ticket2, _) = setup_base(2_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket2, 2_000, FRONT).reply,
        0
    );
    let token2 = read_token(ticket2);
    assert_eq!(
        submit(ticket2, &token2, b"orphan end", b"orphan end", 2_001).reply,
        0
    );
    let claim2 = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    assert_eq!(vault_work_end(ticket2), VaultNativeStatus::Ok);
    assert!(healthy_lock().unwrap().selection.closing_hidden.is_some());
    drop(claim2);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 2_020, FRONT, 0);
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.closing_hidden.is_none());
    drop(owner);
    let next = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(next, 0);
    assert_eq!(vault_passphrase_account_begin(next, 2_030, FRONT).reply, 0);
    assert_eq!(vault_passphrase_account_cancel(next, 2_031).reply, 0);
    effects_done(next, 0, 2_032);
    finish_clean(next);
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn ending_a_ticket_in_input_wipes_its_capability_immediately() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let _token = read_token(ticket);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    let owner = healthy_lock().unwrap();
    assert!(owner.flows.passphrase_account.flow.is_none());
    assert!(owner.selection.pending_hidden.is_none());
    drop(owner);
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { vault_passphrase_account_token(ticket, out.as_mut_ptr()) },
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn retired_ticket_ends_the_flow_in_submit_and_failed_commit() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    healthy_lock()
        .unwrap()
        .lifecycle
        .private_work
        .retire_all(VAULT_WORK_RETIRE_LOCK);
    let refused = submit(ticket, &token, b"retired input", b"retired input", 1_002);
    assert_eq!(refused.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).ticket,
        0,
        "a retired ticket ends its flow instead of keeping the capability"
    );
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);

    // The ticket can also retire after submit installed the context.
    let (ticket2, _) = setup_base(2_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket2, 2_000, FRONT).reply,
        0
    );
    let token2 = read_token(ticket2);
    AFTER_SUBMIT_INSTALL.with(|hook| {
        *hook.borrow_mut() = Some(Box::new(move || {
            healthy_lock()
                .unwrap()
                .lifecycle
                .private_work
                .retire_all(VAULT_WORK_RETIRE_LOCK);
        }));
    });
    let refused = submit(ticket2, &token2, b"late retire", b"late retire", 2_001);
    assert_eq!(refused.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED);
    assert_eq!(vault_passphrase_account_snapshot(ticket2).ticket, 0);
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.pending_hidden.is_none());
    assert!(owner.selection.active_hidden.is_none());
    assert!(owner.selection.closing_hidden.is_none());
    drop(owner);
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(vault_work_end(ticket2), VaultNativeStatus::Ok);

    // A commit whose inner call failed while the ticket retired also ends.
    let (ticket3, payload3) = setup_base(3_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket3, 3_000, FRONT).reply,
        0
    );
    let token3 = read_token(ticket3);
    submit(ticket3, &token3, b"late fail", b"late fail", 3_001);
    let prep_rev = vault_passphrase_account_snapshot(ticket3).revision;
    assert_eq!(prepare(ticket3, prep_rev, &payload3, 3_002).reply, 0);
    let commit_rev = vault_passphrase_account_snapshot(ticket3).revision;
    let generation = healthy_lock().unwrap().selection.generation;
    healthy_lock().unwrap().selection.generation = generation.wrapping_add(1);
    AFTER_COMMIT_INNER.with(|hook| {
        *hook.borrow_mut() = Some(Box::new(move || {
            healthy_lock()
                .unwrap()
                .lifecycle
                .private_work
                .retire_all(VAULT_WORK_RETIRE_LOCK);
        }));
    });
    let committed = vault_passphrase_account_commit(ticket3, commit_rev, 3_003);
    assert_eq!(committed.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE);
    assert_eq!(vault_passphrase_account_snapshot(ticket3).ticket, 0);
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_none());
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(vault_work_end(ticket3), VaultNativeStatus::Ok);
    let _ = payload;
}

#[test]
fn submit_cancels_the_just_installed_context_when_its_flow_disappears() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    AFTER_SUBMIT_INSTALL.with(|hook| {
        *hook.borrow_mut() = Some(Box::new(|| {
            healthy_lock().unwrap().flows.passphrase_account.flow = None;
        }));
    });
    let result = submit(ticket, &token, b"orphan", b"orphan", 1_001);
    assert_eq!(result.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.pending_hidden.is_none());
    assert!(owner.selection.active_hidden.is_none());
    assert!(owner.selection.closing_hidden.is_none());
    drop(owner);
    finish_clean(ticket);
}

#[test]
fn commit_with_a_late_retired_ticket_closes_the_new_context() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"late lock", b"late lock", 1_001);
    let prep_rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(prepare(ticket, prep_rev, &payload, 1_002).reply, 0);
    let commit_rev = vault_passphrase_account_snapshot(ticket).revision;
    AFTER_COMMIT_INNER.with(|hook| {
        *hook.borrow_mut() = Some(Box::new(|| {
            healthy_lock()
                .unwrap()
                .lifecycle
                .private_work
                .retire_all(VAULT_WORK_RETIRE_LOCK);
        }));
    });
    let committed = vault_passphrase_account_commit(ticket, commit_rev, 1_003);
    assert_eq!(committed.reply, 0);
    let after = vault_passphrase_account_snapshot(ticket);
    assert_eq!(after.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
    assert_eq!(after.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL);
    assert!(healthy_lock().unwrap().selection.active_hidden.is_some());
    assert_eq!(effects_done(ticket, 0, 1_004).reply, 0);
    let closing = vault_passphrase_account_snapshot(ticket);
    assert_eq!(
        closing.phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSING_CONTEXT
    );
    assert_ne!(closing.close_ticket, 0);
    let mut now = 1_010;
    for _ in 0..32 {
        let _ = vault_lifecycle_event(LIFECYCLE_DRAIN, now, FRONT, 0);
        let _ = vault_lifecycle_event(LIFECYCLE_WAKE, now + 10, FRONT, closing.close_ticket);
        if vault_passphrase_account_snapshot(ticket).phase == VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED
        {
            break;
        }
        now += 20;
    }
    let final_snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(final_snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED);
    assert_eq!(
        final_snap.outcome,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE
    );
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.active_hidden.is_none());
    assert!(owner.selection.closing_hidden.is_none());
    drop(owner);
    assert_eq!(vault_work_faults(), 0);
    finish_clean(ticket);
}

fn drive_until_hidden_closed(mut now_ms: u64) {
    for _ in 0..64 {
        let _ = vault_lifecycle_event(LIFECYCLE_DRAIN, now_ms, FRONT, 0);
        let _ = vault_lifecycle_event(LIFECYCLE_WAKE, now_ms + 5, FRONT, 0);
        let owner = healthy_lock().unwrap();
        if owner.selection.active_hidden.is_none() && owner.selection.closing_hidden.is_none() {
            return;
        }
        now_ms += 20;
    }
    panic!("hidden context did not close");
}

#[test]
fn ending_a_ticket_with_a_cancelled_active_validates_starts_session_close() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"raced open", b"raced open", 1_001);
    let prep_rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(prepare(ticket, prep_rev, &payload, 1_002).reply, 0);
    let commit_rev = vault_passphrase_account_snapshot(ticket).revision;
    AFTER_COMMIT_INNER.with(|hook| {
        *hook.borrow_mut() = Some(Box::new(move || {
            assert_eq!(vault_passphrase_account_cancel(ticket, 1_005).reply, 0);
        }));
    });
    let committed = vault_passphrase_account_commit(ticket, commit_rev, 1_003);
    assert_eq!(committed.status, VaultNativeStatus::Ok);
    assert_ne!(
        vault_passphrase_account_snapshot(ticket).flags
            & VAULT_PASSPHRASE_ACCOUNT_FLAG_CONTEXT_ACTIVE,
        0
    );
    assert!(healthy_lock().unwrap().selection.active_hidden.is_some());
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    drive_until_hidden_closed(1_010);
    assert_eq!(vault_passphrase_context_status().kind, 1);
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn ending_a_ticket_right_after_commit_inner_still_closes_the_active_context() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"late end", b"late end", 1_001);
    let prep_rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(prepare(ticket, prep_rev, &payload, 1_002).reply, 0);
    let commit_rev = vault_passphrase_account_snapshot(ticket).revision;
    AFTER_COMMIT_INNER.with(|hook| {
        *hook.borrow_mut() = Some(Box::new(move || {
            assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        }));
    });
    let committed = vault_passphrase_account_commit(ticket, commit_rev, 1_003);
    assert_eq!(committed.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
    assert!(healthy_lock().unwrap().selection.active_hidden.is_some());
    drive_until_hidden_closed(1_010);
    assert_eq!(vault_passphrase_context_status().kind, 1);
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn ending_a_ticket_while_closing_clears_the_owed_close_for_settle() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"owed close", b"owed close", 1_001);
    let prep_rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(prepare(ticket, prep_rev, &payload, 1_002).reply, 0);
    let commit_rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(
        vault_passphrase_account_commit(ticket, commit_rev, 1_003).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED
    );
    let close = vault_passphrase_account_close(ticket, 1_010);
    assert_eq!(close.status, VaultNativeStatus::Ok);
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSING_CONTEXT);
    assert_ne!(snap.close_ticket, 0);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    let mut now = 1_020;
    for _ in 0..16 {
        let _ = vault_lifecycle_event(LIFECYCLE_DRAIN, now, FRONT, 0);
        now += 20;
    }
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.active_hidden.is_none());
    assert!(owner.selection.closing_hidden.is_none());
    drop(owner);
    let settled = vault_lifecycle_event(LIFECYCLE_SETTLE, now, FRONT, 0);
    assert_eq!(settled.reply, LIFECYCLE_REPLY_SETTLED);
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn viewing_stale_when_a_lock_took_the_context_is_external_draining_not_a_fault() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"stale race", b"stale race", 1_001);
    let claim = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    // Between the drain's owner check and `cancel_inner`, a Lock takes the
    // pending context into its own closing slot and owns that cleanup.
    BEFORE_CANCEL_INNER.with(|hook| {
        *hook.borrow_mut() = Some(Box::new(|| {
            let mut owner = healthy_lock().unwrap();
            let pending = owner.selection.pending_hidden.take().unwrap();
            owner.selection.closing_hidden = Some(ClosingHiddenContext {
                token: pending.token,
                authorization: pending.authorization,
                identity: pending.staged,
                kind: ClosingKind::WalletLockClose,
                round_closing: None,
            });
        }));
    });
    assert_eq!(vault_passphrase_account_cancel(ticket, 1_004).reply, 0);
    assert_eq!(vault_work_faults(), 0);
    let waiting = vault_passphrase_account_snapshot(ticket);
    assert_eq!(waiting.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
    assert_eq!(
        waiting.flags & VAULT_PASSPHRASE_ACCOUNT_FLAG_CLEANUP_UNCERTAIN,
        0
    );
    assert_eq!(effects_done(ticket, 0, 1_006).reply, 0);
    // The Lock finishes the close; the next retry sees the context gone and
    // the flow ends cleanly.
    drop(claim);
    healthy_lock().unwrap().selection.closing_hidden = None;
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 1_016, FRONT, 0);
    let done = vault_passphrase_account_snapshot(ticket);
    assert_eq!(done.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLED);
    assert_eq!(done.outcome, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED);
    assert_eq!(vault_work_faults(), 0);
    finish_clean(ticket);
}

#[test]
fn active_credential_flow_and_passphrase_account_refuse_each_other() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    let credential = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let clock = [1u8; 24];
    let begun = unsafe {
        crate::vault_credential_begin(
            credential,
            crate::viewing_api::operation::VAULT_CREDENTIAL_KIND_UNLOCK,
            crate::viewing_api::operation::VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            crate::viewing_api::operation::VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            1_000,
            FRONT,
            0,
            clock.as_ptr(),
            clock.len(),
        )
    };
    assert_eq!(begun.reply, 0);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_001, FRONT).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY
    );
    let addition = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_addition_begin(addition, 0, 1_001, FRONT).reply,
        crate::viewing_api::addition_flow::VAULT_ADDITION_OUTCOME_BUSY
    );
    assert_eq!(
        crate::vault_credential_cancel(
            credential,
            crate::viewing_api::operation::VAULT_CREDENTIAL_REASON_USER,
            1_002
        )
        .reply,
        crate::viewing_api::operation::VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    assert_eq!(vault_work_end(credential), VaultNativeStatus::Ok);
    assert_eq!(vault_work_end(addition), VaultNativeStatus::Ok);

    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_010, FRONT).reply,
        0
    );
    let mut clock = [1u8; 24];
    clock[16..].copy_from_slice(&1_010u64.to_be_bytes());
    let session = [0u8; 8];
    assert_eq!(
        unsafe {
            crate::vault_settings_begin(
                ticket,
                crate::wallet_api::biometric_settings::VAULT_SETTINGS_OPERATION_POLICY,
                crate::wallet_api::biometric_settings::VAULT_SETTINGS_POLICY_CREDENTIAL,
                session.as_ptr(),
                session.len(),
                1_010,
                FRONT,
                clock.as_ptr(),
                clock.len(),
            )
        }
        .reply,
        crate::wallet_api::biometric_settings::VAULT_SETTINGS_OUTCOME_BUSY
    );
    assert_eq!(
        unsafe {
            crate::vault_presentation_write_begin(
                ticket,
                session.as_ptr(),
                session.len(),
                b"Name".as_ptr(),
                4,
                1,
                1_010,
                FRONT,
                clock.as_ptr(),
                clock.len(),
            )
        }
        .reply,
        crate::wallet_api::presentation::VAULT_PRESENTATION_WRITE_OUTCOME_BUSY
    );
    let second = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let clock = [1u8; 24];
    let refused = unsafe {
        crate::vault_credential_begin(
            second,
            crate::viewing_api::operation::VAULT_CREDENTIAL_KIND_UNLOCK,
            crate::viewing_api::operation::VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            crate::viewing_api::operation::VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            1_010,
            FRONT,
            0,
            clock.as_ptr(),
            clock.len(),
        )
    };
    assert_eq!(
        refused.reply,
        crate::viewing_api::operation::VAULT_CREDENTIAL_OUTCOME_BUSY
    );
    assert_eq!(vault_work_end(second), VaultNativeStatus::Ok);
    assert_eq!(vault_passphrase_account_cancel(ticket, 1_011).reply, 0);
    effects_done(ticket, 0, 1_012);
    finish_clean(ticket);
}

#[test]
fn legacy_lifecycle_never_emits_bit_31_without_an_s5b_flow() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    for (event, facts, arg) in [
        (LIFECYCLE_ACTIVE, FRONT, 0),
        (LIFECYCLE_INACTIVE, FRONT, 0),
        (LIFECYCLE_BACKGROUND, VAULT_FACT_DEVICE_SAFE, 0),
        (LIFECYCLE_ACTIVE, FRONT, 0),
        (LIFECYCLE_WAKE, FRONT, 0),
        (LIFECYCLE_CLOSE_HIDDEN, FRONT, 0),
        (LIFECYCLE_DETACHED, FRONT, 0),
        (LIFECYCLE_LOCK_NOW, FRONT, 0),
    ] {
        let res = vault_lifecycle_event(event, 1_000, facts, arg);
        assert_eq!(
            res.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
            0
        );
    }
}

#[test]
fn ack_requires_exact_revision_and_wrong_work_kind_is_refused() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 1_000, FRONT, 0);
    let wrong_kind = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    // Another registered kind makes START admission busy before ticket checks.
    assert_eq!(
        vault_passphrase_account_begin(wrong_kind, 1_000, FRONT).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY
    );
    assert_eq!(vault_work_end(wrong_kind), VaultNativeStatus::Ok);
    let absent = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(vault_work_end(absent), VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_account_begin(absent, 1_000, FRONT).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE
    );

    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let begun = vault_passphrase_account_begin(ticket, 1_000, FRONT);
    assert_ne!(
        begun.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
        0
    );
    let rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_ne!(
        vault_passphrase_account_ack(ticket, rev + 1, 1_001).dirty_owners
            & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
        0
    );
    assert_eq!(
        vault_passphrase_account_ack(ticket, rev, 1_001).dirty_owners
            & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
        0
    );
    vault_passphrase_account_cancel(ticket, 1_001);
    effects_done(ticket, 0, 1_002);
    finish_clean(ticket);
}

#[test]
fn panic_in_ack_erases_the_pending_hidden_context_and_latches_a_fault() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"ack panic", b"ack panic", 1_001);
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_some());
    AFTER_ACK_LOCK.with(|hook| {
        *hook.borrow_mut() = Some(Box::new(|| panic!("ack panic hook")));
    });
    let revision = vault_passphrase_account_snapshot(ticket).revision;
    let result = vault_passphrase_account_ack(ticket, revision, 1_002);
    assert_eq!(result.status, VaultNativeStatus::Internal);
    let owner = healthy_lock().unwrap();
    assert!(owner.flows.passphrase_account.flow.is_none());
    assert!(owner.selection.pending_hidden.is_none());
    drop(owner);
    assert_ne!(vault_work_faults(), 0);
    // The work ticket still ends cleanly without a second fault.
    finish_clean(ticket);
}

#[test]
fn poisoned_owner_fails_closed_without_aborting() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    assert_eq!(
        submit(ticket, &token, b"panic secret", b"panic secret", 1_005).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE
    );
    let panic = catch_unwind(|| {
        let _guard = owner().lock().unwrap();
        panic!("poison for test");
    });
    assert!(panic.is_err());
    assert_eq!(
        vault_passphrase_account_cancel(ticket, 1_010).status,
        VaultNativeStatus::Internal
    );
    assert_eq!(vault_passphrase_account_snapshot(ticket).ticket, 0);
    // Terminal erasure drops the capability, the flow token and the pending
    // hidden authorization as soon as the poisoned owner is contacted.
    let erased = cleanup_lock();
    assert!(erased.flows.passphrase_account.flow.is_none());
    assert!(erased.selection.pending_hidden.is_none());
    assert!(erased.selection.active_hidden.is_none());
    assert!(erased.selection.closing_hidden.is_none());
}

#[test]
fn retry_cleanup_fault_latches_uncertain_and_never_mints_a_capability() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    assert_eq!(
        submit(ticket, &token, b"first", b"second", 1_001).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE
    );
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_RETRY_CLEANUP
    );
    let faulted = effects_done(ticket, VAULT_FACT_CLEANUP_FAULT, 1_002);
    assert_eq!(
        faulted.reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
    );
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED);
    assert_eq!(
        snap.flags & VAULT_PASSPHRASE_ACCOUNT_FLAG_CAPABILITY_READY,
        0
    );
    assert_ne!(vault_work_faults(), 0);
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { vault_passphrase_account_token(ticket, out.as_mut_ptr()) },
        VaultNativeStatus::Pending
    );
    finish_clean(ticket);
}

#[test]
fn lock_during_prepare_wipes_pending_authorization_and_ends_inactive() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    assert_eq!(
        submit(ticket, &token, b"lock context", b"lock context", 1_001).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE
    );
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_some());
    let locked = vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 1_010, FRONT, 0);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
        0
    );
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
    assert_eq!(snap.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL);
    assert_eq!(
        snap.flags
            & (VAULT_PASSPHRASE_ACCOUNT_FLAG_CAPABILITY_READY
                | VAULT_PASSPHRASE_ACCOUNT_FLAG_CONTEXT_ACTIVE),
        0
    );
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_none());
    assert!(healthy_lock().unwrap().selection.active_hidden.is_none());
    let done = effects_done(ticket, 0, 1_011);
    assert_eq!(done.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED
    );
    assert_eq!(vault_work_faults(), 0);
    finish_clean(ticket);
    let _ = payload;
}

#[test]
fn lock_between_prepare_and_commit_ends_without_publishing_a_context() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(2_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 2_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    assert_eq!(
        submit(ticket, &token, b"lock commit", b"lock commit", 2_001).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE
    );
    let rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(prepare(ticket, rev, &payload, 2_002).reply, 0);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_COMMITTING
    );
    let _ = vault_lifecycle_event(LIFECYCLE_BACKGROUND, 2_010, VAULT_FACT_DEVICE_SAFE, 0);
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
    assert!(healthy_lock().unwrap().selection.pending_hidden.is_none());
    assert!(healthy_lock().unwrap().selection.active_hidden.is_none());
    assert_eq!(
        effects_done(ticket, 0, 2_011).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE
    );
    assert_eq!(vault_work_faults(), 0);
    finish_clean(ticket);
}

#[test]
fn lock_decided_on_active_or_admission_ends_the_flow() {
    for event in [LIFECYCLE_ACTIVE, LIFECYCLE_ADMISSION] {
        let _global = crate::global_c_abi_test_guard();
        let (ticket, _payload) = setup_base(1_000);
        assert_eq!(
            vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
            0
        );
        let unsafe_facts = VAULT_FACT_FOREGROUND | VAULT_FACT_UNCOVERED;
        let result = vault_lifecycle_event(event, 1_010, unsafe_facts, 0);
        assert_ne!(
            result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
            0
        );
        let snap = vault_passphrase_account_snapshot(ticket);
        assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
        assert_eq!(
            snap.flags & VAULT_PASSPHRASE_ACCOUNT_FLAG_CAPABILITY_READY,
            0
        );
        assert_eq!(
            effects_done(ticket, 0, 1_011).reply,
            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE
        );
        finish_clean(ticket);
    }
}

#[test]
fn wake_lock_decision_is_treated_as_a_lock() {
    let capability = mint_capability().unwrap();
    let mut flows = PassphraseAccountFlows {
        flow: Some(PassphraseAccountFlow::new(7, capability, 100)),
        orphan: None,
    };
    flows.observe(AutoLockEvent::Wake, 150, true);
    let flow = flows.flow.as_ref().unwrap();
    assert_eq!(flow.phase, Phase::Cancelling);
    assert_eq!(flow.cancel_reason, Some(CancelReason::Lock));
    assert!(flow.capability.is_none());
}

#[test]
fn begin_refuses_covered_foreground_and_input_is_not_a_timing_class() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    let covered = VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE;
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, covered).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE
    );
    let inactive = VAULT_FACT_UNCOVERED | VAULT_FACT_DEVICE_SAFE;
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, inactive).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE
    );
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    let under_cover = submit_with_facts(ticket, &token, b"x", b"x", 1_001, covered);
    assert_eq!(under_cover.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE);
    let snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
    assert_eq!(
        snap.flags & VAULT_PASSPHRASE_ACCOUNT_FLAG_CAPABILITY_READY,
        0
    );
    assert_eq!(
        effects_done(ticket, 0, 1_002).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE
    );
    finish_clean(ticket);
}

fn submit_with_facts(
    ticket: u64,
    token: &[u8; 32],
    first: &[u8],
    confirmation: &[u8],
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    unsafe {
        vault_passphrase_account_submit(
            ticket,
            token.as_ptr(),
            token.len(),
            if first.is_empty() {
                std::ptr::null()
            } else {
                first.as_ptr()
            },
            first.len(),
            if confirmation.is_empty() {
                std::ptr::null()
            } else {
                confirmation.as_ptr()
            },
            confirmation.len(),
            now_ms,
            facts,
        )
    }
}

#[test]
fn fail_refuses_stale_revision_and_unknown_outcome() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    assert_eq!(submit(ticket, &token, b"fail", b"fail", 1_001).reply, 0);
    let rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(
        vault_passphrase_account_fail(
            ticket,
            rev + 1,
            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED,
            1_002
        )
        .reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE
    );
    assert_eq!(
        vault_passphrase_account_fail(ticket, rev, 77, 1_003).status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_PREPARING
    );
    let failed =
        vault_passphrase_account_fail(ticket, rev, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE, 1_004);
    assert_eq!(failed.reply, 0);
    effects_done(ticket, 0, 1_005);
    let done = effects_done(ticket, 0, 1_006);
    assert_eq!(done.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED
    );
    finish_clean(ticket);
}

fn drive_lifecycle_until_reply(ticket: u64, mut now_ms: u64) -> u32 {
    for _ in 0..64 {
        let drained = vault_lifecycle_event(LIFECYCLE_DRAIN, now_ms, FRONT, 0);
        now_ms = now_ms.saturating_add(10);
        let woke = vault_lifecycle_event(LIFECYCLE_WAKE, now_ms, FRONT, ticket);
        if woke.reply != 0 {
            return woke.reply;
        }
        if drained.wake_ms == 0 && woke.wake_ms == 0 {
            break;
        }
    }
    0
}

#[test]
fn real_hidden_open_retries_wrong_word_then_commits_and_user_close_releases() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    // A mismatched confirmation is the wrong extra word: it spends the
    // capability, cleans up and only then mints a fresh one with feedback.
    assert_eq!(
        submit(ticket, &token, b"public first", b"public second", 1_001).reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE
    );
    let retry_snap = vault_passphrase_account_snapshot(ticket);
    assert_eq!(
        retry_snap.phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_RETRY_CLEANUP
    );
    assert_eq!(retry_snap.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL);
    assert_eq!(effects_done(ticket, 0, 1_002).reply, 0);
    let ready = vault_passphrase_account_snapshot(ticket);
    assert_eq!(ready.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_INPUT);
    assert_eq!(ready.feedback, VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_MISMATCH);
    assert_ne!(ready.revision, retry_snap.revision);
    let fresh = read_token(ticket);
    assert_ne!(fresh, token);
    assert_eq!(
        submit(
            ticket,
            &fresh,
            b"public hidden phrase",
            b"public hidden phrase",
            1_003
        )
        .reply,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE
    );
    let prep_rev = vault_passphrase_account_snapshot(ticket).revision;
    let prepared = prepare(ticket, prep_rev, &payload, 1_004);
    assert_eq!(prepared.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).phase,
        VAULT_PASSPHRASE_ACCOUNT_PHASE_COMMITTING
    );
    let commit_rev = vault_passphrase_account_snapshot(ticket).revision;
    let committed = vault_passphrase_account_commit(ticket, commit_rev, 1_005);
    assert_eq!(committed.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED);
    assert_eq!(vault_passphrase_context_status().kind, 2);
    assert_eq!(vault_work_faults(), 0);
    // Native acknowledges the terminal retire and ends its input work.
    effects_done(ticket, 0, 1_006);
    finish_clean(ticket);
    // User close runs the real hidden-context close through lifecycle drain.
    let close = vault_passphrase_account_close(ticket, 1_010);
    assert_eq!(close.status, VaultNativeStatus::Ok);
    let close_ticket = if close.ticket != 0 {
        close.ticket
    } else {
        vault_passphrase_account_snapshot(ticket).close_ticket
    };
    assert_ne!(close_ticket, 0);
    let reply = if close.reply != 0 {
        close.reply
    } else {
        // Flow was cleared at work_end, so the direct close ticket answers.
        drive_lifecycle_until_reply(close_ticket, 1_020)
    };
    assert_eq!(reply, LIFECYCLE_REPLY_CLOSED);
    assert_eq!(vault_passphrase_context_status().kind, 1);
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn wake_exactly_at_deadline_acts_while_retry_is_still_ahead() {
    // Normal budget: the retry is set later than the deadline, yet WAKE at the
    // deadline must drain and latch instead of waiting for the retry time.
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"retry ahead", b"retry ahead", 1_001);
    let claim = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    assert_eq!(vault_passphrase_account_cancel(ticket, 1_002).reply, 0);
    effects_done(ticket, 0, 1_003);
    {
        let mut owner = healthy_lock().unwrap();
        let flow = owner.flows.passphrase_account.flow.as_mut().unwrap();
        let deadline = 121_002;
        flow.cleanup_deadline = Some(CleanupDeadline::new(deadline - 500, deadline));
        flow.retry_at_ms = deadline + 10_000;
    }
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 121_002, FRONT, 0);
    let normal = vault_passphrase_account_snapshot(ticket);
    assert_eq!(
        normal.outcome,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_ne!(vault_work_faults(), 0);
    drop(claim);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 122_002, FRONT, 0);
    finish_clean(ticket);
}

#[test]
fn wake_at_sleep_budget_deadline_acts_while_retry_is_still_ahead() {
    let _global = crate::global_c_abi_test_guard();
    // Ten-second sleep-gap budget: a retry placed after the grace deadline must
    // not hide the ending when WAKE lands exactly on that grace deadline.
    let (ticket2, _) = setup_base(2_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket2, 2_000, FRONT).reply,
        0
    );
    let token2 = read_token(ticket2);
    submit(ticket2, &token2, b"grace retry", b"grace retry", 2_001);
    let claim2 = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    assert_eq!(vault_passphrase_account_cancel(ticket2, 2_002).reply, 0);
    effects_done(ticket2, 0, 2_003);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 122_002, FRONT, 0);
    {
        let mut owner = healthy_lock().unwrap();
        let flow = owner.flows.passphrase_account.flow.as_mut().unwrap();
        flow.retry_at_ms = 150_000;
    }
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 132_002, FRONT, 0);
    let budget = vault_passphrase_account_snapshot(ticket2);
    assert_eq!(
        budget.outcome,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
    );
    drop(claim2);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 133_002, FRONT, 0);
    finish_clean(ticket2);
}

#[test]
fn retired_ticket_submit_with_wrong_token_still_ends_the_flow() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let _token = read_token(ticket);
    healthy_lock()
        .unwrap()
        .lifecycle
        .private_work
        .retire_all(VAULT_WORK_RETIRE_LOCK);
    let wrong = [0u8; 32];
    let refused = submit(ticket, &wrong, b"wrong token", b"wrong token", 1_002);
    assert_eq!(refused.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED);
    assert_eq!(
        vault_passphrase_account_snapshot(ticket).ticket,
        0,
        "the first retired-ticket check ends the flow before token comparison"
    );
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn cancel_action_is_not_held_while_rust_drains_a_claimed_context() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"hold drain", b"hold drain", 1_001);
    let claim = Arc::clone(
        healthy_lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    let _ = vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 1_010, FRONT, 0);
    let locked = vault_passphrase_account_snapshot(ticket);
    assert_eq!(locked.phase, VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING);
    assert_eq!(locked.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL);
    assert_eq!(
        locked.retry_delay_ms, 0,
        "CANCEL closes the input now and does not wait for Rust's drain"
    );
    let _ = effects_done(ticket, 0, 1_011);
    for now in [1_020u64, 1_040, 1_080, 1_180] {
        let wake = vault_lifecycle_event(LIFECYCLE_WAKE, now, FRONT, 0);
        assert_eq!(wake.status, VaultNativeStatus::Ok);
        let snap = vault_passphrase_account_snapshot(ticket);
        assert_eq!(snap.action, VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL);
        assert_eq!(snap.retry_delay_ms, 0, "WAKE at {now} keeps CANCEL due now");
    }
    drop(claim);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 3_000, FRONT, 0);
    finish_clean(ticket);
}

#[test]
fn wake_only_driver_past_commit_deadline_ends_the_passphrase_account_flow() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(
        vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let token = read_token(ticket);
    submit(ticket, &token, b"deadline retry", b"deadline retry", 1_001);
    let prep_rev = vault_passphrase_account_snapshot(ticket).revision;
    assert_eq!(prepare(ticket, prep_rev, &payload, 1_002).reply, 0);
    let commit_rev = vault_passphrase_account_snapshot(ticket).revision;
    let deadline = 1_001 + 300_000;
    healthy_lock().unwrap().selection.export_worker_claims = 1;
    let pending = vault_passphrase_account_commit(ticket, commit_rev, deadline - 5);
    assert_eq!(pending.reply, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE);
    assert_eq!(pending.wake_ms, 5);
    assert_eq!(vault_passphrase_account_snapshot(ticket).retry_delay_ms, 10);
    healthy_lock().unwrap().selection.export_worker_claims = 0;
    let mut now = deadline - 5;
    let mut ended = false;
    for _ in 0..16 {
        let snap = vault_passphrase_account_snapshot(ticket);
        if snap.phase >= VAULT_PASSPHRASE_ACCOUNT_PHASE_OPENED {
            ended = true;
            break;
        }
        if snap.retry_delay_ms > 0 {
            now = now.saturating_add(snap.retry_delay_ms);
            let wake = vault_lifecycle_event(LIFECYCLE_WAKE, now, FRONT, 0);
            assert_eq!(wake.status, VaultNativeStatus::Ok);
        } else if snap.action == VAULT_PASSPHRASE_ACCOUNT_ACTION_COMMIT {
            let _ = vault_passphrase_account_commit(ticket, snap.revision, now);
        } else if snap.action == VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL {
            let _ = effects_done(ticket, 0, now);
        } else {
            now = now.saturating_add(1);
            let _ = vault_lifecycle_event(LIFECYCLE_WAKE, now, FRONT, 0);
        }
    }
    assert!(
        ended,
        "the passphrase-account flow must end inside the WAKE-only driver"
    );
    let snap = vault_passphrase_account_snapshot(ticket);
    assert!(
        matches!(
            snap.phase,
            VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLED
                | VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSED
                | VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED
        ),
        "unexpected terminal passphrase-account phase {}",
        snap.phase
    );
    finish_clean(ticket);
}
