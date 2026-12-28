//! Wallet-addition hand-over owner (commands 16 and 17).
//!
//! Runs on a registered `VAULT_WORK_CREDENTIAL` ticket so Lock waits for the
//! transfer and its exact cleanup before answering. Checks capacity (command
//! 16), drains selection transfer (command 17) by wake instead of polling, and
//! locks the selection after failure, stale state, timeout or revocation. The
//! lock step calls the real wallet command 6 through the worker path.
//!
//! Pending actions have an independent owner bit and exact revision ACK.

use super::{
    admission::*, auto_lock::AutoLockEvent, cleanup_deadline::CleanupDeadline, lifecycle::*,
    passphrase_account::merge_owner_result, private_work::VAULT_WORK_CREDENTIAL, *,
};
use crate::VaultNativeStatus;
use crate::wallet_api::steps;

pub const VAULT_ADDITION_PHASE_CAPACITY: u32 = 1;
pub const VAULT_ADDITION_PHASE_TRANSFERRING: u32 = 2;
pub const VAULT_ADDITION_PHASE_LOCKING: u32 = 3;
pub const VAULT_ADDITION_PHASE_LOCKED: u32 = 4;
pub const VAULT_ADDITION_PHASE_FULL: u32 = 5;
pub const VAULT_ADDITION_PHASE_CANCELLED: u32 = 6;
pub const VAULT_ADDITION_PHASE_FAILED: u32 = 7;

pub const VAULT_ADDITION_ACTION_CHECK_CAPACITY: u32 = 1;
pub const VAULT_ADDITION_ACTION_TRANSFER: u32 = 1 << 1;
pub const VAULT_ADDITION_ACTION_LOCK: u32 = 1 << 2;
pub const VAULT_ADDITION_ACTION_RETIRE: u32 = 1 << 3;

pub const VAULT_ADDITION_OUTCOME_NONE: u32 = 0;
pub const VAULT_ADDITION_OUTCOME_LOCKED: u32 = 1;
pub const VAULT_ADDITION_OUTCOME_FULL: u32 = 2;
pub const VAULT_ADDITION_OUTCOME_CANCELLED: u32 = 3;
pub const VAULT_ADDITION_OUTCOME_BUSY: u32 = 4;
pub const VAULT_ADDITION_OUTCOME_INACTIVE: u32 = 5;
pub const VAULT_ADDITION_OUTCOME_STALE: u32 = 6;
pub const VAULT_ADDITION_OUTCOME_STORAGE: u32 = 7;
pub const VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN: u32 = 8;
pub const VAULT_ADDITION_OUTCOME_ABSENT: u32 = 9;
pub const VAULT_ADDITION_OUTCOME_INVALID_REQUEST: u32 = 10;

pub const VAULT_ADDITION_FLAG_PAINTED: u32 = 1;
pub const VAULT_ADDITION_FLAG_CLEANUP_UNCERTAIN: u32 = 2;
pub const VAULT_ADDITION_FLAG_LOCK_OWED: u32 = 4;
pub const VAULT_ADDITION_FLAG_RETIRED: u32 = 8;

#[cfg(test)]
static BEFORE_LOCK_STEP: std::sync::Mutex<Option<Box<dyn FnOnce() + Send>>> =
    std::sync::Mutex::new(None);

const ACTION_TIMEOUT_MS: u64 = 120_000;
const RETRY_FIRST_MS: u64 = 10;
const RETRY_MAX_MS: u64 = 1_000;
/// Wallet reply codes shared with `wallet_api::steps::call`.
const REPLY_OK: u32 = 0;
const REPLY_STALE: u32 = 6;
const REPLY_PENDING: u32 = 7;

/// Public snapshot of an addition hand-over. Contains only fixed public fields.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultAdditionSnapshot {
    pub ticket: u64,
    pub phase: u32,
    pub action: u32,
    pub revision: u32,
    pub outcome: u32,
    pub flags: u32,
    pub reserved: u32,
    /// 0 = run the action now; above 0 = wait this many ms, then send WAKE.
    pub retry_delay_ms: u64,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Phase {
    Capacity,
    Transferring,
    Locking,
    Locked,
    Full,
    Cancelled,
    Failed,
}

impl Phase {
    const fn public(self) -> u32 {
        match self {
            Self::Capacity => VAULT_ADDITION_PHASE_CAPACITY,
            Self::Transferring => VAULT_ADDITION_PHASE_TRANSFERRING,
            Self::Locking => VAULT_ADDITION_PHASE_LOCKING,
            Self::Locked => VAULT_ADDITION_PHASE_LOCKED,
            Self::Full => VAULT_ADDITION_PHASE_FULL,
            Self::Cancelled => VAULT_ADDITION_PHASE_CANCELLED,
            Self::Failed => VAULT_ADDITION_PHASE_FAILED,
        }
    }

    const fn terminal(self) -> bool {
        matches!(
            self,
            Self::Locked | Self::Full | Self::Cancelled | Self::Failed
        )
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum RevokeReason {
    User,
    Lock,
    Background,
    Destroy,
    Expired,
}

impl RevokeReason {
    const fn outcome(self) -> u32 {
        match self {
            Self::User => VAULT_ADDITION_OUTCOME_CANCELLED,
            Self::Lock | Self::Background | Self::Destroy => VAULT_ADDITION_OUTCOME_INACTIVE,
            // Both platform loops classify a drained transfer timeout as
            // storage, never as a user-visible expiry code.
            Self::Expired => VAULT_ADDITION_OUTCOME_STORAGE,
        }
    }
}

struct AdditionFlow {
    ticket: u64,
    phase: Phase,
    action: u32,
    revision: u32,
    unacked: bool,
    resend: bool,
    outcome: u32,
    now_ms: u64,
    painted: bool,
    transfer_started: bool,
    deadline_ms: u64,
    lock_deadline: Option<CleanupDeadline>,
    lock_deadline_final_announced: bool,
    retry_at_ms: u64,
    retry_delay_ms: u64,
    revoke_reason: Option<RevokeReason>,
    preserved_outcome: Option<u32>,
    cleanup_uncertain: bool,
    late_lock_announced: bool,
    retired: bool,
}

impl AdditionFlow {
    fn new(ticket: u64, painted: bool, deadline_ms: u64, now_ms: u64) -> Self {
        Self {
            ticket,
            phase: Phase::Capacity,
            action: VAULT_ADDITION_ACTION_CHECK_CAPACITY,
            revision: 1,
            unacked: true,
            resend: false,
            outcome: VAULT_ADDITION_OUTCOME_NONE,
            now_ms,
            painted,
            transfer_started: false,
            deadline_ms,
            lock_deadline: None,
            lock_deadline_final_announced: false,
            retry_at_ms: 0,
            retry_delay_ms: RETRY_FIRST_MS,
            revoke_reason: None,
            preserved_outcome: None,
            cleanup_uncertain: false,
            late_lock_announced: false,
            retired: false,
        }
    }

    fn active(&self) -> bool {
        !self.phase.terminal()
    }

    fn pending_effect(&self) -> bool {
        !self.retired && (self.unacked || self.resend)
    }

    fn bump(&mut self) {
        self.revision = self.revision.saturating_add(1).max(1);
        self.unacked = true;
        self.resend = false;
    }

    fn wake(&self, now_ms: u64) -> Option<u64> {
        if self.phase.terminal() {
            return None;
        }
        let mut earliest: Option<u64> = None;
        fn consider(earliest: &mut Option<u64>, target: u64, now_ms: u64) {
            let wait = target.saturating_sub(now_ms).max(1);
            *earliest = Some(earliest.map_or(wait, |current| current.min(wait)));
        }
        if matches!(self.phase, Phase::Capacity | Phase::Transferring) {
            consider(&mut earliest, self.deadline_ms, now_ms);
        }
        if self.retry_at_ms > 0 {
            consider(&mut earliest, self.retry_at_ms, now_ms);
        }
        if let Some(lock_deadline) = self.lock_deadline {
            let due = lock_deadline.due_ms();
            if now_ms < due {
                consider(&mut earliest, due, now_ms);
            }
        }
        earliest
    }

    fn snapshot(&self) -> VaultAdditionSnapshot {
        let mut flags = 0;
        if self.painted {
            flags |= VAULT_ADDITION_FLAG_PAINTED;
        }
        if self.cleanup_uncertain {
            flags |= VAULT_ADDITION_FLAG_CLEANUP_UNCERTAIN;
        }
        if self.phase == Phase::Locking {
            flags |= VAULT_ADDITION_FLAG_LOCK_OWED;
        }
        if self.retired {
            flags |= VAULT_ADDITION_FLAG_RETIRED;
        }
        VaultAdditionSnapshot {
            ticket: self.ticket,
            phase: self.phase.public(),
            action: self.action,
            revision: self.revision,
            outcome: self.outcome,
            flags,
            reserved: 0,
            retry_delay_ms: self.retry_remaining(),
        }
    }

    fn retry_remaining(&self) -> u64 {
        if self.active() && !self.retired && self.retry_at_ms > self.now_ms {
            self.retry_at_ms - self.now_ms
        } else {
            0
        }
    }

    fn set_terminal(&mut self, phase: Phase, outcome: u32) {
        self.retry_at_ms = 0;
        self.retry_delay_ms = RETRY_FIRST_MS;
        self.lock_deadline = None;
        self.lock_deadline_final_announced = false;
        self.late_lock_announced = false;
        self.phase = phase;
        self.outcome = outcome;
        self.action = VAULT_ADDITION_ACTION_RETIRE;
        self.bump();
    }

    fn enter_locking(&mut self, outcome: u32, now_ms: u64) {
        if self.preserved_outcome.is_none() {
            self.preserved_outcome = Some(outcome);
        }
        if self.lock_deadline.is_none() {
            self.lock_deadline = now_ms
                .checked_add(ACTION_TIMEOUT_MS)
                .map(|base_ms| CleanupDeadline::new(now_ms, base_ms));
        }
        self.retry_at_ms = 0;
        self.retry_delay_ms = RETRY_FIRST_MS;
        self.late_lock_announced = false;
        self.lock_deadline_final_announced = false;
        self.phase = Phase::Locking;
        self.action = VAULT_ADDITION_ACTION_LOCK;
        self.bump();
    }

    fn revoke(&mut self, reason: RevokeReason, now_ms: u64) {
        if self.revoke_reason.is_none() {
            self.revoke_reason = Some(reason);
        }
        if self.phase == Phase::Locked && self.pending_effect() {
            // The session Lock already removes the transferred permission. Any
            // other leave must lock the selection itself.
            if reason == RevokeReason::Lock {
                self.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_INACTIVE);
                return;
            }
            self.preserved_outcome = Some(reason.outcome());
            self.outcome = reason.outcome();
            if self.lock_deadline.is_none() {
                self.lock_deadline = now_ms
                    .checked_add(ACTION_TIMEOUT_MS)
                    .map(|base_ms| CleanupDeadline::new(now_ms, base_ms));
            }
            self.retry_at_ms = 0;
            self.retry_delay_ms = RETRY_FIRST_MS;
            self.late_lock_announced = false;
            self.lock_deadline_final_announced = false;
            self.phase = Phase::Locking;
            self.action = VAULT_ADDITION_ACTION_LOCK;
            self.bump();
            return;
        }
        if !self.active() || self.retired || self.phase == Phase::Locking {
            return;
        }
        // A session Lock owns selection invalidation in the same drain; the
        // addition owner only reports its inactive terminal and lets Lock wait
        // for the registered ticket's cleanup. Background inside a grace
        // period, user cancel and detach have no session Lock, so they lock
        // the transferred permission themselves after a transfer started.
        if reason == RevokeReason::Lock {
            self.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_INACTIVE);
        } else if self.transfer_started {
            self.enter_locking(reason.outcome(), now_ms);
        } else if reason == RevokeReason::User {
            self.set_terminal(Phase::Cancelled, VAULT_ADDITION_OUTCOME_CANCELLED);
        } else {
            self.set_terminal(Phase::Failed, reason.outcome());
        }
    }

    fn schedule_retry(&mut self, now_ms: u64) {
        let delay = self.retry_delay_ms.clamp(RETRY_FIRST_MS, RETRY_MAX_MS);
        self.retry_delay_ms = delay.saturating_mul(2).min(RETRY_MAX_MS);
        self.now_ms = now_ms;
        self.retry_at_ms = now_ms.saturating_add(delay);
        self.action = match self.phase {
            Phase::Transferring => VAULT_ADDITION_ACTION_TRANSFER,
            Phase::Locking => VAULT_ADDITION_ACTION_LOCK,
            _ => self.action,
        };
        self.bump();
    }

    fn current_reply(&self) -> u32 {
        if self.phase.terminal() {
            self.outcome
        } else if self.phase == Phase::Locking {
            self.preserved_outcome
                .unwrap_or(VAULT_ADDITION_OUTCOME_NONE)
        } else {
            VAULT_ADDITION_OUTCOME_NONE
        }
    }
}

#[derive(Default)]
pub(crate) struct AdditionFlows {
    flow: Option<AdditionFlow>,
}

impl AdditionFlows {
    pub(crate) fn active(&self) -> bool {
        self.flow.as_ref().is_some_and(AdditionFlow::active)
    }

    pub(super) fn pending_effect(&self) -> bool {
        self.flow.as_ref().is_some_and(AdditionFlow::pending_effect)
    }

    pub(super) fn wake(&self, now_ms: u64) -> Option<u64> {
        self.flow.as_ref().and_then(|flow| flow.wake(now_ms))
    }

    pub(super) fn observe(&mut self, event: AutoLockEvent, now_ms: u64, lock: bool) {
        let Some(flow) = self.flow.as_mut() else {
            return;
        };
        if flow.retired {
            return;
        }
        let reason = match event {
            AutoLockEvent::LockNow => Some(RevokeReason::Lock),
            AutoLockEvent::Background if lock => Some(RevokeReason::Lock),
            AutoLockEvent::Background => Some(RevokeReason::Background),
            _ if lock => Some(RevokeReason::Lock),
            _ => None,
        };
        let Some(reason) = reason else {
            return;
        };
        flow.now_ms = now_ms;
        if flow.phase == Phase::Locked {
            if flow.pending_effect() {
                flow.revoke(reason, now_ms);
            }
        } else if flow.active() {
            flow.revoke(reason, now_ms);
        }
    }

    #[cfg(any(test, target_os = "android"))]
    pub(super) fn undelivered(&mut self) {
        if let Some(flow) = self.flow.as_mut()
            && flow.active()
            && !flow.retired
        {
            flow.resend = true;
        }
    }
}

fn refused_result(reply: u32) -> VaultLifecycleResult {
    VaultLifecycleResult {
        status: VaultNativeStatus::Ok,
        reply,
        ..VaultLifecycleResult::new(0, 0)
    }
}

fn invalid_result() -> VaultLifecycleResult {
    VaultLifecycleResult {
        status: VaultNativeStatus::InvalidInput,
        reply: VAULT_ADDITION_OUTCOME_INVALID_REQUEST,
        ..VaultLifecycleResult::new(0, 0)
    }
}

fn result_for(flow: &AdditionFlow, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    VaultLifecycleResult {
        status: VaultNativeStatus::Ok,
        effects: 0,
        dirty_owners: if flow.pending_effect() {
            crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION
        } else {
            0
        },
        reply,
        flags: 0,
        ticket: flow.ticket,
        wake_ms: flow.wake(now_ms).unwrap_or(0),
    }
}

fn guarded<F>(now_ms: u64, body: F) -> VaultLifecycleResult
where
    F: FnOnce() -> VaultLifecycleResult,
{
    let result = match catch_unwind(AssertUnwindSafe(body)) {
        Ok(result) => result,
        Err(_) => {
            if !cleanup_if_poisoned()
                && let Ok(mut owner) = healthy_lock()
            {
                owner.flows.addition.flow = None;
                owner.lifecycle.session_control.report_cleanup_fault();
            }
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        }
    };
    passphrase_account::merge_direct_result(now_ms, result)
}

pub(super) fn observe(owner: &mut ViewingOwner, event: AutoLockEvent, now_ms: u64, lock: bool) {
    owner.flows.addition.observe(event, now_ms, lock);
}

pub(super) fn detached_locked(owner: &mut crate::viewing_api::ViewingOwner, now_ms: u64) -> bool {
    let Some(flow) = owner.flows.addition.flow.as_mut() else {
        return false;
    };
    flow.now_ms = now_ms;
    if !flow.retired && (flow.active() || flow.phase == Phase::Locked && flow.pending_effect()) {
        flow.revoke(RevokeReason::Destroy, now_ms);
    }
    flow.pending_effect()
}

pub(super) fn follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    let ViewingOwner {
        flows: crate::viewing_api::FlowOwners { addition, .. },
        ..
    } = owner;
    let Some(flow) = addition.flow.as_mut() else {
        return;
    };
    if flow.active() && !flow.retired {
        flow.now_ms = now_ms;
        let lock_deadline_due = flow.phase == Phase::Locking
            && flow
                .lock_deadline
                .as_ref()
                .is_some_and(|deadline| deadline.due(now_ms));
        if matches!(flow.phase, Phase::Capacity | Phase::Transferring) && now_ms >= flow.deadline_ms
        {
            flow.revoke(RevokeReason::Expired, now_ms);
        } else if lock_deadline_due {
            if !flow.late_lock_announced {
                // Ask native for the one post-deadline lock attempt. Only that
                // command's unsettled answer proves cleanup uncertain.
                flow.late_lock_announced = true;
                flow.retry_at_ms = 0;
                flow.action = VAULT_ADDITION_ACTION_LOCK;
                flow.bump();
            } else if flow
                .lock_deadline
                .as_ref()
                .is_some_and(CleanupDeadline::in_grace)
                && !flow.lock_deadline_final_announced
            {
                flow.lock_deadline_final_announced = true;
                flow.retry_at_ms = 0;
                flow.action = VAULT_ADDITION_ACTION_LOCK;
                flow.bump();
            }
        } else if flow.retry_at_ms > 0 && now_ms >= flow.retry_at_ms {
            flow.retry_at_ms = 0;
            flow.action = match flow.phase {
                Phase::Transferring => VAULT_ADDITION_ACTION_TRANSFER,
                Phase::Locking => VAULT_ADDITION_ACTION_LOCK,
                _ => flow.action,
            };
            flow.bump();
        }
    }
    merge_owner_result(owner, now_ms, result);
}

pub(super) fn work_ended(owner: &mut ViewingOwner, ticket: u64) {
    let now_ms = {
        let Some(flow) = owner.flows.addition.flow.as_mut() else {
            return;
        };
        if flow.ticket != ticket {
            return;
        }
        flow.retired = true;
        if flow.phase.terminal() {
            owner.flows.addition.flow = None;
            return;
        }
        if !flow.transfer_started {
            // Capacity only read the document; no selection permission moved.
            owner.flows.addition.flow = None;
            return;
        }
        flow.now_ms
    };
    // Ending the registered ticket after the transfer started cannot prove
    // that the transferred permission or lock settled.
    owner.lifecycle.session_control.report_cleanup_fault();
    let Some(flow) = owner.flows.addition.flow.as_mut() else {
        return;
    };
    if flow.ticket == ticket && flow.active() {
        flow.cleanup_uncertain = true;
        flow.now_ms = now_ms;
        flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN);
        flow.unacked = false;
        flow.resend = false;
    }
    owner.flows.addition.flow = None;
}

// ---------------------------------------------------------------------------
// C ABI.
// ---------------------------------------------------------------------------

/// Starts an addition hand-over on a live `VAULT_WORK_CREDENTIAL` ticket so
/// Lock waits for its completion and cleanup.
#[unsafe(no_mangle)]
pub extern "C" fn vault_addition_begin(
    ticket: u64,
    painted: u32,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || {
        if ticket == 0
            || painted > 1
            || facts & !KNOWN_FACTS != 0
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let mut owner = match healthy_lock() {
            Ok(value) => value,
            Err(_) => return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal),
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(deadline_ms) = now_ms.checked_add(ACTION_TIMEOUT_MS) else {
            return invalid_result();
        };
        if facts & VAULT_FACT_CLEANUP_FAULT != 0
            || owner.lifecycle.session_control.cleanup_faulted()
        {
            return refused_result(VAULT_ADDITION_OUTCOME_STORAGE);
        }
        match admission::decide_start(&owner, facts) {
            VAULT_ADMISSION_OK => {}
            VAULT_ADMISSION_STORAGE => return refused_result(VAULT_ADDITION_OUTCOME_STORAGE),
            VAULT_ADMISSION_INACTIVE => return refused_result(VAULT_ADDITION_OUTCOME_INACTIVE),
            _ => return refused_result(VAULT_ADDITION_OUTCOME_BUSY),
        }
        if !owner
            .lifecycle
            .private_work
            .live_kind(ticket, VAULT_WORK_CREDENTIAL)
        {
            return refused_result(VAULT_ADDITION_OUTCOME_STALE);
        }
        if owner.flows.addition.active()
            || owner.flows.passphrase_account.active()
            || owner.flows.operation.active()
            || owner.settings.biometric_settings.active()
            || owner.settings.presentation_write.active()
            || owner.flows.protected.slot_busy()
            || owner.selection.wallet_transition
            || owner.selection.wallet_addition.is_some()
        {
            return refused_result(VAULT_ADDITION_OUTCOME_BUSY);
        }
        if owner.selection.wallet.is_none() {
            return refused_result(VAULT_ADDITION_OUTCOME_STALE);
        }
        let flow = AdditionFlow::new(ticket, painted != 0, deadline_ms, now_ms);
        let result = result_for(&flow, VAULT_ADDITION_OUTCOME_NONE, now_ms);
        owner.flows.addition.flow = Some(flow);
        result
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_addition_snapshot(ticket: u64) -> VaultAdditionSnapshot {
    catch_unwind(|| {
        let Ok(owner) = healthy_lock() else {
            return VaultAdditionSnapshot::default();
        };
        owner
            .flows
            .addition
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket && ticket != 0)
            .map(AdditionFlow::snapshot)
            .unwrap_or_default()
    })
    .unwrap_or_default()
}

fn settle_after_transfer(
    flow: &mut AdditionFlow,
    reply: u32,
    live: bool,
    revoke_reason: Option<RevokeReason>,
    now_ms: u64,
) {
    if !live || revoke_reason.is_some() {
        let reason = revoke_reason.unwrap_or(RevokeReason::Lock);
        if flow.phase == Phase::Transferring {
            if flow.transfer_started || reply == REPLY_OK {
                flow.enter_locking(reason.outcome(), now_ms);
            } else if reason == RevokeReason::User {
                flow.set_terminal(Phase::Cancelled, VAULT_ADDITION_OUTCOME_CANCELLED);
            } else {
                flow.set_terminal(Phase::Failed, reason.outcome());
            }
        }
        return;
    }
    if now_ms >= flow.deadline_ms {
        flow.enter_locking(VAULT_ADDITION_OUTCOME_STORAGE, now_ms);
        return;
    }
    match reply {
        REPLY_OK => flow.set_terminal(Phase::Locked, VAULT_ADDITION_OUTCOME_LOCKED),
        REPLY_PENDING => flow.schedule_retry(now_ms),
        REPLY_STALE => flow.enter_locking(VAULT_ADDITION_OUTCOME_STALE, now_ms),
        _ => flow.enter_locking(VAULT_ADDITION_OUTCOME_STORAGE, now_ms),
    }
}

/// Worker step executing command 16 (capacity), command 17 (transfer), or the
/// real lock command 6 after failure, stale state or revocation. Pending
/// replies return without blocking: native wakes at `wake_ms` and calls the
/// new revision instead of polling.
#[unsafe(no_mangle)]
pub extern "C" fn vault_addition_step(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || {
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let phase = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let now_ms = owner.observe_clock(now_ms);
            let ViewingOwner {
                lifecycle:
                    crate::viewing_api::SessionLifecycle {
                        private_work,
                        session_control,
                        ..
                    },
                flows: crate::viewing_api::FlowOwners { addition, .. },
                ..
            } = &mut *owner;
            let live = private_work.live(ticket);
            let Some(flow) = addition.flow.as_mut().filter(|flow| flow.ticket == ticket) else {
                return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.phase.terminal() {
                return result_for(flow, flow.outcome, now_ms);
            }
            if flow.revision != revision {
                return result_for(flow, VAULT_ADDITION_OUTCOME_STALE, now_ms);
            }
            let lock_deadline_due = flow.phase == Phase::Locking
                && flow
                    .lock_deadline
                    .as_ref()
                    .is_some_and(|deadline| deadline.due(now_ms));
            if lock_deadline_due {
                // This step is the single announced post-deadline attempt.
                flow.late_lock_announced = true;
                flow.retry_at_ms = 0;
            } else if flow.retry_at_ms > 0 && now_ms < flow.retry_at_ms {
                return result_for(flow, VAULT_ADDITION_OUTCOME_NONE, now_ms);
            }
            if flow.retired {
                flow.cleanup_uncertain = true;
                session_control.report_cleanup_fault();
                flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN);
                return result_for(flow, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN, now_ms);
            }
            match flow.phase {
                Phase::Capacity | Phase::Transferring => {
                    if !live || flow.revoke_reason.is_some() {
                        let reason = flow.revoke_reason.unwrap_or(RevokeReason::Lock);
                        if matches!(flow.phase, Phase::Transferring) && flow.transfer_started {
                            flow.enter_locking(reason.outcome(), now_ms);
                        } else if reason == RevokeReason::User {
                            flow.set_terminal(Phase::Cancelled, VAULT_ADDITION_OUTCOME_CANCELLED);
                        } else {
                            flow.set_terminal(Phase::Failed, reason.outcome());
                        }
                        return result_for(flow, flow.current_reply(), now_ms);
                    }
                    if now_ms >= flow.deadline_ms {
                        if flow.phase == Phase::Transferring {
                            flow.enter_locking(VAULT_ADDITION_OUTCOME_STORAGE, now_ms);
                            return result_for(flow, VAULT_ADDITION_OUTCOME_STORAGE, now_ms);
                        }
                        flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_STORAGE);
                        return result_for(flow, VAULT_ADDITION_OUTCOME_STORAGE, now_ms);
                    }
                    if flow.phase == Phase::Transferring {
                        flow.transfer_started = true;
                    }
                }
                Phase::Locking => {}
                _ => unreachable!("terminal phases return above"),
            }
            flow.phase
        };

        // Wallet commands run off the Viewing lock while a worker claim keeps
        // Lock/drain accounting behind the real command body.
        match phase {
            Phase::Capacity => {
                let _worker = crate::wallet_api::Worker::begin();
                let reply = steps::capacity();
                drop(_worker);
                {
                    let Ok(mut owner) = healthy_lock() else {
                        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                    };
                    let now_ms = owner.observe_clock(now_ms);
                    let ViewingOwner {
                        lifecycle:
                            crate::viewing_api::SessionLifecycle {
                                private_work,
                                session_control,
                                ..
                            },
                        flows: crate::viewing_api::FlowOwners { addition, .. },
                        ..
                    } = &mut *owner;
                    let live = private_work.live(ticket);
                    let Some(flow) = addition.flow.as_mut().filter(|flow| flow.ticket == ticket)
                    else {
                        return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
                    };
                    flow.now_ms = now_ms;
                    if flow.phase != Phase::Capacity || flow.revision != revision {
                        return result_for(flow, flow.current_reply(), now_ms);
                    }
                    if flow.retired || !live || flow.revoke_reason.is_some() {
                        let reason = flow.revoke_reason.unwrap_or(RevokeReason::Lock);
                        flow.cleanup_uncertain = flow.retired || reason == RevokeReason::Expired;
                        if flow.cleanup_uncertain {
                            session_control.report_cleanup_fault();
                        }
                        if reason == RevokeReason::User && !flow.retired {
                            flow.set_terminal(Phase::Cancelled, VAULT_ADDITION_OUTCOME_CANCELLED);
                        } else {
                            flow.set_terminal(Phase::Failed, reason.outcome());
                        }
                        return result_for(flow, flow.current_reply(), now_ms);
                    }
                    if now_ms >= flow.deadline_ms {
                        flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_STORAGE);
                        return result_for(flow, VAULT_ADDITION_OUTCOME_STORAGE, now_ms);
                    }
                    let valid_hint = reply.code == REPLY_OK
                        && reply.extra.len() == 1
                        && (reply.extra[0] == 0 || reply.extra[0] == 1);
                    if !valid_hint {
                        flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_STORAGE);
                        result_for(flow, VAULT_ADDITION_OUTCOME_STORAGE, now_ms)
                    } else if reply.extra[0] == 1 {
                        flow.set_terminal(Phase::Full, VAULT_ADDITION_OUTCOME_FULL);
                        result_for(flow, VAULT_ADDITION_OUTCOME_FULL, now_ms)
                    } else {
                        flow.phase = Phase::Transferring;
                        flow.action = VAULT_ADDITION_ACTION_TRANSFER;
                        flow.deadline_ms = now_ms.saturating_add(ACTION_TIMEOUT_MS);
                        flow.retry_at_ms = 0;
                        flow.retry_delay_ms = RETRY_FIRST_MS;
                        flow.bump();
                        result_for(flow, VAULT_ADDITION_OUTCOME_NONE, now_ms)
                    }
                }
            }
            Phase::Transferring => {
                let _worker = crate::wallet_api::Worker::begin();
                let reply = steps::begin_addition();
                drop(_worker);
                {
                    let Ok(mut owner) = healthy_lock() else {
                        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                    };
                    let now_ms = owner.observe_clock(now_ms);
                    let ViewingOwner {
                        lifecycle: crate::viewing_api::SessionLifecycle { private_work, .. },
                        flows: crate::viewing_api::FlowOwners { addition, .. },
                        ..
                    } = &mut *owner;
                    let live = private_work.live(ticket);
                    let Some(flow) = addition.flow.as_mut().filter(|flow| flow.ticket == ticket)
                    else {
                        return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
                    };
                    flow.now_ms = now_ms;
                    if flow.revoke_reason.is_some() && flow.phase == Phase::Locking {
                        return result_for(flow, flow.current_reply(), now_ms);
                    }
                    if flow.phase != Phase::Transferring || flow.revision != revision {
                        return result_for(flow, flow.current_reply(), now_ms);
                    }
                    settle_after_transfer(flow, reply.code, live, flow.revoke_reason, now_ms);
                    result_for(flow, flow.current_reply(), now_ms)
                }
            }
            Phase::Locking => {
                // Generic lock joins the running drain; a self-held worker
                // claim would keep invalidation pending until the deadline.
                #[cfg(test)]
                if let Some(hook) = BEFORE_LOCK_STEP.lock().unwrap().take() {
                    hook();
                }
                let reply = steps::lock();
                {
                    let Ok(mut owner) = healthy_lock() else {
                        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                    };
                    let now_ms = owner.observe_clock(now_ms);
                    let ViewingOwner {
                        lifecycle:
                            crate::viewing_api::SessionLifecycle {
                                session_control, ..
                            },
                        flows: crate::viewing_api::FlowOwners { addition, .. },
                        ..
                    } = &mut *owner;
                    let Some(flow) = addition.flow.as_mut().filter(|flow| flow.ticket == ticket)
                    else {
                        return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
                    };
                    flow.now_ms = now_ms;
                    if flow.phase != Phase::Locking || flow.revision != revision {
                        return result_for(flow, flow.current_reply(), now_ms);
                    }
                    match reply.code {
                        REPLY_OK => {
                            let outcome = flow
                                .preserved_outcome
                                .unwrap_or(VAULT_ADDITION_OUTCOME_STORAGE);
                            let terminal = if outcome == VAULT_ADDITION_OUTCOME_CANCELLED {
                                Phase::Cancelled
                            } else {
                                Phase::Failed
                            };
                            flow.set_terminal(terminal, outcome);
                            result_for(flow, outcome, now_ms)
                        }
                        REPLY_PENDING => {
                            let ended = flow
                                .lock_deadline
                                .as_mut()
                                .is_some_and(|deadline| deadline.pending(now_ms));
                            if ended {
                                flow.cleanup_uncertain = true;
                                flow.outcome = VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN;
                                session_control.report_cleanup_fault();
                                flow.set_terminal(
                                    Phase::Failed,
                                    VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN,
                                );
                                result_for(flow, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN, now_ms)
                            } else {
                                flow.schedule_retry(now_ms);
                                result_for(flow, VAULT_ADDITION_OUTCOME_NONE, now_ms)
                            }
                        }
                        _ => {
                            flow.cleanup_uncertain = true;
                            session_control.report_cleanup_fault();
                            flow.set_terminal(
                                Phase::Failed,
                                VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN,
                            );
                            result_for(flow, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN, now_ms)
                        }
                    }
                }
            }
            _ => refused_result(VAULT_ADDITION_OUTCOME_ABSENT),
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_addition_cancel(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    }
    guarded(now_ms, || {
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let Ok(mut owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner
            .flows
            .addition
            .flow
            .as_mut()
            .filter(|flow| flow.ticket == ticket)
        else {
            return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if flow.phase.terminal() {
            return result_for(flow, flow.outcome, now_ms);
        }
        flow.revoke(RevokeReason::User, now_ms);
        result_for(flow, flow.current_reply(), now_ms)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_addition_ack(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(|| {
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let result = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let now_ms = owner.observe_clock(now_ms);
            let Some(flow) = owner
                .flows
                .addition
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket && ticket != 0)
            else {
                return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
            };
            if flow.revision == revision {
                flow.unacked = false;
                flow.resend = false;
            }
            flow.now_ms = now_ms;
            result_for(flow, VAULT_ADDITION_OUTCOME_NONE, now_ms)
        };
        passphrase_account::merge_direct_result(now_ms, result)
    })
    .unwrap_or_else(|_| {
        if !cleanup_if_poisoned()
            && let Ok(mut owner) = healthy_lock()
        {
            owner.flows.addition.flow = None;
            owner.lifecycle.session_control.report_cleanup_fault();
        }
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_addition_effects_done(
    ticket: u64,
    revision: u32,
    facts: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    }
    guarded(now_ms, || {
        if ticket == 0
            || facts & !KNOWN_FACTS != 0
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let fault = facts & VAULT_FACT_CLEANUP_FAULT != 0;
        let Ok(mut owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let ViewingOwner {
            lifecycle:
                crate::viewing_api::SessionLifecycle {
                    session_control, ..
                },
            flows: crate::viewing_api::FlowOwners { addition, .. },
            ..
        } = &mut *owner;
        let Some(flow) = addition.flow.as_mut().filter(|flow| flow.ticket == ticket) else {
            return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if flow.revision != revision {
            return result_for(flow, VAULT_ADDITION_OUTCOME_STALE, now_ms);
        }
        if fault {
            flow.cleanup_uncertain = true;
            session_control.report_cleanup_fault();
            flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN);
            result_for(flow, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN, now_ms)
        } else if flow.phase.terminal() {
            flow.unacked = false;
            flow.resend = false;
            result_for(flow, flow.outcome, now_ms)
        } else {
            result_for(flow, VAULT_ADDITION_OUTCOME_STALE, now_ms)
        }
    })
}

#[cfg(test)]
mod tests;
