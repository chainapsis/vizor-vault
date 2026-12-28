//! Single-slot owner keeping protected operations mutually exclusive.
//!
//! All state lives inside [`ViewingOwner`]; no new mutex is added. The slot
//! Each pending revision is dispatched by its owner bit.
//! lifecycle event number. Every export is wrapped in `catch_unwind` and
//! refuses unknown/invalid input without changing an existing slot.
//!
//! Every snapshot carries `retry_delay_ms` (`0` = act now, `> 0` = wait then
//! send `WAKE`) and `VAULT_PROTECTED_FLAG_RELEASE_PENDING` whenever an
//! in-flight worker/release can still change or finalize the outcome.
//!
//! Non-round-sign expiry starts the existing hidden-context close inside the
//! same `ViewingOwner` critical section (`session::request_close_locked`),
//! without consulting admission; `VAULT_PROTECTED_INTENT_ROUND_SIGN` is the
//! documented exception whose expiry leaves the hidden context open.
//!
//! Truthful outcome rules (never cleaner than the truth):
//! - `PANIC` or `UNCERTAIN` always yields `CLEANUP_UNCERTAIN` with the
//!   `CLEANUP_UNCERTAIN` flag, clears `RELEASE_PENDING`, and frees the slot.
//! - `OK_COMMITTED` (a durable mutation already happened) always yields
//!   `COMPLETED`, even if cancel/background/Lock/expiry raced with it.
//! - `OK_PRE_COMMIT` yields `COMPLETED` only if no cancellation reason exists;
//!   otherwise it publishes nothing and keeps the first cancel outcome.
//! - `FAILED` yields `FAILED` unless a stronger `UNCERTAIN`/`PANIC` arrived.
//! - While any work or release is in flight, `RELEASE_PENDING` stays set, the
//!   slot stays occupied, and a second cancel or ticket end cannot fabricate a
//!   clean terminal outcome.
//! - The first cancel/expiry/background/Lock/detach reason wins, matching the
//!   shared release state.
//! - The 300-second sleep-inclusive total limit ends lost native work as
//!   `CLEANUP_UNCERTAIN`, requests a Lock and frees the slot; a late worker
//!   result cannot resurrect it.
//! - Slot begin refuses while an ended credential/settings/rename release or
//!   the setup addition decision runs; every shared owner refuses while the
//!   slot is busy, except the credential belonging to the active slot ticket.

use std::panic::{AssertUnwindSafe, catch_unwind};

pub(super) mod core;

use super::{
    ViewingOwner,
    admission::{
        KNOWN_FACTS, VAULT_ADMISSION_INACTIVE, VAULT_ADMISSION_STORAGE, VAULT_FACT_FOREGROUND,
        decide_child, decide_start,
    },
    auto_lock::AutoLockEvent,
    healthy_lock,
    lifecycle::VaultLifecycleResult,
    private_work::{VAULT_WORK_CREDENTIAL, VAULT_WORK_SIGNING_ROUND},
    session,
};
use crate::VaultNativeStatus;

pub const VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL: u32 = 1;
pub const VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL: u32 = 2;
pub const VAULT_PROTECTED_INTENT_QUANTUM_ACCOUNT_REVEAL: u32 = 3;
pub const VAULT_PROTECTED_INTENT_NETWORK_SWITCH: u32 = 4;
pub const VAULT_PROTECTED_INTENT_INSPECT: u32 = 5;
pub const VAULT_PROTECTED_INTENT_ROUND_SIGN: u32 = 6;

pub const VAULT_PROTECTED_PHASE_NONE: u32 = 0;
pub const VAULT_PROTECTED_PHASE_STARTING: u32 = 1;
pub const VAULT_PROTECTED_PHASE_RUNNING: u32 = 2;
pub const VAULT_PROTECTED_PHASE_CANCELLING: u32 = 3;
pub const VAULT_PROTECTED_PHASE_TERMINAL: u32 = 4;

pub const VAULT_PROTECTED_ACTION_NONE: u32 = 0;
pub const VAULT_PROTECTED_ACTION_RUN: u32 = 1;
pub const VAULT_PROTECTED_ACTION_CANCEL: u32 = 1 << 1;
pub const VAULT_PROTECTED_ACTION_RETIRE: u32 = 1 << 2;

pub const VAULT_PROTECTED_OUTCOME_NONE: u32 = 0;
pub const VAULT_PROTECTED_OUTCOME_COMPLETED: u32 = 1;
pub const VAULT_PROTECTED_OUTCOME_FAILED: u32 = 2;
pub const VAULT_PROTECTED_OUTCOME_CANCELLED: u32 = 3;
pub const VAULT_PROTECTED_OUTCOME_INACTIVE: u32 = 4;
pub const VAULT_PROTECTED_OUTCOME_EXPIRED: u32 = 5;
pub const VAULT_PROTECTED_OUTCOME_LOCKED: u32 = 6;
pub const VAULT_PROTECTED_OUTCOME_INTERRUPTED: u32 = 7;
pub const VAULT_PROTECTED_OUTCOME_BUSY: u32 = 8;
pub const VAULT_PROTECTED_OUTCOME_DENIED: u32 = 9;
pub const VAULT_PROTECTED_OUTCOME_STORAGE: u32 = 10;
pub const VAULT_PROTECTED_OUTCOME_ABSENT: u32 = 11;
pub const VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN: u32 = 12;
pub const VAULT_PROTECTED_OUTCOME_INVALID_REQUEST: u32 = 13;

pub const VAULT_PROTECTED_REASON_USER: u32 = 1;
pub const VAULT_PROTECTED_REASON_BACKGROUND: u32 = 2;
pub const VAULT_PROTECTED_REASON_LOCK: u32 = 3;
pub const VAULT_PROTECTED_REASON_EXPIRED: u32 = 4;
pub const VAULT_PROTECTED_REASON_DETACHED: u32 = 5;

pub const VAULT_PROTECTED_RESULT_OK_PRE_COMMIT: u32 = 1;
pub const VAULT_PROTECTED_RESULT_OK_COMMITTED: u32 = 2;
pub const VAULT_PROTECTED_RESULT_FAILED: u32 = 3;
pub const VAULT_PROTECTED_RESULT_UNCERTAIN: u32 = 4;
pub const VAULT_PROTECTED_RESULT_PANIC: u32 = 5;

pub const VAULT_PROTECTED_FLAG_RELEASE_PENDING: u32 = 1;
pub const VAULT_PROTECTED_FLAG_CLEANUP_UNCERTAIN: u32 = 2;
pub const VAULT_PROTECTED_FLAG_HIDDEN_CLOSING: u32 = 4;
pub const VAULT_PROTECTED_FLAG_RETIRED: u32 = 8;
pub const VAULT_PROTECTED_FLAG_SLOT_FREE: u32 = 16;

/// Sleep-inclusive 300-second protected-action deadline cap.
pub(super) const PROTECTED_TIMEOUT_MS: u64 = crate::SESSION_TIMEOUT.as_millis() as u64;
pub(in crate::viewing_api) use crate::wallet_api::release::{RETRY_FIRST_MS, next_retry_delay};

pub(in crate::viewing_api) const fn reason_outcome(reason: u32) -> u32 {
    match reason {
        VAULT_PROTECTED_REASON_USER => VAULT_PROTECTED_OUTCOME_CANCELLED,
        VAULT_PROTECTED_REASON_EXPIRED => VAULT_PROTECTED_OUTCOME_EXPIRED,
        VAULT_PROTECTED_REASON_BACKGROUND => VAULT_PROTECTED_OUTCOME_INACTIVE,
        VAULT_PROTECTED_REASON_DETACHED => VAULT_PROTECTED_OUTCOME_INTERRUPTED,
        VAULT_PROTECTED_REASON_LOCK => VAULT_PROTECTED_OUTCOME_LOCKED,
        _ => VAULT_PROTECTED_OUTCOME_CANCELLED,
    }
}

/// Public snapshot of the single protected-operation slot.
/// Contains only non-secret scalars.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultProtectedSnapshot {
    pub ticket: u64,
    pub intent: u32,
    pub phase: u32,
    pub action: u32,
    pub revision: u32,
    pub outcome: u32,
    pub flags: u32,
    /// Zero while awaiting an unverified credential.
    pub deadline_ms: u64,
    pub retry_delay_ms: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Phase {
    Starting,
    Running,
    Cancelling,
    Terminal,
}

impl Phase {
    const fn public(self) -> u32 {
        match self {
            Self::Starting => VAULT_PROTECTED_PHASE_STARTING,
            Self::Running => VAULT_PROTECTED_PHASE_RUNNING,
            Self::Cancelling => VAULT_PROTECTED_PHASE_CANCELLING,
            Self::Terminal => VAULT_PROTECTED_PHASE_TERMINAL,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum CancelReason {
    User,
    Expired,
    Background,
    Detached,
    Lock,
}

impl CancelReason {
    const fn outcome(self) -> u32 {
        match self {
            Self::User => VAULT_PROTECTED_OUTCOME_CANCELLED,
            Self::Expired => VAULT_PROTECTED_OUTCOME_EXPIRED,
            Self::Background => VAULT_PROTECTED_OUTCOME_INACTIVE,
            Self::Detached => VAULT_PROTECTED_OUTCOME_INTERRUPTED,
            Self::Lock => VAULT_PROTECTED_OUTCOME_LOCKED,
        }
    }

    fn from_public(code: u32) -> Option<Self> {
        match code {
            VAULT_PROTECTED_REASON_USER => Some(Self::User),
            VAULT_PROTECTED_REASON_BACKGROUND => Some(Self::Background),
            VAULT_PROTECTED_REASON_LOCK => Some(Self::Lock),
            VAULT_PROTECTED_REASON_EXPIRED => Some(Self::Expired),
            VAULT_PROTECTED_REASON_DETACHED => Some(Self::Detached),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum WorkOutcome {
    OkPreCommit,
    OkCommitted,
    Failed,
    Uncertain,
    Panic,
}

impl WorkOutcome {
    fn from_public(code: u32) -> Option<Self> {
        match code {
            VAULT_PROTECTED_RESULT_OK_PRE_COMMIT => Some(Self::OkPreCommit),
            VAULT_PROTECTED_RESULT_OK_COMMITTED => Some(Self::OkCommitted),
            VAULT_PROTECTED_RESULT_FAILED => Some(Self::Failed),
            VAULT_PROTECTED_RESULT_UNCERTAIN => Some(Self::Uncertain),
            VAULT_PROTECTED_RESULT_PANIC => Some(Self::Panic),
            _ => None,
        }
    }
}

fn valid_intent(intent: u32) -> bool {
    matches!(
        intent,
        VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL
            | VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL
            | VAULT_PROTECTED_INTENT_QUANTUM_ACCOUNT_REVEAL
            | VAULT_PROTECTED_INTENT_NETWORK_SWITCH
            | VAULT_PROTECTED_INTENT_INSPECT
            | VAULT_PROTECTED_INTENT_ROUND_SIGN
    )
}

#[derive(Debug)]
struct SlotEntry {
    ticket: u64,
    intent: u32,
    phase: Phase,
    action: u32,
    revision: u32,
    outcome: u32,
    unacked: bool,
    deadline_ms: u64,
    last_now_ms: u64,
    cancel_reason: Option<CancelReason>,
    work_in_flight: bool,
    release_in_flight: bool,
    commit_sent: bool,
    retired: bool,
    hidden_closing: bool,
    cleanup_uncertain: bool,
    expiry_handled: bool,
    /// Pending result recorded if a stronger event still needs to settle.
    /// Backoff state for waiting on `RELEASE_PENDING`.
    retry_delay_ms: u64,
    retry_at_ms: u64,
    /// Whether this flow truly completed (the only case allowed to show
    /// an account or commit a network switch).
    completed_truth: bool,
}

impl SlotEntry {
    fn new(ticket: u64, intent: u32, now_ms: u64) -> Self {
        Self {
            ticket,
            intent,
            phase: Phase::Starting,
            action: VAULT_PROTECTED_ACTION_RUN,
            revision: 1,
            outcome: VAULT_PROTECTED_OUTCOME_NONE,
            unacked: true,
            deadline_ms: now_ms.saturating_add(PROTECTED_TIMEOUT_MS),
            last_now_ms: now_ms,
            cancel_reason: None,
            work_in_flight: false,
            release_in_flight: false,
            commit_sent: false,
            retired: false,
            hidden_closing: false,
            cleanup_uncertain: false,
            expiry_handled: false,
            retry_delay_ms: 0,
            retry_at_ms: 0,
            completed_truth: false,
        }
    }

    fn release_pending(&self) -> bool {
        self.work_in_flight || self.release_in_flight
    }

    fn slot_busy(&self) -> bool {
        self.phase != Phase::Terminal || self.release_pending()
    }

    fn touch(&mut self, action: u32) {
        self.action = action;
        self.revision = self.revision.saturating_add(1);
        self.unacked = true;
    }

    fn flags(&self) -> u32 {
        let mut flags = 0;
        if self.release_pending() {
            flags |= VAULT_PROTECTED_FLAG_RELEASE_PENDING;
        }
        if self.cleanup_uncertain {
            flags |= VAULT_PROTECTED_FLAG_CLEANUP_UNCERTAIN;
        }
        if self.hidden_closing {
            flags |= VAULT_PROTECTED_FLAG_HIDDEN_CLOSING;
        }
        if self.retired {
            flags |= VAULT_PROTECTED_FLAG_RETIRED;
        }
        if !self.slot_busy() {
            flags |= VAULT_PROTECTED_FLAG_SLOT_FREE;
        }
        flags
    }

    fn snapshot_delay(&self, now_ms: u64) -> u64 {
        // An explicit unacked action can run immediately (review 2 B3).
        if self.action != VAULT_PROTECTED_ACTION_NONE {
            return 0;
        }
        // Only a live RELEASE_PENDING wait with no immediate action delays.
        if self.release_pending() {
            if self.retry_at_ms == 0 {
                return RETRY_FIRST_MS;
            }
            return self.retry_at_ms.saturating_sub(now_ms).max(1);
        }
        0
    }

    fn snapshot(&self, now_ms: u64) -> VaultProtectedSnapshot {
        VaultProtectedSnapshot {
            ticket: self.ticket,
            intent: self.intent,
            phase: self.phase.public(),
            action: self.action,
            revision: self.revision,
            outcome: self.outcome,
            flags: self.flags(),
            deadline_ms: self.deadline_ms,
            retry_delay_ms: self.snapshot_delay(now_ms),
        }
    }

    fn schedule_retry(&mut self, now_ms: u64) {
        let next = next_retry_delay(self.retry_delay_ms);
        self.retry_delay_ms = next;
        self.retry_at_ms = now_ms.saturating_add(next);
    }

    fn clear_retry(&mut self) {
        self.retry_delay_ms = 0;
        self.retry_at_ms = 0;
    }

    fn resolve_cancel_outcome(&self) -> u32 {
        if self.cleanup_uncertain {
            return VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN;
        }
        self.cancel_reason
            .map_or(VAULT_PROTECTED_OUTCOME_CANCELLED, CancelReason::outcome)
    }

    fn finish_terminal(&mut self, outcome: u32, completed: bool, action: u32) {
        self.phase = Phase::Terminal;
        self.work_in_flight = false;
        self.release_in_flight = false;
        self.outcome = outcome;
        self.completed_truth = completed && outcome == VAULT_PROTECTED_OUTCOME_COMPLETED;
        self.clear_retry();
        self.touch(action);
    }

    fn record_cancel(&mut self, reason: CancelReason, now_ms: u64) -> bool {
        if self.phase == Phase::Terminal && !self.release_pending() {
            return false;
        }
        // First reason wins, matching the shared release state.
        let reason_upgraded = self.cancel_reason.is_none();
        if reason_upgraded {
            self.cancel_reason = Some(reason);
        }
        if self.release_pending() {
            // Never report a clean outcome while a worker/release is still in flight.
            let was_cancelling = self.phase == Phase::Cancelling;
            self.phase = Phase::Cancelling;
            // Cancellation can shorten the original action, never renew it.
            self.deadline_ms = self
                .deadline_ms
                .min(now_ms.saturating_add(crate::CLEANUP_TIMEOUT_MS));
            if !was_cancelling || reason_upgraded {
                // Announce CANCEL immediately with delay 0; keep RELEASE_PENDING set.
                self.clear_retry();
                self.touch(VAULT_PROTECTED_ACTION_CANCEL);
                return true;
            }
            return false;
        }
        let outcome = self.resolve_cancel_outcome();
        self.finish_terminal(outcome, false, VAULT_PROTECTED_ACTION_RETIRE);
        self.last_now_ms = now_ms;
        true
    }

    fn apply_work_result(&mut self, result: WorkOutcome, now_ms: u64) -> (bool, bool) {
        self.last_now_ms = now_ms;
        let should_lock = matches!(result, WorkOutcome::Panic);
        if self.phase == Phase::Terminal && !self.release_pending() {
            return (false, false);
        }
        match result {
            WorkOutcome::Panic | WorkOutcome::Uncertain => {
                self.cleanup_uncertain = true;
                self.finish_terminal(
                    VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
                    false,
                    VAULT_PROTECTED_ACTION_RETIRE,
                );
            }
            WorkOutcome::Failed => {
                if self.cleanup_uncertain {
                    self.finish_terminal(
                        VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
                        false,
                        VAULT_PROTECTED_ACTION_RETIRE,
                    );
                } else {
                    self.finish_terminal(
                        VAULT_PROTECTED_OUTCOME_FAILED,
                        false,
                        VAULT_PROTECTED_ACTION_RETIRE,
                    );
                }
            }
            WorkOutcome::OkCommitted => {
                if self.cleanup_uncertain {
                    self.finish_terminal(
                        VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
                        false,
                        VAULT_PROTECTED_ACTION_RETIRE,
                    );
                } else {
                    // A durable commit already happened; report COMPLETED honestly.
                    self.finish_terminal(
                        VAULT_PROTECTED_OUTCOME_COMPLETED,
                        true,
                        VAULT_PROTECTED_ACTION_RETIRE,
                    );
                }
            }
            WorkOutcome::OkPreCommit => {
                if self.cleanup_uncertain {
                    self.finish_terminal(
                        VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
                        false,
                        VAULT_PROTECTED_ACTION_RETIRE,
                    );
                } else if self.cancel_reason.is_some() || now_ms >= self.deadline_ms {
                    if now_ms >= self.deadline_ms && self.cancel_reason.is_none() {
                        self.cancel_reason = Some(CancelReason::Expired);
                    }
                    let outcome = self.resolve_cancel_outcome();
                    self.finish_terminal(outcome, false, VAULT_PROTECTED_ACTION_RETIRE);
                } else {
                    self.finish_terminal(
                        VAULT_PROTECTED_OUTCOME_COMPLETED,
                        true,
                        VAULT_PROTECTED_ACTION_RETIRE,
                    );
                }
            }
        }
        (true, should_lock)
    }

    fn wake_ms(&self, now_ms: u64) -> Option<u64> {
        if self.phase == Phase::Terminal && !self.release_pending() {
            return None;
        }
        let mut wake: Option<u64> = None;
        if !self.expiry_handled && self.phase != Phase::Terminal && now_ms < self.deadline_ms {
            wake = Some(self.deadline_ms - now_ms);
        }
        if self.release_pending() && self.action == VAULT_PROTECTED_ACTION_NONE {
            let retry_wait = if self.retry_at_ms == 0 {
                RETRY_FIRST_MS
            } else {
                self.retry_at_ms.saturating_sub(now_ms).max(1)
            };
            wake = Some(wake.map_or(retry_wait, |cur| cur.min(retry_wait)));
        }
        wake
    }
}

#[derive(Default)]
pub(crate) struct ProtectedSlot {
    pub(super) lock_requested: bool,
    entry: Option<SlotEntry>,
}

impl ProtectedSlot {
    pub(crate) fn slot_busy(&self) -> bool {
        self.entry.as_ref().is_some_and(SlotEntry::slot_busy)
    }

    /// True while a slot is busy on a different ticket than `ticket`.
    pub(crate) fn slot_busy_except(&self, ticket: u64) -> bool {
        self.entry
            .as_ref()
            .is_some_and(|entry| entry.slot_busy() && (ticket == 0 || entry.ticket != ticket))
    }

    pub(super) fn has_hidden_closing(&self) -> bool {
        self.entry.as_ref().is_some_and(|e| e.hidden_closing)
    }

    pub(crate) fn network_switch_active(&self) -> bool {
        self.entry
            .as_ref()
            .is_some_and(|e| e.intent == VAULT_PROTECTED_INTENT_NETWORK_SWITCH && e.slot_busy())
    }

    pub(super) fn pending_effect(&self) -> bool {
        self.entry.as_ref().is_some_and(|e| e.unacked)
    }

    pub(super) fn wake(&self, now_ms: u64) -> Option<u64> {
        self.entry.as_ref().and_then(|e| e.wake_ms(now_ms))
    }

    pub(super) fn snapshot(&self, ticket: u64) -> VaultProtectedSnapshot {
        match self
            .entry
            .as_ref()
            .filter(|e| e.ticket == ticket && ticket != 0)
        {
            Some(entry) => entry.snapshot(entry.last_now_ms),
            None => VaultProtectedSnapshot {
                phase: VAULT_PROTECTED_PHASE_NONE,
                flags: if self.slot_busy() {
                    0
                } else {
                    VAULT_PROTECTED_FLAG_SLOT_FREE
                },
                ..VaultProtectedSnapshot::default()
            },
        }
    }

    #[cfg(any(test, target_os = "android"))]
    pub(super) fn undelivered(&mut self) {
        if let Some(entry) = self.entry.as_mut()
            && (entry.phase != Phase::Terminal || entry.action != VAULT_PROTECTED_ACTION_NONE)
        {
            entry.unacked = true;
        }
    }

    /// Marks the slot as retired when its work ticket ends.
    /// Never fabricates a clean outcome while work/release is in flight,
    /// and does not raise bit 30 again for an already-finished flow (N6).
    pub(super) fn work_ended(&mut self, ticket: u64) {
        let Some(entry) = self.entry.as_mut().filter(|e| e.ticket == ticket) else {
            return;
        };
        entry.retired = true;
        if !entry.slot_busy() {
            return;
        }
        let now_ms = entry.last_now_ms;
        let _ = entry.record_cancel(CancelReason::Detached, now_ms);
    }

    /// Runs the non-round-sign expiry rule inside the caller's `ViewingOwner` lock.
    /// When the 300-second total limit passes while native work/release is
    /// still lost, the slot ends CLEANUP_UNCERTAIN, requests a Lock and frees
    /// itself instead of waiting for ever.
    pub(in crate::viewing_api) fn expire_if_due(owner: &mut ViewingOwner, now_ms: u64) -> bool {
        let (should_close_hidden, changed, timeout_lock) = {
            let Some(entry) = owner.flows.protected.entry.as_mut() else {
                return false;
            };
            entry.last_now_ms = now_ms;
            if entry.phase == Phase::Terminal && !entry.release_pending() {
                return false;
            }
            if entry.deadline_ms == 0 || now_ms < entry.deadline_ms {
                return false;
            }
            let first_expiry = !entry.expiry_handled;
            entry.expiry_handled = true;
            if entry.release_pending() {
                entry.cleanup_uncertain = true;
                entry.finish_terminal(
                    VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
                    false,
                    VAULT_PROTECTED_ACTION_RETIRE,
                );
                let close = first_expiry && entry.intent != VAULT_PROTECTED_INTENT_ROUND_SIGN;
                (close, true, true)
            } else {
                let changed = entry.record_cancel(CancelReason::Expired, now_ms);
                let close = first_expiry && entry.intent != VAULT_PROTECTED_INTENT_ROUND_SIGN;
                (close, changed, false)
            }
        };
        if timeout_lock {
            owner.lifecycle.session_control.request_lock();
            owner.flows.protected.lock_requested = true;
        }
        if should_close_hidden {
            // Do not ask admission: same close path as background retirement.
            let closed = session::request_close_locked(owner, now_ms);
            if let Some(entry) = owner.flows.protected.entry.as_mut()
                && matches!(closed, Ok((_, true)))
            {
                entry.hidden_closing = true;
                entry.touch(entry.action);
                return true;
            }
        }
        changed
    }

    pub(super) fn observe(owner: &mut ViewingOwner, event: AutoLockEvent, now_ms: u64, lock: bool) {
        // F5: the extra hidden-close wait applies only while a hidden context is
        // still open, pending or closing, never to a later unrelated event.
        if owner.selection.active_hidden.is_none()
            && owner.selection.pending_hidden.is_none()
            && owner.selection.closing_hidden.is_none()
            && owner.selection.locked_hidden_close.is_none()
            && let Some(entry) = owner.flows.protected.entry.as_mut()
        {
            entry.hidden_closing = false;
        }
        let changed = {
            let Some(entry) = owner.flows.protected.entry.as_mut() else {
                return;
            };
            entry.last_now_ms = now_ms;
            if lock || event == AutoLockEvent::LockNow {
                entry.record_cancel(CancelReason::Lock, now_ms)
            } else {
                match event {
                    AutoLockEvent::Background => {
                        entry.record_cancel(CancelReason::Background, now_ms)
                    }
                    AutoLockEvent::Inactive => {
                        // Network switch and round sign wait inside their original
                        // deadline across transient inactivity (OS prompts);
                        // reveal also stays alive while AUTHORIZING (B1).
                        if matches!(
                            entry.intent,
                            VAULT_PROTECTED_INTENT_NETWORK_SWITCH
                                | VAULT_PROTECTED_INTENT_ROUND_SIGN
                        ) || owner.flows.reveal.keeps_on_inactive(entry.ticket)
                        {
                            false
                        } else {
                            entry.record_cancel(CancelReason::Background, now_ms)
                        }
                    }
                    AutoLockEvent::Wake => {
                        if entry.release_pending()
                            && entry.action == VAULT_PROTECTED_ACTION_NONE
                            && (entry.retry_at_ms == 0 || now_ms >= entry.retry_at_ms)
                        {
                            entry.schedule_retry(now_ms);
                            true
                        } else {
                            false
                        }
                    }
                    AutoLockEvent::LockNow => entry.record_cancel(CancelReason::Lock, now_ms),
                    AutoLockEvent::Active | AutoLockEvent::Admission => false,
                }
            }
        };
        let expired = Self::expire_if_due(owner, now_ms);
        if (changed || expired)
            && let Some(entry) = owner.flows.protected.entry.as_mut()
        {
            entry.unacked = true;
        }
    }

    pub(super) fn follow_locked(owner: &mut ViewingOwner, now_ms: u64) -> bool {
        Self::expire_if_due(owner, now_ms)
    }

    pub(super) fn detached(owner: &mut ViewingOwner, now_ms: u64) -> bool {
        let Some(entry) = owner.flows.protected.entry.as_mut() else {
            return false;
        };
        entry.last_now_ms = now_ms;
        entry.record_cancel(CancelReason::Detached, now_ms)
    }

    pub(super) fn revoke_locked(owner: &mut ViewingOwner, reason: u32) {
        let Some(reason) = CancelReason::from_public(reason) else {
            return;
        };
        if let Some(entry) = owner.flows.protected.entry.as_mut() {
            let now_ms = entry.last_now_ms;
            if entry.record_cancel(reason, now_ms) {
                entry.unacked = true;
            }
        }
    }

    /// Starts a protected slot inside an already-locked `ViewingOwner` when no
    /// other exclusive owner holds custody. Returns `Ok(())` or the exact
    /// refusal outcome without mutating any existing slot.
    pub(super) fn try_begin_locked(
        owner: &mut ViewingOwner,
        ticket: u64,
        intent: u32,
        now_ms: u64,
        facts: u32,
    ) -> Result<(), u32> {
        if ticket == 0 || !valid_intent(intent) || facts & !KNOWN_FACTS != 0 {
            return Err(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
        }
        if owner.flows.protected.slot_busy() {
            return Err(VAULT_PROTECTED_OUTCOME_BUSY);
        }
        let expected_work = if intent == VAULT_PROTECTED_INTENT_ROUND_SIGN {
            VAULT_WORK_SIGNING_ROUND
        } else {
            VAULT_WORK_CREDENTIAL
        };
        if !owner.lifecycle.private_work.live(ticket)
            || owner.lifecycle.private_work.kinds_of(&[ticket]) != 1 << expected_work
        {
            return Err(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
        }
        let admission = if intent == VAULT_PROTECTED_INTENT_ROUND_SIGN {
            decide_child(owner, facts)
        } else {
            decide_start(owner, facts)
        };
        if admission != crate::viewing_api::admission::VAULT_ADMISSION_OK {
            return Err(match admission {
                VAULT_ADMISSION_STORAGE => VAULT_PROTECTED_OUTCOME_STORAGE,
                VAULT_ADMISSION_INACTIVE => VAULT_PROTECTED_OUTCOME_INACTIVE,
                _ => VAULT_PROTECTED_OUTCOME_BUSY,
            });
        }
        if facts & VAULT_FACT_FOREGROUND == 0 {
            return Err(VAULT_PROTECTED_OUTCOME_INACTIVE);
        }
        if intent != VAULT_PROTECTED_INTENT_ROUND_SIGN
            && (owner.flows.operation.busy()
                || owner.settings.biometric_settings.busy()
                || owner.settings.presentation_write.busy()
                || owner.flows.passphrase_account.active()
                || owner.flows.addition.active()
                || owner.flows.setup.addition_running())
        {
            return Err(VAULT_PROTECTED_OUTCOME_BUSY);
        }
        if intent == VAULT_PROTECTED_INTENT_NETWORK_SWITCH
            && (owner.selection.active_hidden.is_some()
                || owner.selection.pending_hidden.is_some()
                || owner.selection.closing_hidden.is_some())
        {
            return Err(VAULT_PROTECTED_OUTCOME_DENIED);
        }
        owner.flows.protected.entry = Some(SlotEntry::new(ticket, intent, now_ms));
        Ok(())
    }

    pub(super) fn authorization_deadline(&mut self, ticket: u64, deadline_ms: u64) {
        if let Some(entry) = self.entry.as_mut()
            && entry.ticket == ticket
            && entry.phase == Phase::Starting
            && entry.cancel_reason.is_none()
        {
            entry.deadline_ms = deadline_ms;
        }
    }

    pub(super) fn begin_work_locked(
        owner: &mut ViewingOwner,
        ticket: u64,
        commit_sent: bool,
        now_ms: u64,
    ) -> Result<(), u32> {
        let expired = Self::expire_if_due(owner, now_ms);
        let Some(entry) = owner
            .flows
            .protected
            .entry
            .as_mut()
            .filter(|e| e.ticket == ticket)
        else {
            return Err(VAULT_PROTECTED_OUTCOME_ABSENT);
        };
        entry.last_now_ms = now_ms;
        if expired || entry.phase == Phase::Terminal || entry.cancel_reason.is_some() {
            return Err(if entry.outcome != VAULT_PROTECTED_OUTCOME_NONE {
                entry.outcome
            } else {
                entry.resolve_cancel_outcome()
            });
        }
        if entry.work_in_flight {
            return Err(VAULT_PROTECTED_OUTCOME_BUSY);
        }
        if entry.deadline_ms == 0 {
            entry.deadline_ms = now_ms.saturating_add(PROTECTED_TIMEOUT_MS);
        }
        entry.phase = Phase::Running;
        entry.work_in_flight = true;
        entry.release_in_flight = true;
        entry.commit_sent = commit_sent;
        entry.touch(VAULT_PROTECTED_ACTION_NONE);
        Ok(())
    }

    /// Completes a pre-commit phase (such as network-switch prepare) while
    /// keeping the slot live for its subsequent commit phase.
    pub(super) fn finish_prepare_locked(owner: &mut ViewingOwner, ticket: u64, now_ms: u64) {
        if let Some(entry) = owner
            .flows
            .protected
            .entry
            .as_mut()
            .filter(|e| e.ticket == ticket)
            && entry.phase == Phase::Running
            && !entry.commit_sent
        {
            entry.last_now_ms = now_ms;
            entry.work_in_flight = false;
            entry.release_in_flight = false;
            entry.clear_retry();
        }
    }

    pub(super) fn finish_work_locked(
        owner: &mut ViewingOwner,
        ticket: u64,
        result: u32,
        now_ms: u64,
    ) -> (Result<u32, u32>, bool) {
        let Some(outcome_kind) = WorkOutcome::from_public(result) else {
            return (Err(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST), false);
        };
        let expired = Self::expire_if_due(owner, now_ms);
        let _ = expired;
        let Some(entry) = owner
            .flows
            .protected
            .entry
            .as_mut()
            .filter(|e| e.ticket == ticket)
        else {
            return (Err(VAULT_PROTECTED_OUTCOME_ABSENT), false);
        };
        if !entry.slot_busy() {
            return (Err(VAULT_PROTECTED_OUTCOME_ABSENT), false);
        }
        let effective = match outcome_kind {
            WorkOutcome::OkPreCommit if entry.commit_sent => WorkOutcome::OkCommitted,
            other => other,
        };
        let (_changed, should_lock) = entry.apply_work_result(effective, now_ms);
        (Ok(entry.outcome), should_lock)
    }

    pub(super) fn cancel_locked(
        owner: &mut ViewingOwner,
        ticket: u64,
        reason: u32,
        now_ms: u64,
    ) -> Result<u32, u32> {
        let Some(reason) = CancelReason::from_public(reason) else {
            return Err(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
        };
        let _ = Self::expire_if_due(owner, now_ms);
        let Some(entry) = owner
            .flows
            .protected
            .entry
            .as_mut()
            .filter(|e| e.ticket == ticket)
        else {
            return Err(VAULT_PROTECTED_OUTCOME_ABSENT);
        };
        entry.last_now_ms = now_ms;
        if reason == CancelReason::Expired {
            let close = !entry.expiry_handled && entry.intent != VAULT_PROTECTED_INTENT_ROUND_SIGN;
            entry.expiry_handled = true;
            let _ = entry.record_cancel(CancelReason::Expired, now_ms);
            if close {
                let closed = session::request_close_locked(owner, now_ms);
                if let Some(entry) = owner.flows.protected.entry.as_mut()
                    && matches!(closed, Ok((_, true)))
                {
                    entry.hidden_closing = true;
                    entry.touch(entry.action);
                }
            }
        } else {
            let _ = entry.record_cancel(reason, now_ms);
        }
        let entry = owner.flows.protected.entry.as_ref().expect("entry present");
        Ok(entry.outcome)
    }

    pub(super) fn ack_locked(
        owner: &mut ViewingOwner,
        ticket: u64,
        revision: u32,
        now_ms: u64,
    ) -> Result<(), u32> {
        let _ = Self::expire_if_due(owner, now_ms);
        let Some(entry) = owner
            .flows
            .protected
            .entry
            .as_mut()
            .filter(|e| e.ticket == ticket)
        else {
            return Err(VAULT_PROTECTED_OUTCOME_ABSENT);
        };
        entry.last_now_ms = now_ms;
        if entry.revision != revision {
            // Ignore stale acknowledgements without clearing newer actions.
            return Ok(());
        }
        entry.unacked = false;
        entry.action = VAULT_PROTECTED_ACTION_NONE;
        if entry.release_pending() && entry.retry_at_ms == 0 {
            entry.schedule_retry(now_ms);
        }
        Ok(())
    }

    /// Acknowledges the slot alongside a switch/reveal flow ack so native
    /// callers never spin on an unacked slot action (B3b).
    pub(in crate::viewing_api) fn ack_for_flow_locked(
        owner: &mut ViewingOwner,
        ticket: u64,
        now_ms: u64,
    ) {
        if let Some(entry) = owner
            .flows
            .protected
            .entry
            .as_mut()
            .filter(|e| e.ticket == ticket)
        {
            entry.last_now_ms = now_ms;
            entry.unacked = false;
            entry.action = VAULT_PROTECTED_ACTION_NONE;
            if entry.release_pending() && entry.retry_at_ms == 0 {
                entry.schedule_retry(now_ms);
            }
        }
    }
}

fn result_for(owner: &ViewingOwner, ticket: u64, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult {
        reply,
        ticket,
        ..VaultLifecycleResult::new(0, 0)
    };
    if owner.flows.protected.pending_effect() {
        result.dirty_owners |= crate::viewing_api::lifecycle::VAULT_DIRTY_PROTECTED;
    }
    with_wake(owner, now_ms, result)
}

fn with_wake(
    owner: &ViewingOwner,
    now_ms: u64,
    mut result: VaultLifecycleResult,
) -> VaultLifecycleResult {
    if let Some(wake) = owner.flows.protected.wake(now_ms) {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
    result
}

pub(super) fn protected_transition_lock()
-> Result<super::lifecycle::TransitionLock, VaultLifecycleResult> {
    crate::ensure_custody_healthy()
        .and_then(|()| super::lifecycle::transition_lock())
        .map_err(|_| {
            let mut result = refused_result(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            result
        })
}

fn refused_result(outcome: u32) -> VaultLifecycleResult {
    VaultLifecycleResult {
        reply: outcome,
        ..VaultLifecycleResult::new(0, 0)
    }
}

fn merge_result(now_ms: u64, mut result: VaultLifecycleResult) -> VaultLifecycleResult {
    super::lifecycle::merge_credential_result(now_ms, &mut result);
    result
}

pub(super) fn follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    let expired = ProtectedSlot::follow_locked(owner, now_ms);
    if owner.flows.protected.pending_effect() || expired {
        result.dirty_owners |= crate::viewing_api::lifecycle::VAULT_DIRTY_PROTECTED;
    }
    if owner
        .flows
        .protected
        .entry
        .as_ref()
        .is_some_and(|e| e.hidden_closing)
        && owner.lifecycle.session_control.next_wake(now_ms).is_some()
    {
        super::lifecycle::wait(owner, now_ms, result);
    } else if let Some(wake) = owner.flows.protected.wake(now_ms) {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
}

fn lock_after_panic() {
    let _ = crate::viewing_api::wallet_selection::lock();
}

fn maybe_panic_for_test() {
    #[cfg(test)]
    if take_export_panic_for_test() {
        panic!("test-only protected export panic");
    }
}

/// Acquires the single protected-operation slot for `ticket` and `intent`.
/// Refused calls leave any existing slot completely unchanged.
#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_begin(
    ticket: u64,
    intent: u32,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            let mut result = refused_result(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            result.status = VaultNativeStatus::InvalidInput;
            return result;
        }
        if crate::ensure_custody_healthy().is_err() {
            let mut result = refused_result(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        }
        let Ok(mut owner) = crate::viewing_api::lifecycle::transition_lock() else {
            let mut result = refused_result(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        let now_ms = owner.observe_clock(now_ms);
        let outcome =
            match ProtectedSlot::try_begin_locked(&mut owner, ticket, intent, now_ms, facts) {
                Ok(()) => VAULT_PROTECTED_OUTCOME_NONE,
                Err(reply) => {
                    let result = with_wake(&owner, now_ms, refused_result(reply));
                    drop(owner);
                    return merge_result(now_ms, result);
                }
            };
        let result = result_for(&owner, ticket, outcome, now_ms);
        drop(owner);
        merge_result(now_ms, result)
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

/// Reads the current snapshot of `ticket`. Unknown tickets report `SLOT_FREE`
/// only when the slot is actually free.
#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_snapshot(ticket: u64) -> VaultProtectedSnapshot {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        if crate::ensure_custody_healthy().is_err() {
            return VaultProtectedSnapshot {
                outcome: VAULT_PROTECTED_OUTCOME_STORAGE,
                ..VaultProtectedSnapshot::default()
            };
        }
        let Ok(owner) = healthy_lock() else {
            return VaultProtectedSnapshot {
                outcome: VAULT_PROTECTED_OUTCOME_STORAGE,
                ..VaultProtectedSnapshot::default()
            };
        };
        owner.flows.protected.snapshot(ticket)
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultProtectedSnapshot {
            outcome: VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
            flags: VAULT_PROTECTED_FLAG_CLEANUP_UNCERTAIN,
            ..VaultProtectedSnapshot::default()
        }
    })
}

/// Marks protected work as started/in-flight on `ticket`. While in flight,
/// `RELEASE_PENDING` stays set until `vault_protected_work_done` settles it.
#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_begin_work(
    ticket: u64,
    commit_sent: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        if crate::round_api::validate_now_ms(now_ms).is_err() || commit_sent > 1 {
            let mut result = refused_result(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            result.status = VaultNativeStatus::InvalidInput;
            return result;
        }
        if crate::ensure_custody_healthy().is_err() {
            let mut result = refused_result(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        }
        let Ok(mut owner) = crate::viewing_api::lifecycle::transition_lock() else {
            let mut result = refused_result(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        let now_ms = owner.observe_clock(now_ms);
        let reply =
            match ProtectedSlot::begin_work_locked(&mut owner, ticket, commit_sent != 0, now_ms) {
                Ok(()) => VAULT_PROTECTED_OUTCOME_NONE,
                Err(reply) => reply,
            };
        let result = result_for(&owner, ticket, reply, now_ms);
        drop(owner);
        merge_result(now_ms, result)
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

/// Delivers the worker result for `ticket`, clearing `RELEASE_PENDING` and
/// settling the truthful terminal outcome.
#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_work_done(
    ticket: u64,
    result: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            let mut reply = refused_result(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            reply.status = VaultNativeStatus::InvalidInput;
            return reply;
        }
        if crate::ensure_custody_healthy().is_err() {
            let mut reply = refused_result(VAULT_PROTECTED_OUTCOME_STORAGE);
            reply.status = VaultNativeStatus::Internal;
            return reply;
        }
        let Ok(mut owner) = crate::viewing_api::lifecycle::transition_lock() else {
            let mut reply = refused_result(VAULT_PROTECTED_OUTCOME_STORAGE);
            reply.status = VaultNativeStatus::Internal;
            return reply;
        };
        let now_ms = owner.observe_clock(now_ms);
        let (reply, should_lock) =
            match ProtectedSlot::finish_work_locked(&mut owner, ticket, result, now_ms) {
                (Ok(outcome), should_lock) => (outcome, should_lock),
                (Err(reply), should_lock) => (reply, should_lock),
            };
        let mut lifecycle = result_for(&owner, ticket, reply, now_ms);
        if owner
            .flows
            .protected
            .entry
            .as_ref()
            .is_some_and(|e| e.hidden_closing)
            || owner.lifecycle.session_control.next_wake(now_ms).is_some()
        {
            super::lifecycle::wait(&mut owner, now_ms, &mut lifecycle);
        }
        drop(owner);
        if should_lock {
            lock_after_panic();
        }
        merge_result(now_ms, lifecycle)
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

/// Cancels or expires `ticket` with `VAULT_PROTECTED_REASON_*`. Never
/// downgrades a stronger reason and never reports a clean outcome while work
/// or release is in flight.
#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_cancel(
    ticket: u64,
    reason: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            let mut reply = refused_result(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            reply.status = VaultNativeStatus::InvalidInput;
            return reply;
        }
        if crate::ensure_custody_healthy().is_err() {
            let mut reply = refused_result(VAULT_PROTECTED_OUTCOME_STORAGE);
            reply.status = VaultNativeStatus::Internal;
            return reply;
        }
        let Ok(mut owner) = crate::viewing_api::lifecycle::transition_lock() else {
            let mut reply = refused_result(VAULT_PROTECTED_OUTCOME_STORAGE);
            reply.status = VaultNativeStatus::Internal;
            return reply;
        };
        let now_ms = owner.observe_clock(now_ms);
        let reply = match ProtectedSlot::cancel_locked(&mut owner, ticket, reason, now_ms) {
            Ok(outcome) => outcome,
            Err(reply) => reply,
        };
        let mut lifecycle = result_for(&owner, ticket, reply, now_ms);
        if owner
            .flows
            .protected
            .entry
            .as_ref()
            .is_some_and(|e| e.hidden_closing)
            || owner.lifecycle.session_control.next_wake(now_ms).is_some()
        {
            super::lifecycle::wait(&mut owner, now_ms, &mut lifecycle);
        }
        drop(owner);
        merge_result(now_ms, lifecycle)
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

/// Acknowledges the exact `ticket` and `revision`. Stale acknowledgements are
/// ignored without clearing newer actions.
#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_ack(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            let mut reply = refused_result(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            reply.status = VaultNativeStatus::InvalidInput;
            return reply;
        }
        if crate::ensure_custody_healthy().is_err() {
            let mut reply = refused_result(VAULT_PROTECTED_OUTCOME_STORAGE);
            reply.status = VaultNativeStatus::Internal;
            return reply;
        }
        let Ok(mut owner) = crate::viewing_api::lifecycle::transition_lock() else {
            let mut reply = refused_result(VAULT_PROTECTED_OUTCOME_STORAGE);
            reply.status = VaultNativeStatus::Internal;
            return reply;
        };
        let now_ms = owner.observe_clock(now_ms);
        let reply = match ProtectedSlot::ack_locked(&mut owner, ticket, revision, now_ms) {
            Ok(()) => VAULT_PROTECTED_OUTCOME_NONE,
            Err(reply) => reply,
        };
        let lifecycle = result_for(&owner, ticket, reply, now_ms);
        drop(owner);
        merge_result(now_ms, lifecycle)
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

/// Returns `1` when the protected slot is free, `0` when occupied or unhealthy.
#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_is_slot_free() -> u32 {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        if crate::ensure_custody_healthy().is_err() {
            return 0;
        }
        healthy_lock().map_or(0, |owner| u32::from(!owner.flows.protected.slot_busy()))
    }))
    .unwrap_or(0)
}

#[cfg(test)]
pub(crate) fn arm_export_panic_for_test() {
    PANIC_NEXT_EXPORT.with(|flag| flag.set(true));
}

#[cfg(test)]
thread_local! {
    static PANIC_NEXT_EXPORT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

#[cfg(test)]
pub(crate) fn take_export_panic_for_test() -> bool {
    PANIC_NEXT_EXPORT.with(|flag| flag.replace(false))
}

#[cfg(test)]
pub(crate) fn reset_for_test() {
    if let Ok(mut owner) = healthy_lock() {
        owner.flows.protected = ProtectedSlot::default();
    }
}

#[cfg(test)]
pub(in crate::viewing_api) mod test_support;
#[cfg(test)]
mod tests;
