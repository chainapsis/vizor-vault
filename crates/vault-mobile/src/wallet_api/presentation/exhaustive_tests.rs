//! Every ordered sequence of 1..=4 distinct events from the 12-kind alphabet
//! below is run from every presentation write phase that can hold a token.
//!
//! Named orders that failed before the shared release state:
//! - B1: `TicketEnd → ReleaseOK` from Commit/Ack (ended flow cleared the flag
//!   with the same CANCELLED outcome and raised no revision/effect/wake).
//! - B2a: `Cancel → TicketEnd → ReleaseOK` and the failed-commit / failed-ACK
//!   worker orders (the ended flow forgot to clear the release flag and lost
//!   the worker's answer; covered by
//!   `rename_ended_before_worker_returns_settles_cancel_failed_commit_and_failed_ack`).
use super::*;
use crate::viewing_api::auto_lock::AutoLockEvent;
use crate::wallet_api::release::ReleaseTruth;
use crate::wallet_api::release::control::{self, Attempt, Deferred};
use std::sync::Arc;
use zeroize::Zeroizing;

const TICKET: u64 = 79;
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
    Commit,
    Ack,
}
const START_PHASES: [StartPhase; 2] = [StartPhase::Commit, StartPhase::Ack];

fn install(phase: StartPhase, now: u64) {
    let mut flow = PresentationFlow::new(
        TICKET,
        WalletSettingsBinding {
            identity: [4u8; 17],
            epoch: 1,
        },
        [0u8; 8],
        b"Name",
        1,
        [1u8; 16],
        now,
    );
    flow.phase = match phase {
        StartPhase::Commit => Phase::Commit,
        StartPhase::Ack => Phase::Ack,
    };
    flow.action = VAULT_PRESENTATION_WRITE_ACTION_STEP;
    flow.revision = 1;
    flow.unacked = true;
    flow.generation = 1;
    flow.deadline_ms = now + PRESENTATION_TIMEOUT_MS;
    flow.commit_sent = true;
    flow.commit_changed = false;
    flow.step_in_flight = false;
    flow.release
        .set_token(Some(Arc::new(Zeroizing::new(vec![0x5c; 32]))));
    let mut owner = crate::viewing_api::healthy_lock().unwrap();
    owner.settings.presentation_write.flow = Some(flow);
}

fn guarded_cancel(reason: u32, now: u64) -> VaultLifecycleResult {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        cancel_inner(TICKET, reason, now)
    })) {
        Ok(result) => result,
        Err(_) => {
            lock_after_panic();
            abort_active_on_panic();
            refused(
                VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
                VaultNativeStatus::Internal,
            )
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
            .settings
            .presentation_write
            .current(TICKET)
            .expect("installed flow");
        let snap = flow.snapshot();
        if snap.flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING != 0 {
            assert!(snap.retry_delay_ms > 0);
            assert_eq!(flow.next_wake(self.now), Some(snap.retry_delay_ms));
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
            .settings
            .presentation_write
            .observe(AutoLockEvent::Wake, self.now, false);
        let _ = owner.settings.presentation_write.follow(self.now);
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
                    Attempt::Unchanged | Attempt::Pending => ReleaseTruth::Clean,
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
                let _ = guarded_cancel(reason, self.now);
                self.check_pending_invariant();
                return;
            }
        }
        let now = self.now;
        let mut deferred = control::spawn_call(move || guarded_cancel(reason, now));
        if deferred.try_finish().is_some() {
        } else {
            self.pending = Some(deferred);
        }
        self.check_pending_invariant();
    }

    fn apply_event(&mut self, event: u8) {
        match event {
            EV_CANCEL | EV_SECOND_CANCEL => {
                self.dispatch_cancel(VAULT_PRESENTATION_WRITE_REASON_USER)
            }
            EV_LOCK => {
                let mut owner = crate::viewing_api::healthy_lock().unwrap();
                owner
                    .settings
                    .presentation_write
                    .observe(AutoLockEvent::LockNow, self.now, true);
            }
            EV_BACKGROUND => {
                let mut owner = crate::viewing_api::healthy_lock().unwrap();
                owner.settings.presentation_write.observe(
                    AutoLockEvent::Background,
                    self.now,
                    false,
                );
            }
            EV_TICKET_END => {
                let ended = {
                    let mut owner = crate::viewing_api::healthy_lock().unwrap();
                    owner.settings.presentation_write.ticket_ended(TICKET, true)
                };
                release_ended_token(ended);
            }
            EV_WAKE => {
                let mut owner = crate::viewing_api::healthy_lock().unwrap();
                owner
                    .settings
                    .presentation_write
                    .observe(AutoLockEvent::Wake, self.now, false);
                let _ = owner.settings.presentation_write.follow(self.now);
            }
            EV_DEADLINE => {
                let deadline = {
                    let owner = crate::viewing_api::healthy_lock().unwrap();
                    owner
                        .settings
                        .presentation_write
                        .current(TICKET)
                        .map_or(self.now, |flow| flow.deadline_ms)
                };
                self.now = self.now.max(deadline);
                let mut owner = crate::viewing_api::healthy_lock().unwrap();
                owner
                    .settings
                    .presentation_write
                    .observe(AutoLockEvent::Wake, self.now, false);
                let _ = owner.settings.presentation_write.follow(self.now);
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
            assert!(iterations < 128, "drive did not settle");
            let state = {
                let owner = crate::viewing_api::healthy_lock().unwrap();
                let flow = owner
                    .settings
                    .presentation_write
                    .current(TICKET)
                    .expect("installed flow");
                let snap = flow.snapshot();
                (
                    !flow.active(),
                    snap.flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING != 0,
                    snap.retry_delay_ms,
                    snap.action,
                    flow.deadline_ms,
                )
            };
            if state.1 {
                self.now = self.now.saturating_add(state.2.max(1));
                self.complete_pending();
                let mut owner = crate::viewing_api::healthy_lock().unwrap();
                owner
                    .settings
                    .presentation_write
                    .observe(AutoLockEvent::Wake, self.now, false);
                let _ = owner.settings.presentation_write.follow(self.now);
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
            if state.3 == VAULT_PRESENTATION_WRITE_ACTION_CANCEL {
                self.dispatch_cancel(VAULT_PRESENTATION_WRITE_REASON_USER);
                continue;
            }
            if self.now < state.4 {
                self.now = state.4;
                self.wake();
                continue;
            }
            self.wake();
        }
    }

    fn finish_checks(&mut self) {
        if let Some(deferred) = self.pending.as_mut() {
            let _ = deferred.try_finish();
        }
        assert!(self.pending.is_none());
        assert!(!control::job_pending());
        let owner = crate::viewing_api::healthy_lock().unwrap();
        let flow = owner
            .settings
            .presentation_write
            .current(TICKET)
            .expect("installed flow");
        assert!(!flow.active());
        assert_ne!(flow.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
        assert!(!flow.release.running());
        assert_eq!(
            flow.snapshot().flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING,
            0
        );
        assert!(flow.release.token().is_none());
        if self.truth == ReleaseTruth::Uncertain {
            assert_eq!(
                flow.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
                "outcome must not be cleaner than uncertain truth"
            );
        } else {
            assert_ne!(
                flow.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
                "clean truth must not report cleanup uncertainty"
            );
        }
        assert_eq!(flow.release.attempts(), 0);
        assert_eq!(flow.release.truth(), self.truth);
        if flow.release.worker_result().is_some() {
            assert_eq!(flow.release.worker_result(), Some(self.truth));
        }
        assert!(flow.unacked, "release end must raise revision/effect");
        drop(owner);
        let mut owner = crate::viewing_api::healthy_lock().unwrap();
        assert!(owner.settings.presentation_write.follow(self.now));
        assert!(!owner.settings.presentation_write.active());
        owner.settings.presentation_write.flow = None;
    }
}

#[test]
fn presentation_every_release_order_up_to_four_events_from_each_token_phase() {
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
    assert_eq!(orders, 13_344);
    assert_eq!(scenarios, orders * START_PHASES.len());
}
