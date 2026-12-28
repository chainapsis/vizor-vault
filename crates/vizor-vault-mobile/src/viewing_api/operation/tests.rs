use super::*;

fn policy(enrolled: bool, signing_policy: u32) -> PolicyState {
    PolicyState {
        enrolled,
        signing_policy,
    }
}

#[test]
fn biometric_decision_matrix_for_every_purpose_and_policy() {
    for purpose in [
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_NONE,
    ] {
        assert!(!requires_biometric(
            purpose,
            policy(false, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL)
        ));
    }
    assert!(!requires_biometric(
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING,
        policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL)
    ));
    assert!(!requires_biometric(
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT,
        policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL)
    ));
    for purpose in [
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE,
    ] {
        assert!(requires_biometric(
            purpose,
            policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL)
        ));
    }
    for purpose in [
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE,
    ] {
        assert!(requires_biometric(
            purpose,
            policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS)
        ));
    }
    assert!(!requires_biometric(
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_NONE,
        policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS)
    ));
}

#[test]
fn policy_decode_rejects_unknown_or_inconsistent_states() {
    assert_eq!(
        PolicyState::decode(&[0, 1]),
        Some(policy(false, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL))
    );
    assert_eq!(
        PolicyState::decode(&[1, 1]),
        Some(policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL))
    );
    assert_eq!(
        PolicyState::decode(&[1, 2]),
        Some(policy(
            true,
            VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS
        ))
    );
    for bad in [
        &[][..],
        &[0][..],
        &[0, 2][..],
        &[2, 1][..],
        &[1, 0][..],
        &[1, 3][..],
        &[0, 1, 0][..],
    ] {
        assert!(PolicyState::decode(bad).is_none(), "{bad:?}");
    }
}

#[test]
fn snapshot_prompt_and_work_geometry_and_no_secret_fields() {
    assert_eq!(std::mem::size_of::<VaultCredentialSnapshot>(), 32);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, ticket), 0);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, action), 8);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, revision), 12);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, outcome), 16);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, flags), 20);
    assert_eq!(
        std::mem::offset_of!(VaultCredentialSnapshot, retry_delay_ms),
        24
    );
    assert_eq!(std::mem::size_of::<VaultCredentialPrompt>(), 24);
    assert_eq!(std::mem::size_of::<VaultCredentialWork>(), 32);
    let snapshot = VaultCredentialSnapshot {
        ticket: 7,
        action: VAULT_CREDENTIAL_ACTION_PROMPT,
        revision: 3,
        outcome: VAULT_CREDENTIAL_OUTCOME_NONE,
        flags: 0,
        retry_delay_ms: 0,
    };
    let debug = format!("{snapshot:?}");
    assert!(!debug.contains("012345"));
    assert!(!debug.contains("password"));
}

#[test]
fn second_prompt_token_generation_replaces_the_first_and_submit_is_one_use() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = crate::vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    let root = vizor_vault_store::multi_wallet::RootRecord::generate()
        .unwrap()
        .protected_record()
        .unwrap();
    let result = unsafe {
        vault_credential_begin(
            ticket,
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            1_000,
            1,
            0,
            [1u8; 24].as_ptr(),
            24,
        )
    };
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let snap = vault_credential_snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_PROMPT);
    let _ = root;
    let mut first = [0u8; 32];
    assert_eq!(
        unsafe { vault_credential_token(ticket, first.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    let mut second = [0u8; 32];
    assert_eq!(
        unsafe { vault_credential_token(ticket, second.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    assert_ne!(first, second);
    let stale = unsafe { vault_credential_submit(ticket, first.as_ptr(), first.len(), 1_000) };
    assert_eq!(stale.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    assert_eq!(
        vault_credential_snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_PROMPT
    );
    let accepted = unsafe { vault_credential_submit(ticket, second.as_ptr(), second.len(), 1_000) };
    assert_eq!(accepted.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(
        vault_credential_snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_ROOT_READ
    );
    let replay = unsafe { vault_credential_submit(ticket, second.as_ptr(), second.len(), 1_000) };
    assert_eq!(replay.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    let _ = vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, 1_000);
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn purpose_and_kind_matrix_accepts_only_supported_pairs() {
    assert_eq!(
        initial_prompt_purpose(
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK
        ),
        Some(VAULT_CREDENTIAL_PURPOSE_UNLOCK)
    );
    assert_eq!(
        initial_prompt_purpose(
            VAULT_CREDENTIAL_KIND_DELETE,
            VAULT_CREDENTIAL_PURPOSE_DELETE
        ),
        Some(VAULT_CREDENTIAL_PURPOSE_DELETE)
    );
    for purpose in [
        VAULT_CREDENTIAL_PURPOSE_SET,
        VAULT_CREDENTIAL_PURPOSE_CONFIRM,
    ] {
        assert_eq!(
            initial_prompt_purpose(VAULT_CREDENTIAL_KIND_SETUP, purpose),
            Some(VAULT_CREDENTIAL_PURPOSE_SET)
        );
    }
    for kind in [
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
    ] {
        assert_eq!(
            initial_prompt_purpose(kind, VAULT_CREDENTIAL_PURPOSE_AUTHORIZE),
            Some(VAULT_CREDENTIAL_PURPOSE_AUTHORIZE)
        );
        for purpose in [
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_CURRENT,
            VAULT_CREDENTIAL_PURPOSE_SET,
            VAULT_CREDENTIAL_PURPOSE_CONFIRM,
            VAULT_CREDENTIAL_PURPOSE_DELETE,
        ] {
            assert_eq!(initial_prompt_purpose(kind, purpose), None);
        }
    }
    for purpose in [
        VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        VAULT_CREDENTIAL_PURPOSE_CURRENT,
        VAULT_CREDENTIAL_PURPOSE_SET,
        VAULT_CREDENTIAL_PURPOSE_CONFIRM,
        VAULT_CREDENTIAL_PURPOSE_DELETE,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
    ] {
        assert_eq!(
            initial_prompt_purpose(VAULT_CREDENTIAL_KIND_UNLOCK, purpose),
            (purpose == VAULT_CREDENTIAL_PURPOSE_UNLOCK).then_some(VAULT_CREDENTIAL_PURPOSE_UNLOCK)
        );
        assert_eq!(
            initial_prompt_purpose(VAULT_CREDENTIAL_KIND_DELETE, purpose),
            (purpose == VAULT_CREDENTIAL_PURPOSE_DELETE).then_some(VAULT_CREDENTIAL_PURPOSE_DELETE)
        );
    }
}

#[test]
fn cancel_unknown_is_clean_only_before_commit_was_sent() {
    use super::{CancelOutcome, clean_before_commit, outcome_for_cancel};
    assert!(clean_before_commit(CancelOutcome::Unknown, false));
    assert!(!clean_before_commit(CancelOutcome::Unknown, true));
    assert_eq!(
        outcome_for_cancel(CancelOutcome::Unknown, VAULT_CREDENTIAL_REASON_USER, false),
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    assert_eq!(
        outcome_for_cancel(CancelOutcome::Unknown, VAULT_CREDENTIAL_REASON_USER, true),
        VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_eq!(
        outcome_for_cancel(
            CancelOutcome::Uncertain,
            VAULT_CREDENTIAL_REASON_USER,
            false
        ),
        VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_eq!(
        outcome_for_cancel(CancelOutcome::Changed, VAULT_CREDENTIAL_REASON_USER, true),
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
    );
}

#[test]
fn credential_results_report_the_other_owner_wake() {
    let _guard = crate::lock_process_owner_for_test();
    super::super::set_auto_lock_delay_seconds(30);
    let ticket = crate::vault_work_begin(crate::viewing_api::private_work::VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    let facts = crate::viewing_api::admission::VAULT_FACT_FOREGROUND;
    let began = unsafe {
        vault_credential_begin(
            ticket,
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            1_000,
            facts,
            0,
            [1u8; 24].as_ptr(),
            24,
        )
    };
    assert_eq!(began.status, VaultNativeStatus::Ok);
    let safe = facts | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    let background = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_BACKGROUND,
        1_000,
        safe,
        0,
    );
    assert_eq!(background.status, VaultNativeStatus::Ok);
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, 1_000);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert!(
        cancelled.wake_ms > 0 && cancelled.wake_ms <= 30_000,
        "credential result carries the background grace wake: {}",
        cancelled.wake_ms
    );
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn begin_keeps_the_native_clock_boot_identity() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = crate::vault_work_begin(crate::viewing_api::private_work::VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    let mut clock = [0u8; 24];
    clock[..16].copy_from_slice(b"unit-boot-000001");
    let facts = crate::viewing_api::admission::VAULT_FACT_FOREGROUND;
    let began = unsafe {
        vault_credential_begin(
            ticket,
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            1_000,
            facts,
            0,
            clock.as_ptr(),
            clock.len(),
        )
    };
    assert_eq!(began.status, VaultNativeStatus::Ok);
    {
        let owner = crate::viewing_api::healthy_lock().unwrap();
        let flow = owner.flows.operation.flow.as_ref().expect("flow");
        assert_eq!(&flow.clock_boot, &clock[..16]);
    }
    let _ = vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, 1_000);
    let _ = crate::vault_work_end(ticket);
}

fn setup_test_flow(ticket: u64, parent: u64, kind: u32) -> CredentialFlow {
    let mut flow = CredentialFlow::new(
        ticket,
        kind,
        VAULT_CREDENTIAL_PURPOSE_SET,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
        1_000,
        None,
        None,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_NONE,
        [1u8; 16],
        false,
    );
    flow.deadline_started = true;
    flow.deadline_ms = 1_000 + 120_000;
    flow
}

#[test]
fn setup_child_accessor_is_exact_and_takes_the_grant_once() {
    use crate::viewing_api::private_work::{VAULT_WORK_CREDENTIAL, VAULT_WORK_SETUP};
    let _guard = crate::lock_process_owner_for_test();
    let parent = crate::vault_work_begin(VAULT_WORK_SETUP);
    let child = crate::vault_work_begin(VAULT_WORK_CREDENTIAL);
    let other_parent = crate::vault_work_begin(VAULT_WORK_SETUP);
    let other_child = crate::vault_work_begin(VAULT_WORK_CREDENTIAL);
    {
        let mut owner = crate::viewing_api::healthy_lock().unwrap();
        let flow = setup_test_flow(child, parent, VAULT_CREDENTIAL_KIND_SETUP);
        owner.flows.operation.flow = Some(flow);
        assert!(matches!(
            take_setup_child(&mut owner, parent, child, 1_000),
            SetupChildTaken::Active
        ));
        assert!(matches!(
            take_setup_child(&mut owner, other_parent, child, 1_000),
            SetupChildTaken::Foreign
        ));
        assert!(matches!(
            take_setup_child(&mut owner, parent, 0xdead, 1_000),
            SetupChildTaken::Foreign
        ));
        let wrong_kind = setup_test_flow(child, parent, VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL);
        owner.flows.operation.flow = Some(wrong_kind);
        assert!(matches!(
            take_setup_child(&mut owner, parent, child, 1_000),
            SetupChildTaken::Foreign
        ));
        let mut completed = setup_test_flow(child, parent, VAULT_CREDENTIAL_KIND_SETUP);
        completed.complete(VAULT_CREDENTIAL_OUTCOME_COMPLETED);
        completed.grant = Some(Zeroizing::new(vec![7u8; 32]));
        owner.flows.operation.flow = Some(completed);
        match take_setup_child(&mut owner, parent, child, 1_000) {
            SetupChildTaken::Completed { grant } => {
                assert_eq!(grant.as_slice(), &[7u8; 32]);
            }
            _ => panic!("completed child must return its grant once"),
        }
        assert!(matches!(
            take_setup_child(&mut owner, parent, child, 1_000),
            SetupChildTaken::CompletedWithoutGrant { expired: false }
        ));
        let mut terminal = setup_test_flow(child, parent, VAULT_CREDENTIAL_KIND_SETUP);
        terminal.complete(VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        owner.flows.operation.flow = Some(terminal);
        assert!(matches!(
            take_setup_child(&mut owner, parent, child, 1_000),
            SetupChildTaken::Terminal { outcome }
                if outcome == VAULT_CREDENTIAL_OUTCOME_CANCELLED
        ));
    }
    {
        let mut owner = crate::viewing_api::healthy_lock().unwrap();
        let flow = setup_test_flow(other_child, other_parent, VAULT_CREDENTIAL_KIND_SETUP);
        owner.flows.operation.flow = Some(flow);
    }
    let _ = crate::vault_work_end(other_child);
    {
        let mut owner = crate::viewing_api::healthy_lock().unwrap();
        assert!(matches!(
            take_setup_child(&mut owner, other_parent, other_child, 1_000),
            SetupChildTaken::Foreign
        ));
    }
    let _ = crate::vault_work_end(child);
    let _ = crate::vault_work_end(parent);
    let _ = crate::vault_work_end(other_parent);
}

#[test]
fn setup_child_accessor_queues_refused_grant_for_release_after_lock() {
    use crate::viewing_api::private_work::{VAULT_WORK_CREDENTIAL, VAULT_WORK_SETUP};
    let _guard = crate::lock_process_owner_for_test();
    let parent = crate::vault_work_begin(VAULT_WORK_SETUP);
    let child = crate::vault_work_begin(VAULT_WORK_CREDENTIAL);
    for (label, expired, cancel_reason, verification_only, expected_expired) in [
        ("expired", true, None, false, true),
        (
            "cancelled",
            false,
            Some(VAULT_CREDENTIAL_REASON_USER),
            false,
            false,
        ),
        ("verification", false, None, true, false),
    ] {
        let token = vec![0x5au8; 32];
        crate::wallet_api::steps::reset_cancel_records();
        {
            let mut owner = crate::viewing_api::healthy_lock().unwrap();
            let mut flow = setup_test_flow(child, parent, VAULT_CREDENTIAL_KIND_SETUP);
            flow.complete(VAULT_CREDENTIAL_OUTCOME_COMPLETED);
            flow.deadline_ms = if expired { 1_000 } else { 1_000 + 120_000 };
            if let Some(reason) = cancel_reason {
                flow.release.remember_reason(reason);
            }
            flow.verification_only = verification_only;
            flow.grant = Some(Zeroizing::new(token.clone()));
            owner.flows.operation.flow = Some(flow);
            let result = take_setup_child(&mut owner, parent, child, 1_000);
            assert!(
                matches!(
                    result,
                    SetupChildTaken::CompletedWithoutGrant { expired }
                        if expired == expected_expired
                ),
                "{label}"
            );
            assert!(
                crate::wallet_api::steps::cancel_records_for_test().is_empty(),
                "{label}: no wallet command runs under the Viewing lock"
            );
            assert_eq!(
                owner
                    .flows
                    .operation
                    .flow
                    .as_ref()
                    .unwrap()
                    .release
                    .grant_count(),
                1,
                "{label}"
            );
        }
        release_pending_grants();
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
        let records = loop {
            let records = crate::wallet_api::steps::cancel_records_for_test();
            if !records.is_empty() || std::time::Instant::now() >= deadline {
                break records;
            }
            std::thread::sleep(std::time::Duration::from_millis(1));
        };
        assert_eq!(records.len(), 1, "{label}");
        assert_eq!(records[0].0, token, "{label}: exact token");
        assert!(records[0].1, "{label}: command 10 runs after lock drop");
    }
    let _ = crate::vault_work_end(child);
    let _ = crate::vault_work_end(parent);
}

#[test]
fn consumed_approval_records_are_bounded_and_cleared_with_parent() {
    let _guard = crate::lock_process_owner_for_test();
    let parent = 7u64;
    {
        let mut owner = crate::viewing_api::healthy_lock().unwrap();
        for index in 0..70u8 {
            owner.flows.operation.remember_approval([index; 33], parent);
        }
        assert_eq!(owner.flows.operation.consumed_approvals.len(), 64);
        assert!(!owner.flows.operation.approval_consumed(&[0u8; 33]));
        assert!(owner.flows.operation.approval_consumed(&[69u8; 33]));
        let mut flow = setup_test_flow(0, parent, VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL);
        flow.complete(VAULT_CREDENTIAL_OUTCOME_COMPLETED);
        owner.flows.operation.flow = Some(flow);
    }
    parent_work_ended(parent);
    let owner = crate::viewing_api::healthy_lock().unwrap();
    assert!(owner.flows.operation.consumed_approvals.is_empty());
    assert!(
        owner
            .flows
            .operation
            .flow
            .as_ref()
            .is_some_and(|flow| flow.consumed_approval.is_none())
    );
}

#[test]
fn user_lock_claim_revokes_active_credential_flow_before_lifecycle() {
    let _guard = crate::lock_process_owner_for_test();
    let facts = crate::viewing_api::admission::VAULT_FACT_FOREGROUND
        | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    {
        let mut owner = crate::viewing_api::healthy_lock().unwrap();
        owner.flows.operation.flow = Some(setup_test_flow(77, 88, VAULT_CREDENTIAL_KIND_SETUP));
    }
    let id = crate::viewing_api::session::user_lock(2, facts, false).unwrap();
    assert_ne!(id, 0);
    let owner = crate::viewing_api::healthy_lock().unwrap();
    let flow = owner.flows.operation.flow.as_ref().expect("flow");
    assert_eq!(flow.action, VAULT_CREDENTIAL_ACTION_CANCEL);
}

#[test]
fn lifecycle_user_lock_revoke_runs_when_the_lock_joins_an_existing_attempt() {
    let _guard = crate::lock_process_owner_for_test();
    let facts = crate::viewing_api::admission::VAULT_FACT_FOREGROUND
        | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    let first = crate::viewing_api::session::user_lock(1, facts, false).unwrap();
    assert_ne!(first, 0);
    {
        let mut owner = crate::viewing_api::healthy_lock().unwrap();
        owner.flows.operation.flow = Some(setup_test_flow(77, 88, VAULT_CREDENTIAL_KIND_SETUP));
    }
    let locked = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_USER_LOCK,
        2,
        facts,
        0,
    );
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    assert_eq!(locked.ticket, first);
    let owner = crate::viewing_api::healthy_lock().unwrap();
    let flow = owner.flows.operation.flow.as_ref().expect("flow");
    assert_eq!(flow.action, VAULT_CREDENTIAL_ACTION_CANCEL);
}

#[cfg(test)]
mod exhaustive_release_orders {
    //! Every ordered sequence of 1..=4 distinct events from the 12-kind alphabet
    //! below is run from every credential phase that can hold a wallet token.
    //!
    //! Named orders that failed before the shared release state:
    //! - B1: `TicketEnd → ReleaseOK` from Policy (ended flow cleared the flag with
    //!   the same CANCELLED outcome and raised no revision/effect/wake).
    //! - B2b: `Cancel → ReleasePanic` (active flow kept the flag and no token).
    //! - Back/Lock side effect: `biometric cancel → Cancel → ReleaseOK` on the
    //!   paused unlock retry ended as CANCELLED instead of re-prompting (covered
    //!   by `cancel_during_paused_unlock_retry_release_ends_cancelled_not_prompt`).
    use super::super::*;
    use crate::wallet_api::release::ReleaseTruth;
    use crate::wallet_api::release::control::{self, Attempt, Deferred};
    use std::sync::Arc;
    use zeroize::Zeroizing;

    const TICKET: u64 = 77;
    const START: u64 = 1_000;

    const EV_CANCEL: u8 = 0;
    const EV_SECOND_CANCEL: u8 = 1;
    const EV_LOCK: u8 = 2;
    const EV_BACKGROUND: u8 = 3;
    const EV_TICKET_END: u8 = 4;
    const EV_WAKE: u8 = 5;
    const EV_DEADLINE: u8 = 6;
    const EV_RELEASE_OK: u8 = 7;
    const EV_RELEASE_PENDING: u8 = 8;
    const EV_RELEASE_UNCERTAIN: u8 = 9;
    const EV_RELEASE_PANIC: u8 = 10;
    const EV_RELEASE_START_FAILURE: u8 = 11;

    #[derive(Clone, Copy, Debug)]
    enum StartPhase {
        Policy,
        Biometric,
        Commit,
        Ack,
        RemoveEnrollment,
    }

    const START_PHASES: [StartPhase; 5] = [
        StartPhase::Policy,
        StartPhase::Biometric,
        StartPhase::Commit,
        StartPhase::Ack,
        StartPhase::RemoveEnrollment,
    ];

    fn make_flow(phase: StartPhase, now: u64) -> CredentialFlow {
        let mut flow = CredentialFlow::new(
            TICKET,
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            &[7u8; 33],
            &[0u8; 8],
            now,
            Some(VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL),
            Some([3u8; 17]),
            VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT,
            [1u8; 16],
            false,
        );
        flow.phase = match phase {
            StartPhase::Policy => Phase::Policy,
            StartPhase::Biometric => Phase::Biometric,
            StartPhase::Commit => Phase::Commit,
            StartPhase::Ack => Phase::Ack,
            StartPhase::RemoveEnrollment => Phase::RemoveEnrollment,
        };
        flow.action = match phase {
            StartPhase::Policy => VAULT_CREDENTIAL_ACTION_POLICY_READ,
            StartPhase::Biometric => VAULT_CREDENTIAL_ACTION_BIOMETRIC,
            StartPhase::Commit | StartPhase::Ack => VAULT_CREDENTIAL_ACTION_STEP,
            StartPhase::RemoveEnrollment => VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT,
        };
        flow.revision = 1;
        flow.unacked = true;
        flow.generation = 1;
        flow.deadline_started = true;
        flow.deadline_ms = now + FLOW_TIMEOUT_MS;
        flow.identity = Some([3u8; 17]);
        flow.commit_sent = matches!(
            phase,
            StartPhase::Commit | StartPhase::Ack | StartPhase::RemoveEnrollment
        );
        flow.settlement_changed = matches!(phase, StartPhase::RemoveEnrollment);
        flow.release
            .set_token(Some(Arc::new(Zeroizing::new(vec![0x5a; 32]))));
        flow
    }

    fn install(phase: StartPhase, now: u64) {
        let mut owner = crate::viewing_api::healthy_lock().unwrap();
        owner.flows.operation.flow = Some(make_flow(phase, now));
    }

    fn guarded_cancel(reason: u32, now: u64) -> VaultLifecycleResult {
        match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            cancel_flow_inner(TICKET, reason, now)
        })) {
            Ok(result) => result,
            Err(_) => {
                lock_after_credential_panic();
                abort_credential_after_panic();
                refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE)
            }
        }
    }

    struct Sim {
        now: u64,
        truth: ReleaseTruth,
        pending: Option<Deferred<VaultLifecycleResult>>,
    }

    impl Sim {
        fn check_pending_invariant(&self) {
            let owner = crate::viewing_api::healthy_lock().unwrap();
            let flow = owner
                .flows
                .operation
                .current(TICKET)
                .expect("installed flow");
            let snap = flow.snapshot();
            if snap.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING != 0 {
                assert!(
                    snap.retry_delay_ms > 0,
                    "pending release must report a retry delay"
                );
                assert_eq!(
                    flow.next_wake(self.now),
                    Some(snap.retry_delay_ms),
                    "pending release next_wake must match snapshot retry delay"
                );
            }
        }

        fn complete_pending(&mut self) {
            if let Some(deferred) = self.pending.as_mut() {
                if control::attempt_waiting() {
                    control::supply_and_step(Attempt::Unchanged);
                }
                if deferred.try_finish().is_some() {
                    self.pending = None;
                }
            } else if control::job_pending() {
                control::run_job_with(Attempt::Unchanged);
            }
        }

        fn wake(&mut self) {
            let mut owner = crate::viewing_api::healthy_lock().unwrap();
            owner
                .flows
                .operation
                .observe(AutoLockEvent::Wake, self.now, false);
            let _ = owner.flows.operation.follow(self.now);
            drop(owner);
            self.check_pending_invariant();
        }

        fn apply_release_event(&mut self, event: u8) {
            let attempt = match event {
                EV_RELEASE_PENDING => Attempt::Pending,
                EV_RELEASE_OK => Attempt::Unchanged,
                EV_RELEASE_UNCERTAIN => Attempt::Uncertain,
                EV_RELEASE_PANIC => Attempt::Panic,
                EV_RELEASE_START_FAILURE => Attempt::StartFailure,
                _ => unreachable!(),
            };
            let mut applied_truth = None;
            if self.pending.is_some() {
                if control::attempt_waiting() {
                    control::supply_and_step(attempt);
                }
                if let Some(deferred) = self.pending.as_mut()
                    && deferred.try_finish().is_some()
                {
                    self.pending = None;
                    applied_truth = Some(match attempt {
                        Attempt::Unchanged => ReleaseTruth::Clean,
                        Attempt::Pending => ReleaseTruth::Clean,
                        _ => ReleaseTruth::Uncertain,
                    });
                }
            } else if control::job_pending() {
                match attempt {
                    Attempt::Pending => {}
                    Attempt::Unchanged => {
                        control::run_job_with(Attempt::Unchanged);
                        applied_truth = Some(ReleaseTruth::Clean);
                    }
                    Attempt::Uncertain => {
                        control::run_job_with(Attempt::Uncertain);
                        applied_truth = Some(ReleaseTruth::Uncertain);
                    }
                    Attempt::Panic | Attempt::StartFailure => {
                        control::fail_job();
                        applied_truth = Some(ReleaseTruth::Uncertain);
                    }
                }
            }
            if let Some(truth) = applied_truth {
                self.truth = self.truth.strongest(truth);
            }
            self.check_pending_invariant();
        }

        fn dispatch_cancel(&mut self, reason: u32) {
            if let Some(deferred) = self.pending.as_mut() {
                let _ = deferred.try_finish();
                if self.pending.is_some() {
                    // A second cancel while the first release runs is a cheap
                    // non-blocking call on the main thread.
                    let _ = guarded_cancel(reason, self.now);
                    self.check_pending_invariant();
                    return;
                }
            }
            let now = self.now;
            let mut deferred = control::spawn_call(move || guarded_cancel(reason, now));
            if deferred.try_finish().is_some() {
                // Completed without a release wait.
            } else {
                self.pending = Some(deferred);
            }
            self.check_pending_invariant();
        }

        fn apply_event(&mut self, event: u8) {
            match event {
                EV_CANCEL | EV_SECOND_CANCEL => self.dispatch_cancel(VAULT_CREDENTIAL_REASON_USER),
                EV_LOCK => {
                    let mut owner = crate::viewing_api::healthy_lock().unwrap();
                    owner
                        .flows
                        .operation
                        .observe(AutoLockEvent::LockNow, self.now, true);
                }
                EV_BACKGROUND => {
                    let mut owner = crate::viewing_api::healthy_lock().unwrap();
                    owner
                        .flows
                        .operation
                        .observe(AutoLockEvent::Background, self.now, false);
                }
                EV_TICKET_END => {
                    parent_work_ended(TICKET);
                }
                EV_WAKE => {
                    let mut owner = crate::viewing_api::healthy_lock().unwrap();
                    owner
                        .flows
                        .operation
                        .observe(AutoLockEvent::Wake, self.now, false);
                    let _ = owner.flows.operation.follow(self.now);
                }
                EV_DEADLINE => {
                    let deadline = {
                        let owner = crate::viewing_api::healthy_lock().unwrap();
                        owner
                            .flows
                            .operation
                            .current(TICKET)
                            .map_or(self.now, |flow| flow.deadline_ms)
                    };
                    self.now = self.now.max(deadline);
                    let mut owner = crate::viewing_api::healthy_lock().unwrap();
                    owner
                        .flows
                        .operation
                        .observe(AutoLockEvent::Wake, self.now, false);
                    let _ = owner.flows.operation.follow(self.now);
                }
                EV_RELEASE_OK
                | EV_RELEASE_PENDING
                | EV_RELEASE_UNCERTAIN
                | EV_RELEASE_PANIC
                | EV_RELEASE_START_FAILURE => self.apply_release_event(event),
                _ => unreachable!(),
            }
            self.check_pending_invariant();
        }

        fn drive(&mut self) {
            let mut iterations = 0;
            loop {
                iterations += 1;
                assert!(iterations < 64, "drive did not settle");
                let state = {
                    let owner = crate::viewing_api::healthy_lock().unwrap();
                    let flow = owner
                        .flows
                        .operation
                        .current(TICKET)
                        .expect("installed flow");
                    let snap = flow.snapshot();
                    (
                        !flow.active(),
                        snap.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING != 0,
                        snap.retry_delay_ms,
                        snap.action,
                        flow.phase,
                        flow.deadline_ms,
                        flow.release.reason(),
                    )
                };
                if state.1 {
                    let delay = state.2.max(1);
                    self.now = self.now.saturating_add(delay);
                    self.complete_pending();
                    // The worker settles during the reported wait; WAKE
                    // observes the cleared flag / raised effect.
                    let mut owner = crate::viewing_api::healthy_lock().unwrap();
                    owner
                        .flows
                        .operation
                        .observe(AutoLockEvent::Wake, self.now, false);
                    let _ = owner.flows.operation.follow(self.now);
                    drop(owner);
                    self.check_pending_invariant();
                    continue;
                }
                if self.pending.is_some() || control::job_pending() {
                    self.complete_pending();
                    continue;
                }
                if state.0 {
                    break;
                }
                if state.3 == VAULT_CREDENTIAL_ACTION_CANCEL {
                    self.dispatch_cancel(VAULT_CREDENTIAL_REASON_USER);
                    continue;
                }
                if self.now < state.5 {
                    // Report the deadline wake and let our native driver act on
                    // the snapshot action; no other event is injected.
                    self.now = state.5;
                    self.wake();
                    continue;
                }
                match state.4 {
                    Phase::Ack => {
                        crate::wallet_api::steps::set_next_reply(
                            crate::wallet_api::steps::TestStep::Acknowledge,
                            crate::wallet_api::steps::STEP_OK,
                            0,
                            &[],
                        );
                        let _ = credential_acknowledge_impl(TICKET, self.now);
                    }
                    Phase::Commit => {
                        crate::wallet_api::steps::set_next_reply(
                            crate::wallet_api::steps::TestStep::Commit,
                            crate::wallet_api::steps::STEP_STALE,
                            0,
                            &[],
                        );
                        let _ = credential_commit_impl(TICKET, self.now);
                    }
                    Phase::RemoveEnrollment => {
                        let revision = {
                            let owner = crate::viewing_api::healthy_lock().unwrap();
                            owner.flows.operation.snapshot(TICKET).revision
                        };
                        let _ = unsafe {
                            credential_work_done_impl(
                                TICKET,
                                VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE,
                                VAULT_CREDENTIAL_WORK_RESULT_OK,
                                revision,
                                std::ptr::null(),
                                0,
                                self.now,
                            )
                        };
                    }
                    Phase::Policy
                    | Phase::Root
                    | Phase::Biometric
                    | Phase::Prompt
                    | Phase::Probe => {
                        // Cancellation was requested; the CANCEL action branch
                        // above drives it on the next iteration.
                        self.wake();
                    }
                    Phase::RetireBiometric | Phase::Terminal => {
                        panic!("unexpected phase in drive: {:?}", state.4);
                    }
                }
                self.check_pending_invariant();
            }
        }

        fn finish_checks(&mut self) {
            if let Some(deferred) = self.pending.as_mut() {
                let _ = deferred.try_finish();
            }
            assert!(self.pending.is_none(), "synchronous event thread left");
            assert!(!control::job_pending(), "cleanup job left pending");
            let owner = crate::viewing_api::healthy_lock().unwrap();
            let flow = owner
                .flows
                .operation
                .current(TICKET)
                .expect("installed flow");
            assert!(!flow.active(), "flow must end");
            assert_ne!(flow.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
            assert!(
                !flow.release.running(),
                "release must finish after driving delays and WAKE"
            );
            assert_eq!(
                flow.snapshot().flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING,
                0
            );
            assert!(
                flow.release.token().is_none() && flow.release.grant_count() == 0,
                "gate must be empty"
            );
            if self.truth == ReleaseTruth::Uncertain {
                assert_eq!(
                    flow.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
                    "outcome must not be cleaner than uncertain truth"
                );
            } else {
                assert_ne!(
                    flow.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
                    "clean truth must not report cleanup uncertainty"
                );
            }
            assert_eq!(flow.release.attempts(), 0);
            assert_eq!(flow.release.truth(), self.truth);
            if flow.release.worker_result().is_some() {
                assert_eq!(flow.release.worker_result(), Some(self.truth));
            }
            assert!(
                flow.unacked,
                "ending the release must raise a fresh revision/effect"
            );
            let _ = flow.snapshot();
            drop(owner);
            let mut owner = crate::viewing_api::healthy_lock().unwrap();
            assert!(
                owner.flows.operation.follow(self.now),
                "revision effect must repeat after release settlement"
            );
            drop(owner);
            // A fresh flow may start: no active flow, mark, token or gate claim.
            let mut owner = crate::viewing_api::healthy_lock().unwrap();
            assert!(!owner.flows.operation.active());
            owner.flows.operation.flow = None;
        }
    }

    #[test]
    fn credential_every_release_order_up_to_four_events_from_each_token_phase() {
        let _guard = crate::lock_process_owner_for_test();
        let _silence = control::PanicSilencer::new();
        let _control = control::arm();
        let mut orders = 0usize;
        let mut scenarios = 0usize;
        control::each_order(|order| {
            orders += 1;
            for phase in START_PHASES {
                scenarios += 1;
                // Each independent sequence starts its native clock at START.
                crate::viewing_api::reset_for_test();
                crate::round_api::freeze_elapsed_time_for_test();
                install(phase, START);
                let mut sim = Sim {
                    now: START,
                    truth: ReleaseTruth::Clean,
                    pending: None,
                };
                for &event in order {
                    sim.apply_event(event);
                }
                sim.drive();
                sim.finish_checks();
            }
        });
        assert_eq!(orders, 13_344, "number of ordered sequences");
        assert_eq!(scenarios, orders * START_PHASES.len());
    }
}
