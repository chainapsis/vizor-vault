use super::*;
use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
use crate::viewing_api::lifecycle::{
    LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_INACTIVE, LIFECYCLE_LOCK_NOW,
    LIFECYCLE_USER_LOCK, LIFECYCLE_WAKE, vault_lifecycle_event,
};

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
            if snap.flags & VAULT_PROTECTED_FLAG_RELEASE_PENDING != 0 {
                assert_ne!(snap.phase, VAULT_PROTECTED_PHASE_TERMINAL);
                assert_eq!(vault_protected_is_slot_free(), 0);
            } else {
                // The 300 s total limit ended lost native work: CLEANUP_UNCERTAIN,
                // RELEASE_PENDING cleared and the slot is free even though the
                // native worker never answered.
                assert_eq!(snap.phase, VAULT_PROTECTED_PHASE_TERMINAL, "{snap:?}");
                assert_eq!(snap.outcome, VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN);
                assert_ne!(snap.flags & VAULT_PROTECTED_FLAG_CLEANUP_UNCERTAIN, 0);
                assert_eq!(vault_protected_is_slot_free(), 1);
                self.work_pending = false;
                self.saw_uncertain = true;
            }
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
    crate::round_api::freeze_elapsed_time_for_test();
    reset_for_test();
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW, FOREGROUND, 0);
}

#[test]
fn backward_begin_work_expires_at_the_deadline_reported_by_presentation() {
    let _guard = crate::global_c_abi_test_guard();
    setup_active_lifecycle();
    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let begun = vault_protected_begin(
        ticket,
        VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
        NOW,
        FOREGROUND,
    );
    assert_eq!(begun.reply, VAULT_PROTECTED_OUTCOME_NONE);
    assert_eq!(vault_protected_snapshot(ticket).deadline_ms, DEADLINE);

    // A presentation step updates the shared clock without a full lifecycle wake.
    let _ = crate::vault_presentation_write_step(0, DEADLINE);
    assert_eq!(
        vault_protected_snapshot(ticket).phase,
        VAULT_PROTECTED_PHASE_STARTING
    );
    let work = vault_protected_begin_work(ticket, 0, NOW);
    assert_eq!(work.reply, VAULT_PROTECTED_OUTCOME_EXPIRED);
    let snapshot = vault_protected_snapshot(ticket);
    assert_eq!(snapshot.phase, VAULT_PROTECTED_PHASE_TERMINAL);
    assert_eq!(snapshot.outcome, VAULT_PROTECTED_OUTCOME_EXPIRED);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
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
    assert_ne!(
        begun.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PROTECTED,
        0
    );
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
            let mut words =
                zeroize::Zeroizing::new([0u16; vizor_vault_store::native_vault::WORD_COUNT]);
            words[23] = 102;
            vizor_vault_store::native_vault::VaultDraft::restore_for_network(
                words.as_slice(),
                crate::NetworkId::Mainnet,
            )
            .unwrap()
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
        };
        let material =
            vizor_vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(
                payload.as_slice(),
            )
            .unwrap()
            .derive_network_material(crate::NetworkId::Mainnet);
        let identity = std::sync::Arc::new(material.into_process_viewing_identity().unwrap());
        let passphrase = vizor_vault_store::passphrase::NativePassphrase::from_utf8(
            zeroize::Zeroizing::new(b"secret".to_vec()),
        )
        .unwrap();
        let mut viewing = owner().lock().unwrap();
        viewing.selection.active_hidden = Some(crate::viewing_api::ActiveHiddenContext {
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

    // Jump now_ms past 300s (sleep-skipping: Instant barely moved).
    let wake = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, FOREGROUND, 0);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PROTECTED,
        0
    );
    let snap = vault_protected_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PROTECTED_PHASE_TERMINAL);
    assert_eq!(snap.outcome, VAULT_PROTECTED_OUTCOME_EXPIRED);
    assert_ne!(snap.flags & VAULT_PROTECTED_FLAG_HIDDEN_CLOSING, 0);
    assert!(
        owner()
            .lock()
            .unwrap()
            .lifecycle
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
            let mut words =
                zeroize::Zeroizing::new([0u16; vizor_vault_store::native_vault::WORD_COUNT]);
            words[23] = 102;
            vizor_vault_store::native_vault::VaultDraft::restore_for_network(
                words.as_slice(),
                crate::NetworkId::Mainnet,
            )
            .unwrap()
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
        };
        let material =
            vizor_vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(
                payload.as_slice(),
            )
            .unwrap()
            .derive_network_material(crate::NetworkId::Mainnet);
        let identity = std::sync::Arc::new(material.into_process_viewing_identity().unwrap());
        let passphrase = vizor_vault_store::passphrase::NativePassphrase::from_utf8(
            zeroize::Zeroizing::new(b"secret".to_vec()),
        )
        .unwrap();
        let mut viewing = owner().lock().unwrap();
        viewing.selection.active_hidden = Some(crate::viewing_api::ActiveHiddenContext {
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
            .lifecycle
            .session_control
            .presentation_flags()
            .1,
        "ROUND_SIGN expiry must NOT close hidden context"
    );
    assert!(owner().lock().unwrap().selection.active_hidden.is_some());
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
            .lifecycle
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
    assert_eq!(snap.deadline_ms, NOW + 20 + 120_000);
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
    owner()
        .lock()
        .unwrap()
        .lifecycle
        .auto_lock
        .set_delay_seconds(30);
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
fn ending_ticket_of_finished_flow_does_not_raise_dirty_again() {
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
        after.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PROTECTED,
        0,
        "N6: work_end on finished flow must not raise the dirty bit again"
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

#[test]
fn lost_native_work_at_total_limit_ends_uncertain_locks_and_frees_slot() {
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
    assert_eq!(
        vault_protected_begin_work(ticket, 1, NOW).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    // Only WAKE at the total limit; native never delivers work_done.
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, FOREGROUND, 0);
    let snap = vault_protected_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_PROTECTED_PHASE_TERMINAL);
    assert_eq!(snap.outcome, VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.flags & VAULT_PROTECTED_FLAG_RELEASE_PENDING, 0);
    assert_ne!(snap.flags & VAULT_PROTECTED_FLAG_CLEANUP_UNCERTAIN, 0);
    assert_eq!(vault_protected_is_slot_free(), 1);
    assert!(crate::viewing_api::wallet_locked_for_test());
    // Late result cannot change the outcome.
    let late = vault_protected_work_done(ticket, VAULT_PROTECTED_RESULT_OK_COMMITTED, DEADLINE + 5);
    assert_eq!(late.reply, VAULT_PROTECTED_OUTCOME_ABSENT);
    assert_eq!(
        vault_protected_snapshot(ticket).outcome,
        VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN
    );
    let _ = vault_work_end(ticket);
}

#[test]
fn first_cancel_reason_wins_across_slot_events() {
    let _guard = crate::global_c_abi_test_guard();
    for (first, second, expected) in [
        (
            VAULT_PROTECTED_REASON_USER,
            VAULT_PROTECTED_REASON_LOCK,
            VAULT_PROTECTED_OUTCOME_CANCELLED,
        ),
        (
            VAULT_PROTECTED_REASON_LOCK,
            VAULT_PROTECTED_REASON_USER,
            VAULT_PROTECTED_OUTCOME_LOCKED,
        ),
        (
            VAULT_PROTECTED_REASON_BACKGROUND,
            VAULT_PROTECTED_REASON_USER,
            VAULT_PROTECTED_OUTCOME_INACTIVE,
        ),
    ] {
        setup_active_lifecycle();
        owner()
            .lock()
            .unwrap()
            .lifecycle
            .auto_lock
            .set_delay_seconds(30);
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
            vault_protected_begin_work(ticket, 0, NOW + 1).reply,
            VAULT_PROTECTED_OUTCOME_NONE
        );
        if first == VAULT_PROTECTED_REASON_LOCK {
            let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 2, FOREGROUND, 0);
        } else if first == VAULT_PROTECTED_REASON_BACKGROUND {
            let _ = vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 2, VAULT_FACT_DEVICE_SAFE, 0);
        } else {
            let _ = vault_protected_cancel(ticket, first, NOW + 2);
        }
        if second == VAULT_PROTECTED_REASON_LOCK {
            let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 3, FOREGROUND, 0);
        } else {
            let _ = vault_protected_cancel(ticket, second, NOW + 3);
        }
        let done = vault_protected_work_done(ticket, VAULT_PROTECTED_RESULT_OK_PRE_COMMIT, NOW + 4);
        assert_eq!(done.reply, expected);
        assert_eq!(vault_protected_snapshot(ticket).outcome, expected);
        let _ = vault_work_end(ticket);
    }
}

#[derive(Clone, Copy, Debug)]
enum SharedOwner {
    Credential,
    Settings,
    Rename,
    PassphraseAccount,
    Addition,
    Setup,
}

fn session_bytes_via_wallet() -> [u8; 8] {
    let reply = test_support::wallet_call(15, [&[]; 8]);
    assert_eq!(reply.code, crate::wallet_api::OK);
    let bytes: [u8; 8] = reply.extra.as_slice().try_into().expect("8-byte session");
    bytes
}

#[allow(clippy::too_many_arguments)]
fn begin_credential_for_pair(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let clock = test_support::clock_bytes(now_ms);
    // SAFETY: All pointers are null with zero lengths except the fixed 24-byte clock.
    unsafe {
        crate::vault_credential_begin(
            ticket,
            crate::viewing_api::operation::VAULT_CREDENTIAL_KIND_UNLOCK,
            crate::viewing_api::operation::VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            crate::viewing_api::operation::VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            now_ms,
            FOREGROUND,
            0,
            clock.as_ptr(),
            clock.len(),
        )
    }
}

fn begin_owner_for_pair(owner_kind: SharedOwner, now_ms: u64) -> u64 {
    let facts = FOREGROUND | crate::viewing_api::admission::VAULT_FACT_UNCOVERED;
    match owner_kind {
        SharedOwner::Credential => {
            let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
            assert_eq!(begin_credential_for_pair(ticket, now_ms).reply, 0);
            ticket
        }
        SharedOwner::Settings => {
            let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
            let session = session_bytes_via_wallet();
            let clock = test_support::clock_bytes(now_ms);
            // SAFETY: Fixed stack arrays live across the synchronous call.
            let result = unsafe {
                crate::vault_settings_begin(
                    ticket,
                    crate::wallet_api::biometric_settings::VAULT_SETTINGS_OPERATION_POLICY,
                    crate::wallet_api::biometric_settings::VAULT_SETTINGS_POLICY_CREDENTIAL,
                    session.as_ptr(),
                    session.len(),
                    now_ms,
                    FOREGROUND,
                    clock.as_ptr(),
                    clock.len(),
                )
            };
            assert_eq!(result.reply, 0);
            ticket
        }
        SharedOwner::Rename => {
            let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
            let session = session_bytes_via_wallet();
            let clock = test_support::clock_bytes(now_ms);
            // SAFETY: Fixed stack arrays live across the synchronous call.
            let result = unsafe {
                crate::vault_presentation_write_begin(
                    ticket,
                    session.as_ptr(),
                    session.len(),
                    b"Rename".as_ptr(),
                    6,
                    1,
                    now_ms,
                    FOREGROUND,
                    clock.as_ptr(),
                    clock.len(),
                )
            };
            assert_eq!(result.reply, 0);
            ticket
        }
        SharedOwner::PassphraseAccount => {
            let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
            assert_eq!(
                crate::vault_passphrase_account_begin(ticket, now_ms, facts).reply,
                0
            );
            ticket
        }
        SharedOwner::Addition => {
            let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
            assert_eq!(
                crate::vault_addition_begin(ticket, 0, now_ms, facts).reply,
                0
            );
            ticket
        }
        SharedOwner::Setup => {
            let ticket = vault_work_begin(crate::viewing_api::private_work::VAULT_WORK_SETUP);
            // With a non-empty selected store setup is itself refused; the
            // table still checks that no setup and protected slot can overlap.
            let result = crate::vault_setup_begin(
                ticket,
                crate::viewing_api::setup_flow::VAULT_SETUP_MODE_CREATE,
                now_ms,
                FOREGROUND,
            );
            assert_ne!(result.reply, 0);
            ticket
        }
    }
}

#[test]
fn all_pairs_slot_and_every_shared_owner_refuse_each_other() {
    let _guard = crate::global_c_abi_test_guard();
    for owner_kind in [
        SharedOwner::Credential,
        SharedOwner::Settings,
        SharedOwner::Rename,
        SharedOwner::PassphraseAccount,
        SharedOwner::Addition,
        SharedOwner::Setup,
    ] {
        let _root = test_support::setup_real_wallet(NOW, "Pairs");
        let _owner_ticket = begin_owner_for_pair(owner_kind, NOW + 10);
        let candidate = vault_work_begin(VAULT_WORK_CREDENTIAL);
        assert_ne!(candidate, 0);
        let refused = vault_protected_begin(
            candidate,
            VAULT_PROTECTED_INTENT_INSPECT,
            NOW + 20,
            FOREGROUND,
        );
        assert_eq!(
            refused.reply, VAULT_PROTECTED_OUTCOME_BUSY,
            "slot begin must refuse while {owner_kind:?} is active"
        );
        assert_eq!(vault_protected_is_slot_free(), 1);
    }
    for owner_kind in [
        SharedOwner::Credential,
        SharedOwner::Settings,
        SharedOwner::Rename,
        SharedOwner::PassphraseAccount,
        SharedOwner::Addition,
        SharedOwner::Setup,
    ] {
        let _root = test_support::setup_real_wallet(NOW, "Pairs");
        let facts = FOREGROUND | crate::viewing_api::admission::VAULT_FACT_UNCOVERED;
        let slot_ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
        assert_eq!(
            vault_protected_begin(
                slot_ticket,
                VAULT_PROTECTED_INTENT_INSPECT,
                NOW + 10,
                FOREGROUND
            )
            .reply,
            VAULT_PROTECTED_OUTCOME_NONE
        );
        let now = NOW + 20;
        let reply = match owner_kind {
            SharedOwner::Credential => {
                let other = vault_work_begin(VAULT_WORK_CREDENTIAL);
                begin_credential_for_pair(other, now).reply
            }
            SharedOwner::Settings => {
                let other = vault_work_begin(VAULT_WORK_CREDENTIAL);
                let session = session_bytes_via_wallet();
                let clock = test_support::clock_bytes(now);
                // SAFETY: Fixed stack arrays live across the synchronous call.
                unsafe {
                    crate::vault_settings_begin(
                        other,
                        crate::wallet_api::biometric_settings::VAULT_SETTINGS_OPERATION_POLICY,
                        crate::wallet_api::biometric_settings::VAULT_SETTINGS_POLICY_CREDENTIAL,
                        session.as_ptr(),
                        session.len(),
                        now,
                        FOREGROUND,
                        clock.as_ptr(),
                        clock.len(),
                    )
                }
                .reply
            }
            SharedOwner::Rename => {
                let other = vault_work_begin(VAULT_WORK_CREDENTIAL);
                let session = session_bytes_via_wallet();
                let clock = test_support::clock_bytes(now);
                // SAFETY: Fixed stack arrays live across the synchronous call.
                unsafe {
                    crate::vault_presentation_write_begin(
                        other,
                        session.as_ptr(),
                        session.len(),
                        b"Rename".as_ptr(),
                        6,
                        1,
                        now,
                        FOREGROUND,
                        clock.as_ptr(),
                        clock.len(),
                    )
                }
                .reply
            }
            SharedOwner::PassphraseAccount => {
                let other = vault_work_begin(VAULT_WORK_CREDENTIAL);
                crate::vault_passphrase_account_begin(other, now, facts).reply
            }
            SharedOwner::Addition => {
                let other = vault_work_begin(VAULT_WORK_CREDENTIAL);
                crate::vault_addition_begin(other, 0, now, facts).reply
            }
            SharedOwner::Setup => {
                let other = vault_work_begin(crate::viewing_api::private_work::VAULT_WORK_SETUP);
                crate::vault_setup_begin(
                    other,
                    crate::viewing_api::setup_flow::VAULT_SETUP_MODE_CREATE,
                    now,
                    FOREGROUND,
                )
                .reply
            }
        };
        let expected_busy = match owner_kind {
            SharedOwner::Credential => crate::viewing_api::operation::VAULT_CREDENTIAL_OUTCOME_BUSY,
            SharedOwner::Settings => {
                crate::wallet_api::biometric_settings::VAULT_SETTINGS_OUTCOME_BUSY
            }
            SharedOwner::Rename => {
                crate::wallet_api::presentation::VAULT_PRESENTATION_WRITE_OUTCOME_BUSY
            }
            SharedOwner::PassphraseAccount => {
                crate::viewing_api::passphrase_account::VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY
            }
            SharedOwner::Addition => crate::viewing_api::addition_flow::VAULT_ADDITION_OUTCOME_BUSY,
            SharedOwner::Setup => crate::viewing_api::setup_flow::VAULT_SETUP_OUTCOME_BUSY,
        };
        assert_eq!(
            reply, expected_busy,
            "{owner_kind:?} begin must refuse while the slot is busy"
        );
    }
}

#[test]
fn credential_for_the_active_slot_ticket_is_still_allowed() {
    let _guard = crate::global_c_abi_test_guard();
    let _root = test_support::setup_real_wallet(NOW, "PairCred");
    let slot_ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_begin(
            slot_ticket,
            VAULT_PROTECTED_INTENT_INSPECT,
            NOW + 10,
            FOREGROUND
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let allowed = begin_credential_for_pair(slot_ticket, NOW + 20);
    assert_eq!(
        allowed.reply,
        crate::viewing_api::operation::VAULT_CREDENTIAL_OUTCOME_NONE,
        "credential belonging to the active slot ticket must not be refused as BUSY"
    );
    let _ = crate::vault_credential_cancel(
        slot_ticket,
        crate::viewing_api::operation::VAULT_CREDENTIAL_REASON_USER,
        NOW + 30,
    );
    let _ = vault_protected_cancel(slot_ticket, VAULT_PROTECTED_REASON_USER, NOW + 30);
    let _ = vault_work_end(slot_ticket);
}
