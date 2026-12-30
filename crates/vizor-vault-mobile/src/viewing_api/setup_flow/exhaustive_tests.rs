//! Every ordered sequence of 1..=4 distinct events from the 12-kind alphabet
//! below is run from the pending and running setup addition decision states.
//!
//! Named order that failed before the shared release state:
//! - B4: `Cancel → TicketEnd → Wake → ReleaseOK` (the running decision was
//!   late/unknown to setup_begin_refusal; the result only bumped a RETIRE
//!   action and had no short wake; covered with the real gate-held begin by
//!   `addition_decision_running_refuses_begin_busy_without_changing_permission_until_wake`).
use super::*;
use crate::wallet_api::release::ReleaseTruth;
use crate::wallet_api::release::control::{self, Attempt};

const TICKET: u64 = 80;
const OTHER: u64 = 81;
const START: u64 = 1_000;
const ATTEMPT: [u8; 8] = [9u8; 8];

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
    PendingDecision,
    RunningDecision,
}
const START_PHASES: [StartPhase; 2] = [StartPhase::PendingDecision, StartPhase::RunningDecision];

fn install(phase: StartPhase, now: u64) {
    let mut flow = SetupFlow::new(
        TICKET,
        VAULT_SETUP_MODE_CREATE,
        now,
        1,
        EntryKind::Addition(ATTEMPT),
    );
    flow.phase = Phase::Cancelled;
    flow.outcome = VAULT_SETUP_OUTCOME_CANCELLED;
    flow.action = VAULT_SETUP_ACTION_RETIRE;
    flow.revision = 1;
    flow.unacked = true;
    flow.addition_pending = Some((ATTEMPT, true, false));
    flow.now_ms = now;
    {
        let mut owner = crate::viewing_api::healthy_lock().unwrap();
        owner.flows.setup.flow = Some(flow);
        owner.flows.setup.addition = ReleaseState::new();
        owner.flows.setup.addition_ticket = None;
    }
    if matches!(phase, StartPhase::RunningDecision) {
        finalize_deferred(now);
        assert!(
            control::job_pending(),
            "running decision has a controlled job"
        );
    }
}

struct Sim {
    now: u64,
    truth: ReleaseTruth,
    result_applied: bool,
    effect_observed: bool,
}

impl Sim {
    fn apply_result(
        &mut self,
        decision: crate::wallet_api::WalletSetupAddition,
        truth: ReleaseTruth,
    ) {
        apply_addition_result(TICKET, self.now, decision);
        self.result_applied = true;
        self.truth = self.truth.strongest(truth);
        let owner = crate::viewing_api::healthy_lock().unwrap();
        if let Some(flow) = owner
            .flows
            .setup
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == TICKET)
        {
            assert!(
                flow.pending_effect(),
                "applying the addition result must raise an effect right away"
            );
            self.effect_observed = true;
        }
    }

    fn check_invariants(&self) {
        let running = {
            let owner = crate::viewing_api::healthy_lock().unwrap();
            let running = owner.flows.setup.addition.running();
            if running {
                let wait = owner.flows.setup.addition.pending_wait_ms(self.now);
                assert!(wait > 0);
                assert_eq!(owner.flows.setup.wake(self.now), Some(wait));
                assert_eq!(
                    setup_begin_refusal(&owner, OTHER, VAULT_FACT_FOREGROUND),
                    Some(VAULT_SETUP_OUTCOME_BUSY),
                    "begin must answer BUSY before touching the wallet while the decision runs"
                );
            }
            running
        };
        if running {
            let wait = {
                let owner = crate::viewing_api::healthy_lock().unwrap();
                owner.flows.setup.addition.pending_wait_ms(self.now)
            };
            assert_eq!(setup_snapshot_inner(TICKET).retry_delay_ms, wait);
        }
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
        if !control::job_pending() {
            return;
        }
        match attempt {
            Attempt::Pending => {}
            Attempt::Unchanged => {
                control::discard_job();
                self.apply_result(
                    crate::wallet_api::WalletSetupAddition::Renewed,
                    ReleaseTruth::Clean,
                );
            }
            Attempt::Uncertain => {
                control::discard_job();
                self.apply_result(
                    crate::wallet_api::WalletSetupAddition::Locked,
                    ReleaseTruth::Uncertain,
                );
            }
            Attempt::Panic | Attempt::StartFailure => {
                control::fail_job();
                self.result_applied = true;
                self.effect_observed = true;
                self.truth = self.truth.strongest(ReleaseTruth::Uncertain);
            }
        }
    }

    fn apply_event(&mut self, event: u8) {
        match event {
            EV_CANCEL | EV_SECOND_CANCEL | EV_WAKE => finalize_deferred(self.now),
            EV_LOCK => {
                let mut owner = crate::viewing_api::healthy_lock().unwrap();
                let ViewingOwner {
                    flows: crate::viewing_api::FlowOwners { setup, words, .. },
                    ..
                } = &mut *owner;
                setup.observe(words, AutoLockEvent::LockNow, self.now, true);
            }
            EV_BACKGROUND => {
                let mut owner = crate::viewing_api::healthy_lock().unwrap();
                let ViewingOwner {
                    flows: crate::viewing_api::FlowOwners { setup, words, .. },
                    ..
                } = &mut *owner;
                setup.observe(words, AutoLockEvent::Background, self.now, false);
            }
            EV_TICKET_END => {
                let mut owner = crate::viewing_api::healthy_lock().unwrap();
                let tokens = work_ended(&mut owner, TICKET);
                assert!(tokens.is_empty());
            }
            EV_DEADLINE => {
                self.now = self.now.saturating_add(120_000);
                finalize_deferred(self.now);
            }
            EV_RELEASE_OK
            | EV_RELEASE_PENDING
            | EV_RELEASE_UNCERTAIN
            | EV_RELEASE_PANIC
            | EV_RELEASE_START_FAILURE => self.apply_release_event(event),
            _ => unreachable!(),
        }
        self.check_invariants();
    }

    fn drive(&mut self) {
        let mut iterations = 0;
        loop {
            iterations += 1;
            assert!(iterations < 64, "drive did not settle");
            finalize_deferred(self.now);
            if control::job_pending() {
                let wait = {
                    let owner = crate::viewing_api::healthy_lock().unwrap();
                    owner.flows.setup.addition.pending_wait_ms(self.now).max(1)
                };
                self.now = self.now.saturating_add(wait);
                control::discard_job();
                self.apply_result(
                    crate::wallet_api::WalletSetupAddition::Renewed,
                    ReleaseTruth::Clean,
                );
                continue;
            }
            let running = {
                let owner = crate::viewing_api::healthy_lock().unwrap();
                owner.flows.setup.addition.running()
            };
            if running {
                // Result event after a pending attempt, or a failed spawn.
                control::fail_job();
                self.result_applied = true;
                self.effect_observed = true;
                self.truth = self.truth.strongest(ReleaseTruth::Uncertain);
                continue;
            }
            break;
        }
    }

    fn finish_checks(&mut self) {
        assert!(
            !control::job_pending(),
            "addition decision job left pending"
        );
        let mut owner = crate::viewing_api::healthy_lock().unwrap();
        assert!(!owner.flows.setup.addition.running());
        assert_eq!(owner.flows.setup.addition.attempts(), 0);
        assert_eq!(owner.flows.setup.addition.truth(), self.truth);
        if owner.flows.setup.addition.worker_result().is_some() {
            assert_eq!(owner.flows.setup.addition.worker_result(), Some(self.truth));
        }
        assert!(self.result_applied, "decision must produce a result");
        let flow = owner
            .flows
            .setup
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == TICKET)
            .expect("setup flow");
        assert!(!flow.active(), "flow must stay ended");
        assert!(flow.revision > 1, "result must always raise a new revision");
        let snap = flow.snapshot(false);
        if self.truth == ReleaseTruth::Uncertain {
            assert_ne!(snap.flags & VAULT_SETUP_FLAG_ADDITION_LOCKED, 0);
            assert_eq!(snap.flags & VAULT_SETUP_FLAG_ADDITION_RENEWED, 0);
        } else {
            assert_ne!(snap.flags & VAULT_SETUP_FLAG_ADDITION_RENEWED, 0);
            assert_eq!(snap.flags & VAULT_SETUP_FLAG_ADDITION_LOCKED, 0);
        }
        assert!(self.effect_observed, "result must raise the setup effect");
        let _ = owner.flows.setup.follow(self.now);
        // A fresh begin is no longer refused by the finished decision mark.
        assert!(!owner.flows.setup.addition.running());
        owner.flows.setup.flow = None;
        owner.flows.setup.addition_ticket = None;
    }
}

#[test]
fn setup_addition_every_release_order_up_to_four_events() {
    let _guard = crate::lock_process_owner_for_test();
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
                result_applied: false,
                effect_observed: false,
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
