use super::*;
use crate::viewing_api::private_work::{VAULT_WORK_ADDRESS_SCAN, vault_work_begin, vault_work_end};
use vault_store::native_vault::{VaultDraft, WORD_COUNT};

const FRONT: u32 = VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE;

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
        unsafe { vault_extra_word_token(ticket, out.as_mut_ptr()) },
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
        vault_extra_word_submit(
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
    unsafe { vault_extra_word_prepare(ticket, revision, payload.as_ptr(), payload.len(), now_ms) }
}

fn finish_clean(ticket: u64) {
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn snapshot_geometry_and_debug_carry_no_secret_fields() {
    let snapshot = VaultExtraWordSnapshot {
        ticket: 7,
        phase: VAULT_EXTRA_WORD_PHASE_INPUT,
        action: VAULT_EXTRA_WORD_ACTION_INPUT,
        revision: 1,
        outcome: 0,
        feedback: 0,
        flags: VAULT_EXTRA_WORD_FLAG_CAPABILITY_READY,
        close_ticket: 0,
        reserved: 0,
    };
    let debug = format!("{snapshot:?}");
    assert!(!debug.contains("token"));
    assert!(!debug.contains("passphrase"));
    assert!(!debug.contains("secret"));
    assert_eq!(std::mem::size_of::<VaultExtraWordSnapshot>(), 48);
}

#[test]
fn capability_is_one_use_and_wrong_token_preserves_it() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(vault_extra_word_begin(ticket, 1_000, FRONT).reply, 0);
    let token = read_token(ticket);
    let mut wrong = token;
    wrong[0] ^= 0xff;
    assert_eq!(
        submit(ticket, &wrong, b"alpha", b"alpha", 1_001).reply,
        VAULT_EXTRA_WORD_OUTCOME_CANCELLED
    );
    // Wrong token must not spend the capability.
    assert_eq!(read_token(ticket), token);

    let accepted = submit(ticket, &token, b"alpha", b"alpha", 1_002);
    assert_eq!(accepted.reply, VAULT_EXTRA_WORD_OUTCOME_NONE);
    assert_eq!(
        vault_extra_word_snapshot(ticket).phase,
        VAULT_EXTRA_WORD_PHASE_PREPARING
    );
    // Replaying the spent capability is refused.
    assert_eq!(
        submit(ticket, &token, b"alpha", b"alpha", 1_003).reply,
        VAULT_EXTRA_WORD_OUTCOME_CANCELLED
    );
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { vault_extra_word_token(ticket, out.as_mut_ptr()) },
        VaultNativeStatus::Pending
    );
    assert_eq!(vault_extra_word_cancel(ticket, 1_004).reply, 0);
    assert_eq!(
        vault_extra_word_effects_done(ticket, 0, 1_005).reply,
        VAULT_EXTRA_WORD_OUTCOME_CANCELLED
    );
    finish_clean(ticket);
}

#[test]
fn retry_after_mismatch_invalid_and_limit_mints_new_capability_only_after_cleanup() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(vault_extra_word_begin(ticket, 1_000, FRONT).reply, 0);

    let nfkd_over = format!("{}ab", "\u{fdfa}".repeat(31));
    let raw_over = vec![b'x'; 257];
    let cases: [(&[u8], &[u8], u32); 4] = [
        (b"first", b"second", VAULT_EXTRA_WORD_FEEDBACK_MISMATCH),
        (&[0xff], &[0xff], VAULT_EXTRA_WORD_FEEDBACK_INVALID),
        (
            nfkd_over.as_bytes(),
            nfkd_over.as_bytes(),
            VAULT_EXTRA_WORD_FEEDBACK_LIMIT,
        ),
        (
            raw_over.as_slice(),
            raw_over.as_slice(),
            VAULT_EXTRA_WORD_FEEDBACK_LIMIT,
        ),
    ];

    let mut previous = read_token(ticket);
    let mut now = 1_010;
    for (first, confirmation, expected_feedback) in cases {
        let res = submit(ticket, &previous, first, confirmation, now);
        assert_eq!(res.status, VaultNativeStatus::Ok);
        assert_ne!(res.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
        let snap = vault_extra_word_snapshot(ticket);
        assert_eq!(snap.phase, VAULT_EXTRA_WORD_PHASE_RETRY_CLEANUP);
        assert_eq!(snap.action, VAULT_EXTRA_WORD_ACTION_CANCEL);
        assert_ne!(snap.flags & VAULT_EXTRA_WORD_FLAG_RETRYING, 0);
        // No pending_hidden was left behind.
        assert!(healthy_lock().unwrap().pending_hidden.is_none());
        // Cannot read a fresh capability before cleanup completes.
        let mut blocked = [0u8; 32];
        assert_eq!(
            unsafe { vault_extra_word_token(ticket, blocked.as_mut_ptr()) },
            VaultNativeStatus::Pending
        );
        // Complete native input cleanup -> fresh capability minted with feedback.
        let cleaned = vault_extra_word_effects_done(ticket, 0, now + 1);
        assert_eq!(cleaned.status, VaultNativeStatus::Ok);
        let retry_snap = vault_extra_word_snapshot(ticket);
        assert_eq!(retry_snap.phase, VAULT_EXTRA_WORD_PHASE_INPUT);
        assert_eq!(retry_snap.action, VAULT_EXTRA_WORD_ACTION_INPUT);
        assert_eq!(retry_snap.feedback, expected_feedback);
        let next = read_token(ticket);
        assert_ne!(next, previous);
        previous = next;
        now += 10;
    }
    assert_eq!(vault_extra_word_cancel(ticket, now).reply, 0);
    vault_extra_word_effects_done(ticket, 0, now + 1);
    finish_clean(ticket);
}

#[test]
fn input_is_untimed_and_120s_attempt_expires_on_sleep_inclusive_clock() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(vault_extra_word_begin(ticket, 1_000, FRONT).reply, 0);
    let token = read_token(ticket);
    // Hours of typing must not expire the untimed input phase.
    let wake_idle = vault_lifecycle_event(LIFECYCLE_WAKE, 36_000_000, FRONT, 0);
    assert_eq!(wake_idle.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_extra_word_snapshot(ticket).phase,
        VAULT_EXTRA_WORD_PHASE_INPUT
    );

    // Submitting at t = 36_000_000 starts the 120s attempt deadline.
    let sub = submit(ticket, &token, b"sleep test", b"sleep test", 36_000_000);
    assert_eq!(sub.wake_ms, 120_000);
    let snap = vault_extra_word_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_EXTRA_WORD_PHASE_PREPARING);

    // Jump now_ms past 120s while Instant barely moves.
    let expired = vault_lifecycle_event(LIFECYCLE_WAKE, 36_120_000, FRONT, 0);
    assert_ne!(expired.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    assert!(healthy_lock().unwrap().pending_hidden.is_none());
    let done = vault_extra_word_effects_done(ticket, 0, 36_120_001);
    assert_eq!(done.reply, VAULT_EXTRA_WORD_OUTCOME_EXPIRED);
    assert_eq!(
        vault_extra_word_snapshot(ticket).phase,
        VAULT_EXTRA_WORD_PHASE_FAILED
    );
    finish_clean(ticket);

    // Also prove expiry at COMMITTING phase.
    let (ticket2, _) = setup_base(50_000_000);
    assert_eq!(vault_extra_word_begin(ticket2, 50_000_000, FRONT).reply, 0);
    let token2 = read_token(ticket2);
    submit(ticket2, &token2, b"commit exp", b"commit exp", 50_000_000);
    let rev = vault_extra_word_snapshot(ticket2).revision;
    let prep = prepare(ticket2, rev, &payload, 50_000_005);
    assert_eq!(prep.reply, VAULT_EXTRA_WORD_OUTCOME_NONE);
    let commit_rev = vault_extra_word_snapshot(ticket2).revision;
    let commit_exp = vault_extra_word_commit(ticket2, commit_rev, 50_120_000);
    assert_eq!(commit_exp.reply, VAULT_EXTRA_WORD_OUTCOME_EXPIRED);
    assert!(healthy_lock().unwrap().pending_hidden.is_none());
    assert!(healthy_lock().unwrap().active_hidden.is_none());
    assert_eq!(
        vault_extra_word_effects_done(ticket2, 0, 50_120_001).reply,
        VAULT_EXTRA_WORD_OUTCOME_EXPIRED
    );
    finish_clean(ticket2);
}

#[test]
fn prepare_then_commit_order_opens_hidden_context() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(vault_extra_word_begin(ticket, 1_000, FRONT).reply, 0);
    let token = read_token(ticket);
    submit(ticket, &token, b"open me", b"open me", 1_001);
    let prep_rev = vault_extra_word_snapshot(ticket).revision;
    // Commit before prepare is refused as stale.
    assert_eq!(
        vault_extra_word_commit(ticket, prep_rev, 1_002).reply,
        VAULT_EXTRA_WORD_OUTCOME_STALE
    );
    // Prepare with wrong revision is refused as stale.
    assert_eq!(
        prepare(ticket, prep_rev + 99, &payload, 1_003).reply,
        VAULT_EXTRA_WORD_OUTCOME_STALE
    );
    let prepared = prepare(ticket, prep_rev, &payload, 1_004);
    assert_eq!(prepared.reply, VAULT_EXTRA_WORD_OUTCOME_NONE);
    let commit_snap = vault_extra_word_snapshot(ticket);
    assert_eq!(commit_snap.phase, VAULT_EXTRA_WORD_PHASE_COMMITTING);
    assert_eq!(commit_snap.action, VAULT_EXTRA_WORD_ACTION_COMMIT);
    let committed = vault_extra_word_commit(ticket, commit_snap.revision, 1_005);
    assert_eq!(committed.reply, VAULT_EXTRA_WORD_OUTCOME_OPENED);
    assert_eq!(
        vault_extra_word_snapshot(ticket).phase,
        VAULT_EXTRA_WORD_PHASE_OPENED
    );
    assert_eq!(vault_passphrase_context_status().kind, 2);
    finish_clean(ticket);
}

#[test]
fn commit_failure_cancels_once_and_latches_storage_fault() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, payload) = setup_base(1_000);
    assert_eq!(vault_extra_word_begin(ticket, 1_000, FRONT).reply, 0);
    let token = read_token(ticket);
    submit(ticket, &token, b"commit fail", b"commit fail", 1_001);
    let prep_rev = vault_extra_word_snapshot(ticket).revision;
    assert_eq!(
        prepare(ticket, prep_rev, &payload, 1_002).reply,
        VAULT_EXTRA_WORD_OUTCOME_NONE
    );
    let commit_rev = vault_extra_word_snapshot(ticket).revision;
    // Simulate a live export worker claim that causes commit_inner to fail Pending.
    healthy_lock().unwrap().export_worker_claims = 1;
    let failed = vault_extra_word_commit(ticket, commit_rev, 1_003);
    assert_eq!(failed.reply, VAULT_EXTRA_WORD_OUTCOME_STORAGE);
    assert!(healthy_lock().unwrap().pending_hidden.is_none());
    assert!(healthy_lock().unwrap().active_hidden.is_none());
    let done = vault_extra_word_effects_done(ticket, 0, 1_004);
    assert_eq!(done.reply, VAULT_EXTRA_WORD_OUTCOME_STORAGE);
    assert_ne!(vault_work_faults(), 0);
    healthy_lock().unwrap().export_worker_claims = 0;
    finish_clean(ticket);
}

#[test]
fn cancel_waits_by_wake_with_backoff_and_timeout_latches_uncertain() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(vault_extra_word_begin(ticket, 1_000, FRONT).reply, 0);
    let token = read_token(ticket);
    submit(ticket, &token, b"drain me", b"drain me", 1_001);
    // Hold a real Arc<HiddenAuthorization> claim like an in-flight prepare worker.
    let claim = Arc::clone(
        healthy_lock()
            .unwrap()
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    let cancelled = vault_extra_word_cancel(ticket, 1_010);
    assert_eq!(cancelled.status, VaultNativeStatus::Ok);
    assert_eq!(cancelled.wake_ms, 10);
    assert_eq!(
        vault_extra_word_snapshot(ticket).phase,
        VAULT_EXTRA_WORD_PHASE_CANCELLING
    );
    assert_eq!(vault_extra_word_effects_done(ticket, 0, 1_011).reply, 0);
    // Backoff doubles via wake without polling.
    let w1 = vault_lifecycle_event(LIFECYCLE_WAKE, 1_020, FRONT, 0);
    assert_eq!(w1.wake_ms, 20);
    let w2 = vault_lifecycle_event(LIFECYCLE_WAKE, 1_040, FRONT, 0);
    assert_eq!(w2.wake_ms, 40);
    assert_eq!(
        vault_extra_word_snapshot(ticket).phase,
        VAULT_EXTRA_WORD_PHASE_CANCELLING
    );
    // Dropping the worker claim lets the next wake settle cleanly.
    drop(claim);
    let settled = vault_lifecycle_event(LIFECYCLE_WAKE, 1_080, FRONT, 0);
    assert_ne!(settled.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    let snap = vault_extra_word_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_EXTRA_WORD_PHASE_CANCELLED);
    assert_eq!(snap.outcome, VAULT_EXTRA_WORD_OUTCOME_CANCELLED);
    finish_clean(ticket);

    // Timeout while claim is still held latches CLEANUP_UNCERTAIN + fault.
    let (ticket2, _) = setup_base(2_000);
    assert_eq!(vault_extra_word_begin(ticket2, 2_000, FRONT).reply, 0);
    let token2 = read_token(ticket2);
    submit(ticket2, &token2, b"stuck", b"stuck", 2_001);
    let _stuck = Arc::clone(
        healthy_lock()
            .unwrap()
            .pending_hidden
            .as_ref()
            .unwrap()
            .authorization
            .as_ref()
            .unwrap(),
    );
    vault_extra_word_cancel(ticket2, 2_010);
    vault_extra_word_effects_done(ticket2, 0, 2_011);
    let timed_out = vault_lifecycle_event(LIFECYCLE_WAKE, 122_010, FRONT, 0);
    assert_ne!(timed_out.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    let snap2 = vault_extra_word_snapshot(ticket2);
    assert_eq!(snap2.phase, VAULT_EXTRA_WORD_PHASE_FAILED);
    assert_eq!(snap2.outcome, VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN);
    assert_ne!(vault_work_faults(), 0);
    finish_clean(ticket2);
}

#[test]
fn user_close_closes_input_first_then_context_and_blocks_on_cleanup_fault() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(vault_extra_word_begin(ticket, 1_000, FRONT).reply, 0);
    let close = vault_extra_word_close(ticket, 1_005);
    assert_eq!(close.status, VaultNativeStatus::Ok);
    let snap = vault_extra_word_snapshot(ticket);
    // Input closes first; no close_ticket is requested yet.
    assert_eq!(snap.phase, VAULT_EXTRA_WORD_PHASE_CANCELLING);
    assert_eq!(snap.action, VAULT_EXTRA_WORD_ACTION_CANCEL);
    assert_eq!(snap.close_ticket, 0);
    assert_ne!(snap.flags & VAULT_EXTRA_WORD_FLAG_CLOSING_AFTER_INPUT, 0);
    // Confirm input closed -> now context close begins.
    let after_input = vault_extra_word_effects_done(ticket, 0, 1_006);
    assert_eq!(after_input.status, VaultNativeStatus::Ok);
    let snap2 = vault_extra_word_snapshot(ticket);
    assert_eq!(snap2.phase, VAULT_EXTRA_WORD_PHASE_CLOSING_CONTEXT);
    assert_eq!(snap2.action, VAULT_EXTRA_WORD_ACTION_CLOSE_CONTEXT);
    assert_ne!(snap2.close_ticket, 0);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 1_007, FRONT, 0);
    let snap3 = vault_extra_word_snapshot(ticket);
    assert_eq!(snap3.phase, VAULT_EXTRA_WORD_PHASE_CLOSED);
    finish_clean(ticket);

    // Fault during input cleanup blocks context close and latches fault.
    let (ticket2, _) = setup_base(2_000);
    assert_eq!(vault_extra_word_begin(ticket2, 2_000, FRONT).reply, 0);
    vault_extra_word_close(ticket2, 2_005);
    let faulted = vault_extra_word_effects_done(ticket2, VAULT_FACT_CLEANUP_FAULT, 2_006);
    assert_eq!(faulted.reply, VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN);
    let snap_f = vault_extra_word_snapshot(ticket2);
    assert_eq!(snap_f.phase, VAULT_EXTRA_WORD_PHASE_FAILED);
    assert_eq!(snap_f.close_ticket, 0);
    assert_ne!(vault_work_faults(), 0);
    finish_clean(ticket2);
}

#[test]
fn auth_failures_drain_pending_context_before_terminal() {
    for outcome in [
        VAULT_EXTRA_WORD_OUTCOME_CANCELLED,
        VAULT_EXTRA_WORD_OUTCOME_DENIED,
        VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE,
    ] {
        let _global = crate::global_c_abi_test_guard();
        let (ticket, _payload) = setup_base(1_000);
        assert_eq!(vault_extra_word_begin(ticket, 1_000, FRONT).reply, 0);
        let token = read_token(ticket);
        submit(ticket, &token, b"auth fail", b"auth fail", 1_001);
        let rev = vault_extra_word_snapshot(ticket).revision;
        let claim = Arc::clone(
            healthy_lock()
                .unwrap()
                .pending_hidden
                .as_ref()
                .unwrap()
                .authorization
                .as_ref()
                .unwrap(),
        );
        let res = vault_extra_word_fail(ticket, rev, outcome, 1_002);
        assert_eq!(res.wake_ms, 10);
        assert_eq!(
            vault_extra_word_snapshot(ticket).phase,
            VAULT_EXTRA_WORD_PHASE_CANCELLING
        );
        vault_extra_word_effects_done(ticket, 0, 1_003);
        assert_eq!(
            vault_extra_word_snapshot(ticket).phase,
            VAULT_EXTRA_WORD_PHASE_CANCELLING
        );
        drop(claim);
        vault_lifecycle_event(LIFECYCLE_WAKE, 1_012, FRONT, 0);
        let snap = vault_extra_word_snapshot(ticket);
        assert_eq!(snap.outcome, outcome);
        finish_clean(ticket);
    }
}

#[test]
fn lock_background_and_destroy_wipe_capability_and_context() {
    for event in [LIFECYCLE_BACKGROUND, LIFECYCLE_LOCK_NOW, LIFECYCLE_DETACHED] {
        let _global = crate::global_c_abi_test_guard();
        let (ticket, _payload) = setup_base(1_000);
        assert_eq!(vault_extra_word_begin(ticket, 1_000, FRONT).reply, 0);
        let res = vault_lifecycle_event(event, 1_010, FRONT, 0);
        assert_ne!(res.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
        let snap = vault_extra_word_snapshot(ticket);
        assert_eq!(snap.phase, VAULT_EXTRA_WORD_PHASE_CANCELLING);
        assert_eq!(snap.flags & VAULT_EXTRA_WORD_FLAG_CAPABILITY_READY, 0);
        let mut out = [0u8; 32];
        assert_eq!(
            unsafe { vault_extra_word_token(ticket, out.as_mut_ptr()) },
            VaultNativeStatus::Pending
        );
        let done = vault_extra_word_effects_done(ticket, 0, 1_011);
        assert_eq!(done.reply, VAULT_EXTRA_WORD_OUTCOME_INACTIVE);
        finish_clean(ticket);
    }
}

#[test]
fn hidden_wallet_existence_does_not_leak_in_public_outputs() {
    let mut snapshots = Vec::new();
    for phrase in [&b""[..], b"ordinary passphrase", b"never-used-hidden-98765"] {
        let _global = crate::global_c_abi_test_guard();
        let (ticket, payload) = setup_base(1_000);
        let b = vault_extra_word_begin(ticket, 1_000, FRONT);
        let token = read_token(ticket);
        let s = submit(ticket, &token, phrase, phrase, 1_001);
        let snap_p = vault_extra_word_snapshot(ticket);
        let p = prepare(ticket, snap_p.revision, &payload, 1_002);
        let snap_c = vault_extra_word_snapshot(ticket);
        let c = vault_extra_word_commit(ticket, snap_c.revision, 1_003);
        let snap_o = vault_extra_word_snapshot(ticket);
        snapshots.push([
            b.reply,
            s.reply,
            p.reply,
            c.reply,
            snap_p.phase,
            snap_p.action,
            snap_p.feedback,
            snap_p.flags,
            snap_c.phase,
            snap_c.action,
            snap_o.phase,
            snap_o.outcome,
            snap_o.feedback,
            snap_o.flags,
        ]);
        finish_clean(ticket);
    }
    assert_eq!(snapshots[0], snapshots[1]);
    assert_eq!(snapshots[1], snapshots[2]);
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
        assert_eq!(res.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    }
}

#[test]
fn ack_requires_exact_revision_and_wrong_work_kind_is_refused() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 1_000, FRONT, 0);
    let wrong_kind = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    assert_eq!(
        vault_extra_word_begin(wrong_kind, 1_000, FRONT).reply,
        VAULT_EXTRA_WORD_OUTCOME_STALE
    );
    assert_eq!(vault_work_end(wrong_kind), VaultNativeStatus::Ok);

    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let begun = vault_extra_word_begin(ticket, 1_000, FRONT);
    assert_ne!(begun.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    let rev = vault_extra_word_snapshot(ticket).revision;
    assert_ne!(
        vault_extra_word_ack(ticket, rev + 1).effects & LIFECYCLE_EFFECT_SETUP_CHANGED,
        0
    );
    assert_eq!(
        vault_extra_word_ack(ticket, rev).effects & LIFECYCLE_EFFECT_SETUP_CHANGED,
        0
    );
    vault_extra_word_cancel(ticket, 1_001);
    vault_extra_word_effects_done(ticket, 0, 1_002);
    finish_clean(ticket);
}

#[test]
fn poisoned_owner_fails_closed_without_aborting() {
    let _global = crate::global_c_abi_test_guard();
    let (ticket, _payload) = setup_base(1_000);
    assert_eq!(vault_extra_word_begin(ticket, 1_000, FRONT).reply, 0);
    let panic = catch_unwind(|| {
        let _guard = owner().lock().unwrap();
        panic!("poison for test");
    });
    assert!(panic.is_err());
    assert_eq!(
        vault_extra_word_cancel(ticket, 1_010).status,
        VaultNativeStatus::Internal
    );
    assert_eq!(vault_extra_word_snapshot(ticket).ticket, 0);
}
