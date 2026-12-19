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
    TicketEnd,
    Wake,
    Deadline,
    ResultOk,
    ResultFailed,
    ResultUncertain,
    ResultPanic,
}

const ALL_EVENTS: [Ev; 11] = [
    Ev::Cancel,
    Ev::SecondCancel,
    Ev::Lock,
    Ev::Background,
    Ev::TicketEnd,
    Ev::Wake,
    Ev::Deadline,
    Ev::ResultOk,
    Ev::ResultFailed,
    Ev::ResultUncertain,
    Ev::ResultPanic,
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

/// In-memory model state mirroring the single-slot invariant for exhaustive
/// sequence verification without spawning threads or mutating process globals.
struct OrderHarness {
    slot: ProtectedSlot,
    ticket: u64,
    now_ms: u64,
    work_pending: bool,
    commit_sent: bool,
    saw_cancel_or_stop: bool,
    saw_panic_or_uncertain: bool,
    saw_failed: bool,
    saw_ok_committed: bool,
    saw_ok_pre_commit: bool,
    former_network_selected: bool,
    account_shown: bool,
}

impl OrderHarness {
    fn new(phase: StartPhase, intent: u32) -> Self {
        let mut entry = SlotEntry::new(10, intent, NOW);
        let mut work_pending = false;
        let mut commit_sent = false;
        let mut saw_cancel_or_stop = false;
        match phase {
            StartPhase::Starting => {}
            StartPhase::RunningPreCommit => {
                entry.phase = Phase::Running;
                entry.work_in_flight = true;
                entry.release_in_flight = true;
                entry.action = VAULT_PROTECTED_ACTION_NONE;
                work_pending = true;
            }
            StartPhase::RunningCommitSent => {
                entry.phase = Phase::Running;
                entry.work_in_flight = true;
                entry.release_in_flight = true;
                entry.commit_sent = true;
                entry.action = VAULT_PROTECTED_ACTION_NONE;
                work_pending = true;
                commit_sent = true;
            }
            StartPhase::CancellingWithWork => {
                entry.phase = Phase::Running;
                entry.work_in_flight = true;
                entry.release_in_flight = true;
                entry.record_cancel(CancelReason::User, NOW);
                work_pending = true;
                saw_cancel_or_stop = true;
            }
        }
        Self {
            slot: ProtectedSlot { entry: Some(entry) },
            ticket: 10,
            now_ms: NOW,
            work_pending,
            commit_sent,
            saw_cancel_or_stop,
            saw_panic_or_uncertain: false,
            saw_failed: false,
            saw_ok_committed: false,
            saw_ok_pre_commit: false,
            former_network_selected: true,
            account_shown: false,
        }
    }

    fn apply(&mut self, ev: Ev) {
        let Some(entry) = self.slot.entry.as_mut() else {
            return;
        };
        let was_busy = entry.slot_busy();
        match ev {
            Ev::Cancel | Ev::SecondCancel => {
                if was_busy {
                    self.saw_cancel_or_stop = true;
                }
                entry.record_cancel(CancelReason::User, self.now_ms);
            }
            Ev::Lock => {
                if was_busy {
                    self.saw_cancel_or_stop = true;
                }
                entry.record_cancel(CancelReason::Lock, self.now_ms);
            }
            Ev::Background => {
                if was_busy {
                    self.saw_cancel_or_stop = true;
                }
                entry.record_cancel(CancelReason::Background, self.now_ms);
            }
            Ev::TicketEnd => {
                if was_busy {
                    self.saw_cancel_or_stop = true;
                }
                self.slot.work_ended(self.ticket);
            }
            Ev::Wake => {
                if entry.release_pending()
                    && entry.action == VAULT_PROTECTED_ACTION_NONE
                    && entry.retry_at_ms != 0
                    && self.now_ms >= entry.retry_at_ms
                {
                    entry.schedule_retry(self.now_ms);
                }
                if self.now_ms >= entry.deadline_ms && entry.slot_busy() {
                    self.saw_cancel_or_stop = true;
                    entry.expiry_handled = true;
                    entry.record_cancel(CancelReason::Expired, self.now_ms);
                }
            }
            Ev::Deadline => {
                self.now_ms = DEADLINE;
                entry.last_now_ms = self.now_ms;
                if entry.slot_busy() {
                    self.saw_cancel_or_stop = true;
                    entry.expiry_handled = true;
                    entry.record_cancel(CancelReason::Expired, self.now_ms);
                }
            }
            Ev::ResultOk => {
                if self.work_pending && entry.slot_busy() {
                    self.work_pending = false;
                    let kind = if self.commit_sent {
                        self.saw_ok_committed = true;
                        WorkOutcome::OkCommitted
                    } else {
                        self.saw_ok_pre_commit = true;
                        WorkOutcome::OkPreCommit
                    };
                    entry.apply_work_result(kind, self.now_ms);
                }
            }
            Ev::ResultFailed => {
                if self.work_pending && entry.slot_busy() {
                    self.work_pending = false;
                    self.saw_failed = true;
                    entry.apply_work_result(WorkOutcome::Failed, self.now_ms);
                }
            }
            Ev::ResultUncertain => {
                if self.work_pending && entry.slot_busy() {
                    self.work_pending = false;
                    self.saw_panic_or_uncertain = true;
                    entry.apply_work_result(WorkOutcome::Uncertain, self.now_ms);
                }
            }
            Ev::ResultPanic => {
                if self.work_pending && entry.slot_busy() {
                    self.work_pending = false;
                    self.saw_panic_or_uncertain = true;
                    entry.apply_work_result(WorkOutcome::Panic, self.now_ms);
                }
            }
        }
        self.update_side_effects();
        self.check_step_invariants();
    }

    fn update_side_effects(&mut self) {
        if self.slot.completed_for(self.ticket) {
            self.former_network_selected = false;
            self.account_shown = true;
        }
    }

    fn check_step_invariants(&self) {
        let snap = self.slot.snapshot(self.ticket);
        // While work is pending, RELEASE_PENDING must stay set and slot is busy.
        if self.work_pending {
            assert_ne!(
                snap.flags & VAULT_PROTECTED_FLAG_RELEASE_PENDING,
                0,
                "RELEASE_PENDING cleared while work still in flight: {snap:?}"
            );
            assert_ne!(
                snap.phase, VAULT_PROTECTED_PHASE_TERMINAL,
                "premature TERMINAL while work in flight: {snap:?}"
            );
            assert_eq!(
                snap.flags & VAULT_PROTECTED_FLAG_SLOT_FREE,
                0,
                "SLOT_FREE set while work in flight: {snap:?}"
            );
        }
        // Former network stays selected and no account shown unless COMPLETED.
        if snap.outcome != VAULT_PROTECTED_OUTCOME_COMPLETED {
            assert!(
                self.former_network_selected,
                "network switched without COMPLETED: {snap:?}"
            );
            assert!(
                !self.account_shown,
                "account shown without COMPLETED: {snap:?}"
            );
        }
    }

    fn finish_with_wake_only(&mut self, seq: &[Ev], phase: StartPhase) {
        // Drive the flow to completion using only WAKE (and acking actions,
        // delivering any still-held worker result when the worker finishes).
        let mut steps = 0;
        loop {
            steps += 1;
            assert!(
                steps <= 20,
                "flow did not end with WAKE only: phase={phase:?} seq={seq:?} snap={:?}",
                self.slot.snapshot(self.ticket)
            );
            let snap = self.slot.snapshot(self.ticket);
            if snap.action != VAULT_PROTECTED_ACTION_NONE {
                assert_eq!(
                    snap.retry_delay_ms, 0,
                    "action must be immediate (delay 0): phase={phase:?} seq={seq:?} snap={snap:?}"
                );
                if let Some(entry) = self.slot.entry.as_mut() {
                    entry.unacked = false;
                    entry.action = VAULT_PROTECTED_ACTION_NONE;
                    if entry.release_pending() && entry.retry_at_ms == 0 {
                        entry.schedule_retry(self.now_ms);
                    }
                }
                continue;
            }
            if snap.phase == VAULT_PROTECTED_PHASE_TERMINAL
                && snap.flags & VAULT_PROTECTED_FLAG_RELEASE_PENDING == 0
            {
                break;
            }
            if snap.retry_delay_ms > 0 {
                self.now_ms = self.now_ms.saturating_add(snap.retry_delay_ms);
            } else if let Some(wake) = self.slot.wake(self.now_ms) {
                self.now_ms = self.now_ms.saturating_add(wake);
            }
            if self.work_pending {
                // Deliver the delayed worker completion on a wake tick.
                self.apply(Ev::ResultFailed);
            } else {
                self.apply(Ev::Wake);
            }
        }
        let final_snap = self.slot.snapshot(self.ticket);
        // Outcome must never be cleaner than the truth.
        if self.saw_panic_or_uncertain {
            assert_eq!(
                final_snap.outcome, VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
                "panic/uncertain masked as clean: phase={phase:?} seq={seq:?} snap={final_snap:?}"
            );
            assert_ne!(final_snap.flags & VAULT_PROTECTED_FLAG_CLEANUP_UNCERTAIN, 0);
        } else if self.saw_failed {
            assert_eq!(
                final_snap.outcome, VAULT_PROTECTED_OUTCOME_FAILED,
                "failed masked as clean: phase={phase:?} seq={seq:?} snap={final_snap:?}"
            );
        } else if self.saw_ok_committed {
            assert_eq!(
                final_snap.outcome, VAULT_PROTECTED_OUTCOME_COMPLETED,
                "committed result masked as cancel: phase={phase:?} seq={seq:?} snap={final_snap:?}"
            );
        } else if self.saw_ok_pre_commit && self.saw_cancel_or_stop {
            assert_ne!(
                final_snap.outcome, VAULT_PROTECTED_OUTCOME_COMPLETED,
                "pre-commit Ok published after cancel: phase={phase:?} seq={seq:?} snap={final_snap:?}"
            );
            assert!(self.former_network_selected);
            assert!(!self.account_shown);
        } else if !self.saw_cancel_or_stop && !self.saw_ok_pre_commit {
            // Ended via deadline WAKE only.
            assert_eq!(
                final_snap.outcome, VAULT_PROTECTED_OUTCOME_EXPIRED,
                "deadline WAKE did not expire: phase={phase:?} seq={seq:?} snap={final_snap:?}"
            );
        }
        // Slot is free and a new flow can start immediately.
        assert!(!self.slot.slot_busy());
        assert_ne!(final_snap.flags & VAULT_PROTECTED_FLAG_SLOT_FREE, 0);
        self.slot.entry = Some(SlotEntry::new(
            self.ticket + 1,
            VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
            self.now_ms,
        ));
        assert!(self.slot.slot_busy());
        assert_eq!(self.slot.active_ticket(), Some(self.ticket + 1));
    }
}

fn run_sequences_of_len(phase: StartPhase, len: usize, buf: &mut Vec<Ev>) {
    if buf.len() == len {
        let mut h = OrderHarness::new(phase, VAULT_PROTECTED_INTENT_NETWORK_SWITCH);
        for &ev in buf.iter() {
            h.apply(ev);
        }
        h.finish_with_wake_only(buf, phase);
        return;
    }
    for &ev in &ALL_EVENTS {
        buf.push(ev);
        run_sequences_of_len(phase, len, buf);
        buf.pop();
    }
}

#[test]
fn exhaustive_event_order_table_up_to_four_events() {
    let mut buf = Vec::with_capacity(4);
    for &phase in &START_PHASES {
        for len in 1..=4 {
            run_sequences_of_len(phase, len, &mut buf);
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
fn account_reveal_cancels_on_transient_inactive_and_lock() {
    let _guard = crate::global_c_abi_test_guard();
    setup_active_lifecycle();
    let t1 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_begin(t1, VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_lifecycle_event(LIFECYCLE_INACTIVE, NOW + 100, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(
        vault_protected_snapshot(t1).outcome,
        VAULT_PROTECTED_OUTCOME_INACTIVE
    );
    let _ = vault_work_end(t1);

    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW + 200, FOREGROUND, 0);
    let t2 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_begin(
            t2,
            VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
            NOW + 200,
            FOREGROUND
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 250, FOREGROUND, 0);
    assert_eq!(
        vault_protected_snapshot(t2).outcome,
        VAULT_PROTECTED_OUTCOME_LOCKED
    );
    let _ = vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 260, FOREGROUND, 0);
    let _ = vault_work_end(t2);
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
