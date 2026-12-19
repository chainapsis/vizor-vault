use super::*;
use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
use crate::viewing_api::lifecycle::{
    LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_INACTIVE, LIFECYCLE_LOCK_NOW,
    LIFECYCLE_USER_LOCK, LIFECYCLE_WAKE, vault_lifecycle_event,
};
use crate::viewing_api::operation::LIFECYCLE_EFFECT_CREDENTIAL_CHANGED;
use crate::viewing_api::private_work::{VAULT_WORK_CREDENTIAL, VAULT_WORK_SIGNING_ROUND};
use crate::viewing_api::{owner, vault_work_begin, vault_work_end};

const NOW: u64 = 1_000_000;
const DEADLINE: u64 = NOW + PROTECTED_TIMEOUT_MS;
const FOREGROUND: u32 = VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Ev {
    Cancel,
    SecondCancel,
    Lock,
    Background,
    Inactive,
    Active,
    TicketEnd,
    Wake,
    Deadline,
    Ack,
    StaleAck,
    ResultOk,
    ResultFailed,
    ResultUncertain,
}

const ALL_EVENTS: [Ev; 14] = [
    Ev::Cancel,
    Ev::SecondCancel,
    Ev::Lock,
    Ev::Background,
    Ev::Inactive,
    Ev::Active,
    Ev::TicketEnd,
    Ev::Wake,
    Ev::Deadline,
    Ev::Ack,
    Ev::StaleAck,
    Ev::ResultOk,
    Ev::ResultFailed,
    Ev::ResultUncertain,
];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum StartPhase {
    Starting,
    RunningPreCommit,
    RunningCommitSent,
    CancellingWithWork,
}

const START_PHASES: [StartPhase; 4] = [
    StartPhase::Starting,
    StartPhase::RunningPreCommit,
    StartPhase::RunningCommitSent,
    StartPhase::CancellingWithWork,
];

/// Drives the **real** `vault_protected_*` and `vault_lifecycle_event` exports
/// with a controlled clock and worker. Reads only real snapshots and
/// `vault_protected_is_slot_free()` — no in-memory model.
struct RealSlotHarness {
    ticket: u64,
    ticket_ended: bool,
    now_ms: u64,
    work_pending: bool,
    commit_sent: bool,
    saw_cancel_or_stop: bool,
    saw_uncertain: bool,
    saw_failed: bool,
    saw_ok_committed: bool,
    saw_ok_pre_commit: bool,
}

impl RealSlotHarness {
    fn new(phase: StartPhase) -> Self {
        setup_active_lifecycle();
        let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
        assert_ne!(ticket, 0);
        let begun = vault_protected_begin(
            ticket,
            VAULT_PROTECTED_INTENT_NETWORK_SWITCH,
            NOW,
            FOREGROUND,
        );
        assert_eq!(begun.reply, VAULT_PROTECTED_OUTCOME_NONE);
        let mut work_pending = false;
        let mut commit_sent = false;
        let mut saw_cancel_or_stop = false;
        match phase {
            StartPhase::Starting => {}
            StartPhase::RunningPreCommit => {
                assert_eq!(
                    vault_protected_begin_work(ticket, 0, NOW).reply,
                    VAULT_PROTECTED_OUTCOME_NONE
                );
                work_pending = true;
            }
            StartPhase::RunningCommitSent => {
                assert_eq!(
                    vault_protected_begin_work(ticket, 1, NOW).reply,
                    VAULT_PROTECTED_OUTCOME_NONE
                );
                work_pending = true;
                commit_sent = true;
            }
            StartPhase::CancellingWithWork => {
                assert_eq!(
                    vault_protected_begin_work(ticket, 0, NOW).reply,
                    VAULT_PROTECTED_OUTCOME_NONE
                );
                let _ = vault_protected_cancel(ticket, VAULT_PROTECTED_REASON_USER, NOW);
                work_pending = true;
                saw_cancel_or_stop = true;
            }
        }
        Self {
            ticket,
            ticket_ended: false,
            now_ms: NOW,
            work_pending,
            commit_sent,
            saw_cancel_or_stop,
            saw_uncertain: false,
            saw_failed: false,
            saw_ok_committed: false,
            saw_ok_pre_commit: false,
        }
    }

    fn apply(&mut self, ev: Ev) {
        let before = vault_protected_snapshot(self.ticket);
        let was_busy = before.flags & VAULT_PROTECTED_FLAG_SLOT_FREE == 0;
        match ev {
            Ev::Cancel | Ev::SecondCancel => {
                if was_busy {
                    self.saw_cancel_or_stop = true;
                }
                let _ =
                    vault_protected_cancel(self.ticket, VAULT_PROTECTED_REASON_USER, self.now_ms);
            }
            Ev::Lock => {
                if was_busy {
                    self.saw_cancel_or_stop = true;
                }
                let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, self.now_ms, FOREGROUND, 0);
            }
            Ev::Background => {
                if was_busy {
                    self.saw_cancel_or_stop = true;
                }
                let _ = vault_lifecycle_event(
                    LIFECYCLE_BACKGROUND,
                    self.now_ms,
                    VAULT_FACT_DEVICE_SAFE,
                    0,
                );
            }
            Ev::Inactive => {
                let _ = vault_lifecycle_event(
                    LIFECYCLE_INACTIVE,
                    self.now_ms,
                    VAULT_FACT_DEVICE_SAFE,
                    0,
                );
            }
            Ev::Active => {
                let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, self.now_ms, FOREGROUND, 0);
            }
            Ev::TicketEnd => {
                if was_busy {
                    self.saw_cancel_or_stop = true;
                }
                if !self.ticket_ended {
                    self.ticket_ended = true;
                    assert_eq!(vault_work_end(self.ticket), VaultNativeStatus::Ok);
                }
            }
            Ev::Wake => {
                let r = vault_lifecycle_event(LIFECYCLE_WAKE, self.now_ms, FOREGROUND, 0);
                if self.now_ms >= DEADLINE && self.work_pending {
                    assert_ne!(r.wake_ms, 1, "B3a: wake spun at 1 ms after deadline");
                }
            }
            Ev::Deadline => {
                self.now_ms = DEADLINE;
                if was_busy {
                    self.saw_cancel_or_stop = true;
                }
                let _ = vault_lifecycle_event(LIFECYCLE_WAKE, self.now_ms, FOREGROUND, 0);
            }
            Ev::Ack => {
                let _ = vault_protected_ack(self.ticket, before.revision, self.now_ms);
            }
            Ev::StaleAck => {
                let _ = vault_protected_ack(
                    self.ticket,
                    before.revision.saturating_sub(1),
                    self.now_ms,
                );
            }
            Ev::ResultOk => {
                if self.work_pending && was_busy {
                    self.work_pending = false;
                    let code = if self.commit_sent {
                        self.saw_ok_committed = true;
                        VAULT_PROTECTED_RESULT_OK_COMMITTED
                    } else {
                        self.saw_ok_pre_commit = true;
                        VAULT_PROTECTED_RESULT_OK_PRE_COMMIT
                    };
                    let _ = vault_protected_work_done(self.ticket, code, self.now_ms);
                }
            }
            Ev::ResultFailed => {
                if self.work_pending && was_busy {
                    self.work_pending = false;
                    self.saw_failed = true;
                    let _ = vault_protected_work_done(
                        self.ticket,
                        VAULT_PROTECTED_RESULT_FAILED,
                        self.now_ms,
                    );
                }
            }
            Ev::ResultUncertain => {
                if self.work_pending && was_busy {
                    self.work_pending = false;
                    self.saw_uncertain = true;
                    let _ = vault_protected_work_done(
                        self.ticket,
                        VAULT_PROTECTED_RESULT_UNCERTAIN,
                        self.now_ms,
                    );
                }
            }
        }
        let snap = vault_protected_snapshot(self.ticket);
        if self.work_pending {
            assert_ne!(
                snap.flags & VAULT_PROTECTED_FLAG_RELEASE_PENDING,
                0,
                "RELEASE_PENDING cleared while work in flight: {snap:?}"
            );
            assert_ne!(snap.phase, VAULT_PROTECTED_PHASE_TERMINAL);
            assert_eq!(vault_protected_is_slot_free(), 0);
        }
    }

    fn finish_with_wake_only(&mut self, seq: &[Ev], phase: StartPhase) {
        let mut steps = 0;
        loop {
            steps += 1;
            assert!(
                steps <= 25,
                "slot did not end with WAKE only: phase={phase:?} seq={seq:?} snap={:?}",
                vault_protected_snapshot(self.ticket)
            );
            let snap = vault_protected_snapshot(self.ticket);
            if snap.action != VAULT_PROTECTED_ACTION_NONE {
                assert_eq!(snap.retry_delay_ms, 0);
                let _ = vault_protected_ack(self.ticket, snap.revision, self.now_ms);
                continue;
            }
            if snap.phase == VAULT_PROTECTED_PHASE_TERMINAL
                && snap.flags & VAULT_PROTECTED_FLAG_RELEASE_PENDING == 0
            {
                break;
            }
            let r = vault_lifecycle_event(LIFECYCLE_WAKE, self.now_ms, FOREGROUND, 0);
            if self.now_ms >= DEADLINE && self.work_pending {
                assert_ne!(
                    r.wake_ms, 1,
                    "B3a: wake spun at 1 ms: phase={phase:?} seq={seq:?}"
                );
            }
            if snap.retry_delay_ms > 0 {
                self.now_ms = self.now_ms.saturating_add(snap.retry_delay_ms);
            } else if r.wake_ms > 0 {
                self.now_ms = self.now_ms.saturating_add(r.wake_ms);
            } else {
                self.now_ms = DEADLINE;
            }
            if self.work_pending {
                self.apply(Ev::ResultFailed);
            }
        }
        let final_snap = vault_protected_snapshot(self.ticket);
        if self.saw_uncertain {
            assert_eq!(
                final_snap.outcome, VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
                "uncertain masked as clean: phase={phase:?} seq={seq:?} snap={final_snap:?}"
            );
        } else if self.saw_failed {
            assert_eq!(
                final_snap.outcome, VAULT_PROTECTED_OUTCOME_FAILED,
                "failed masked as clean: phase={phase:?} seq={seq:?} snap={final_snap:?}"
            );
        } else if self.saw_ok_committed {
            assert_eq!(final_snap.outcome, VAULT_PROTECTED_OUTCOME_COMPLETED);
        } else if self.saw_ok_pre_commit && self.saw_cancel_or_stop {
            assert_ne!(final_snap.outcome, VAULT_PROTECTED_OUTCOME_COMPLETED);
        }
        assert_eq!(vault_protected_is_slot_free(), 1);
        if !self.ticket_ended {
            self.ticket_ended = true;
            assert_eq!(vault_work_end(self.ticket), VaultNativeStatus::Ok);
        }
        // Confirm a brand-new flow can start immediately when not locked/inactive/uncertain.
        if !seq.contains(&Ev::Lock)
            && !seq.contains(&Ev::Background)
            && !seq.contains(&Ev::Inactive)
            && !self.saw_uncertain
        {
            let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, self.now_ms, FOREGROUND, 0);
            let next = vault_work_begin(VAULT_WORK_CREDENTIAL);
            assert_ne!(
                next, 0,
                "next work_begin failed: phase={phase:?} seq={seq:?}"
            );
            assert_eq!(
                vault_protected_begin(
                    next,
                    VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
                    self.now_ms,
                    FOREGROUND,
                )
                .reply,
                VAULT_PROTECTED_OUTCOME_NONE
            );
            let _ = vault_protected_cancel(next, VAULT_PROTECTED_REASON_USER, self.now_ms);
            let _ = vault_work_end(next);
        }
    }
}

#[test]
fn real_export_slot_order_table_up_to_three_events() {
    let _guard = crate::global_c_abi_test_guard();
    // Run every 1- and 2-event order plus critical 3-event orders over real exports.
    for &phase in &START_PHASES {
        for &e1 in &ALL_EVENTS {
            let mut h = RealSlotHarness::new(phase);
            h.apply(e1);
            h.finish_with_wake_only(&[e1], phase);
        }
        for &e1 in &ALL_EVENTS {
            for &e2 in &ALL_EVENTS {
                let mut h = RealSlotHarness::new(phase);
                h.apply(e1);
                h.apply(e2);
                h.finish_with_wake_only(&[e1, e2], phase);
            }
        }
        // Targeted 3-event orders covering cancel/lock/deadline/result/ack races.
        let key: [Ev; 7] = [
            Ev::Cancel,
            Ev::Lock,
            Ev::Deadline,
            Ev::Ack,
            Ev::Wake,
            Ev::ResultOk,
            Ev::ResultUncertain,
        ];
        for &e1 in &key {
            for &e2 in &key {
                for &e3 in &key {
                    let mut h = RealSlotHarness::new(phase);
                    h.apply(e1);
                    h.apply(e2);
                    h.apply(e3);
                    h.finish_with_wake_only(&[e1, e2, e3], phase);
                }
            }
        }
    }
}

fn setup_active_lifecycle() {
    crate::viewing_api::reset_for_test();
    reset_for_test();
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW, FOREGROUND, 0);
}

#[test]
fn single_slot_exclusion_and_refused_begin_changes_nothing() {
    let _guard = crate::global_c_abi_test_guard();
    setup_active_lifecycle();
    let first = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let second = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(first, 0);
    assert_ne!(second, 0);

    let begun = vault_protected_begin(
        first,
        VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
        NOW,
        FOREGROUND,
    );
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(begun.reply, VAULT_PROTECTED_OUTCOME_NONE);
    assert_ne!(begun.effects & LIFECYCLE_EFFECT_CREDENTIAL_CHANGED, 0);
    assert_eq!(vault_protected_is_slot_free(), 0);

    let before = vault_protected_snapshot(first);
    assert_eq!(before.ticket, first);
    assert_eq!(before.deadline_ms, DEADLINE);
    assert_eq!(before.retry_delay_ms, 0);

    // Refused second begin changes nothing on the existing slot.
    let refused = vault_protected_begin(
        second,
        VAULT_PROTECTED_INTENT_NETWORK_SWITCH,
        NOW + 50,
        FOREGROUND,
    );
    assert_eq!(refused.reply, VAULT_PROTECTED_OUTCOME_BUSY);
    assert_eq!(vault_protected_snapshot(first), before);
    assert_eq!(vault_protected_snapshot(second).ticket, 0);

    let _ = vault_protected_cancel(first, VAULT_PROTECTED_REASON_USER, NOW + 60);
    assert_eq!(vault_protected_is_slot_free(), 1);
    let _ = vault_work_end(first);

    // Now the second flow can start.
    let begun2 = vault_protected_begin(
        second,
        VAULT_PROTECTED_INTENT_NETWORK_SWITCH,
        NOW + 70,
        FOREGROUND,
    );
    assert_eq!(begun2.reply, VAULT_PROTECTED_OUTCOME_NONE);
    let _ = vault_protected_cancel(second, VAULT_PROTECTED_REASON_USER, NOW + 80);
    let _ = vault_work_end(second);
}

#[test]
fn non_round_sign_expiry_closes_hidden_context_in_same_critical_section() {
    let _guard = crate::global_c_abi_test_guard();
    setup_active_lifecycle();

    // Seed an active hidden context marker in ViewingOwner.
    {
        let payload = {
            let mut words = zeroize::Zeroizing::new([0u16; vault_store::native_vault::WORD_COUNT]);
            words[23] = 102;
            vault_store::native_vault::VaultDraft::restore_for_network(
                words.as_slice(),
                crate::NetworkId::Mainnet,
            )
            .unwrap()
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
        };
        let material = vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(
            payload.as_slice(),
        )
        .unwrap()
        .derive_network_material(crate::NetworkId::Mainnet);
        let identity = std::sync::Arc::new(material.into_process_viewing_identity().unwrap());
        let passphrase = vault_store::passphrase::NativePassphrase::from_utf8(
            zeroize::Zeroizing::new(b"secret".to_vec()),
        )
        .unwrap();
        let mut viewing = owner().lock().unwrap();
        viewing.active_hidden = Some(crate::viewing_api::ActiveHiddenContext {
            token: zeroize::Zeroizing::new([0x44; 32]),
            identity,
            authorization: std::sync::Arc::new(crate::viewing_api::HiddenAuthorization {
                passphrase,
            }),
            activity: None,
        });
    }

    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let begun = vault_protected_begin(
        ticket,
        VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
        NOW,
        FOREGROUND,
    );
    assert_eq!(begun.reply, VAULT_PROTECTED_OUTCOME_NONE);

    // Jump now_ms past 120s (sleep-skipping: Instant barely moved).
    let wake = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, FOREGROUND, 0);
    assert_ne!(wake.effects & LIFECYCLE_EFFECT_CREDENTIAL_CHANGED, 0);
    let snap = vault_protected_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PROTECTED_PHASE_TERMINAL);
    assert_eq!(snap.outcome, VAULT_PROTECTED_OUTCOME_EXPIRED);
    assert_ne!(snap.flags & VAULT_PROTECTED_FLAG_HIDDEN_CLOSING, 0);
    assert!(
        owner()
            .lock()
            .unwrap()
            .session_control
            .presentation_flags()
            .1,
        "hidden close must be started inside the same critical section"
    );
    let _ = vault_work_end(ticket);
}

#[test]
fn round_sign_expiry_keeps_hidden_context_open() {
    let _guard = crate::global_c_abi_test_guard();
    setup_active_lifecycle();
    {
        let payload = {
            let mut words = zeroize::Zeroizing::new([0u16; vault_store::native_vault::WORD_COUNT]);
            words[23] = 102;
            vault_store::native_vault::VaultDraft::restore_for_network(
                words.as_slice(),
                crate::NetworkId::Mainnet,
            )
            .unwrap()
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
        };
        let material = vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(
            payload.as_slice(),
        )
        .unwrap()
        .derive_network_material(crate::NetworkId::Mainnet);
        let identity = std::sync::Arc::new(material.into_process_viewing_identity().unwrap());
        let passphrase = vault_store::passphrase::NativePassphrase::from_utf8(
            zeroize::Zeroizing::new(b"secret".to_vec()),
        )
        .unwrap();
        let mut viewing = owner().lock().unwrap();
        viewing.active_hidden = Some(crate::viewing_api::ActiveHiddenContext {
            token: zeroize::Zeroizing::new([0x55; 32]),
            identity,
            authorization: std::sync::Arc::new(crate::viewing_api::HiddenAuthorization {
                passphrase,
            }),
            activity: None,
        });
    }

    let ticket = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    let begun = vault_protected_begin(ticket, VAULT_PROTECTED_INTENT_ROUND_SIGN, NOW, FOREGROUND);
    assert_eq!(begun.reply, VAULT_PROTECTED_OUTCOME_NONE);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, FOREGROUND, 0);
    let snap = vault_protected_snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_PROTECTED_OUTCOME_EXPIRED);
    assert_eq!(snap.flags & VAULT_PROTECTED_FLAG_HIDDEN_CLOSING, 0);
    assert!(
        !owner()
            .lock()
            .unwrap()
            .session_control
            .presentation_flags()
            .1,
        "ROUND_SIGN expiry must NOT close hidden context"
    );
    assert!(owner().lock().unwrap().active_hidden.is_some());
    let _ = vault_work_end(ticket);
}

#[test]
fn non_round_sign_expiry_with_no_hidden_context_is_noop() {
    let _guard = crate::global_c_abi_test_guard();
    setup_active_lifecycle();
    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_begin(ticket, VAULT_PROTECTED_INTENT_INSPECT, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, FOREGROUND, 0);
    let snap = vault_protected_snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_PROTECTED_OUTCOME_EXPIRED);
    assert_eq!(snap.flags & VAULT_PROTECTED_FLAG_HIDDEN_CLOSING, 0);
    assert!(
        !owner()
            .lock()
            .unwrap()
            .session_control
            .presentation_flags()
            .1
    );
    let _ = vault_work_end(ticket);
}

#[test]
fn release_pending_waits_with_retry_delay_and_clears_with_new_revision() {
    let _guard = crate::global_c_abi_test_guard();
    setup_active_lifecycle();
    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_begin(
            ticket,
            VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
            NOW,
            FOREGROUND
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    assert_eq!(
        vault_protected_begin_work(ticket, 0, NOW + 10).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_protected_cancel(ticket, VAULT_PROTECTED_REASON_USER, NOW + 20);
    let snap = vault_protected_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PROTECTED_PHASE_CANCELLING);
    assert_eq!(snap.action, VAULT_PROTECTED_ACTION_CANCEL);
    assert_eq!(snap.retry_delay_ms, 0);
    assert_ne!(snap.flags & VAULT_PROTECTED_FLAG_RELEASE_PENDING, 0);
    assert_eq!(vault_protected_is_slot_free(), 0);

    // Acking CANCEL while work is still in flight keeps RELEASE_PENDING and sets delay > 0.
    let acked = vault_protected_ack(ticket, snap.revision, NOW + 30);
    assert_eq!(acked.status, VaultNativeStatus::Ok);
    assert!(acked.wake_ms > 0);
    let waiting = vault_protected_snapshot(ticket);
    assert_eq!(waiting.action, VAULT_PROTECTED_ACTION_NONE);
    assert!(waiting.retry_delay_ms > 0);
    assert_ne!(waiting.flags & VAULT_PROTECTED_FLAG_RELEASE_PENDING, 0);

    // Stale ack is ignored.
    let _ = vault_protected_ack(ticket, snap.revision, NOW + 35);
    assert_ne!(
        vault_protected_snapshot(ticket).flags & VAULT_PROTECTED_FLAG_RELEASE_PENDING,
        0
    );

    // Worker finishes cleanly pre-commit -> CANCELLED, RELEASE_PENDING cleared, revision bumped.
    let done = vault_protected_work_done(ticket, VAULT_PROTECTED_RESULT_OK_PRE_COMMIT, NOW + 40);
    assert_eq!(done.reply, VAULT_PROTECTED_OUTCOME_CANCELLED);
    let terminal = vault_protected_snapshot(ticket);
    assert_eq!(terminal.phase, VAULT_PROTECTED_PHASE_TERMINAL);
    assert_eq!(terminal.outcome, VAULT_PROTECTED_OUTCOME_CANCELLED);
    assert_eq!(terminal.flags & VAULT_PROTECTED_FLAG_RELEASE_PENDING, 0);
    assert_ne!(terminal.flags & VAULT_PROTECTED_FLAG_SLOT_FREE, 0);
    assert!(terminal.revision > waiting.revision);
    assert_eq!(vault_protected_is_slot_free(), 1);
    let _ = vault_work_end(ticket);
}

#[test]
fn network_switch_waits_through_inactive_but_cancels_on_background() {
    let _guard = crate::global_c_abi_test_guard();
    setup_active_lifecycle();
    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_begin(
            ticket,
            VAULT_PROTECTED_INTENT_NETWORK_SWITCH,
            NOW,
            FOREGROUND
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_lifecycle_event(LIFECYCLE_INACTIVE, NOW + 100, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(
        vault_protected_snapshot(ticket).phase,
        VAULT_PROTECTED_PHASE_STARTING
    );
    assert_eq!(vault_protected_snapshot(ticket).deadline_ms, DEADLINE);
    let _ = vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 200, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(
        vault_protected_snapshot(ticket).phase,
        VAULT_PROTECTED_PHASE_TERMINAL
    );
    // With 0s auto-lock grace, background locks immediately (LOCKED);
    // with >0s grace, background still cancels the switch (INACTIVE).
    let outcome = vault_protected_snapshot(ticket).outcome;
    assert_eq!(outcome, VAULT_PROTECTED_OUTCOME_LOCKED);
    let _ = vault_work_end(ticket);

    // Also verify background with 30s grace cancels as INACTIVE.
    setup_active_lifecycle();
    owner().lock().unwrap().auto_lock.set_delay_seconds(30);
    let ticket2 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_begin(
            ticket2,
            VAULT_PROTECTED_INTENT_NETWORK_SWITCH,
            NOW,
            FOREGROUND
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 100, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(
        vault_protected_snapshot(ticket2).outcome,
        VAULT_PROTECTED_OUTCOME_INACTIVE
    );
    let _ = vault_work_end(ticket2);
}

#[test]
fn account_reveal_keeps_slot_on_inactive_in_authorizing_and_cancels_on_lock() {
    let _guard = crate::global_c_abi_test_guard();
    let _root = test_support::setup_real_wallet(NOW, "Reveal B1");
    let t1 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        crate::viewing_api::reveal_flow::vault_protected_reveal_begin(
            t1,
            VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
            NOW,
            FOREGROUND,
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_lifecycle_event(LIFECYCLE_INACTIVE, NOW + 100, VAULT_FACT_DEVICE_SAFE, 0);
    // B1: slot stays busy while reveal is AUTHORIZING during transient inactivity.
    assert_eq!(vault_protected_is_slot_free(), 0);
    assert_eq!(
        crate::viewing_api::reveal_flow::vault_protected_reveal_snapshot(t1).phase,
        crate::viewing_api::reveal_flow::VAULT_REVEAL_PHASE_AUTHORIZING
    );
    let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 150, FOREGROUND, 0);
    assert_eq!(
        vault_protected_snapshot(t1).outcome,
        VAULT_PROTECTED_OUTCOME_LOCKED
    );
    let _ = vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 160, FOREGROUND, 0);
    let _ = vault_work_end(t1);
}

#[test]
fn ending_ticket_of_finished_flow_does_not_raise_bit30_again() {
    let _guard = crate::global_c_abi_test_guard();
    setup_active_lifecycle();
    let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_begin(t, VAULT_PROTECTED_INTENT_INSPECT, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_protected_cancel(t, VAULT_PROTECTED_REASON_USER, NOW + 10);
    let snap = vault_protected_snapshot(t);
    let _ = vault_protected_ack(t, snap.revision, NOW + 20);
    let _ = vault_work_end(t);
    let after = vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 30, FOREGROUND, 0);
    assert_eq!(
        after.effects & LIFECYCLE_EFFECT_CREDENTIAL_CHANGED,
        0,
        "N6: work_end on finished flow must not raise bit 30 again"
    );
}

#[test]
fn every_protected_export_catches_panics() {
    let _guard = crate::global_c_abi_test_guard();
    setup_active_lifecycle();

    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_begin(1, VAULT_PROTECTED_INTENT_INSPECT, NOW, FOREGROUND).status,
        VaultNativeStatus::Internal
    );

    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_snapshot(1).outcome,
        VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN
    );

    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_begin_work(1, 0, NOW).status,
        VaultNativeStatus::Internal
    );

    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_work_done(1, VAULT_PROTECTED_RESULT_OK_PRE_COMMIT, NOW).status,
        VaultNativeStatus::Internal
    );

    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_cancel(1, VAULT_PROTECTED_REASON_USER, NOW).status,
        VaultNativeStatus::Internal
    );

    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_ack(1, 1, NOW).status,
        VaultNativeStatus::Internal
    );

    arm_export_panic_for_test();
    assert_eq!(vault_protected_is_slot_free(), 0);
}

#[test]
fn neutral_without_s6d_slot_leaves_existing_exports_unchanged() {
    let _guard = crate::global_c_abi_test_guard();
    setup_active_lifecycle();
    assert_eq!(vault_protected_is_slot_free(), 1);
    let net = crate::viewing_api::network::vault_network_state();
    assert_eq!(net.status, VaultNativeStatus::Ok);
    assert_eq!(net.network, crate::NetworkId::Mainnet as u32);
    let intent = [9u8; 32];
    let begun = unsafe {
        crate::export_api::vault_custody_export_begin(
            crate::export_api::ACCOUNT_EXPORT_KIND,
            intent.as_ptr(),
            intent.len(),
        )
    };
    assert_eq!(begun.status, VaultNativeStatus::ViewingUnavailable);
}
