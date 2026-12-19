//! Wallet-addition hand-over owner (commands 16 and 17).
//!
//! Runs on a registered `VAULT_WORK_CREDENTIAL` ticket so Lock waits for the
//! transfer and its exact cleanup before answering. Checks capacity (command
//! 16), drains selection transfer (command 17) by wake instead of polling, and
//! locks the selection after failure, stale state, or post-start revocation.
//!
//! Additive ABI: reuses S5a's `LIFECYCLE_EFFECT_SETUP_CHANGED` (bit 31) and
//! its snapshot/ack pattern. No new effect bit and no new lifecycle event.

use super::{
    admission::*, auto_lock::AutoLockEvent, lifecycle::*, private_work::VAULT_WORK_CREDENTIAL,
    setup_flow::LIFECYCLE_EFFECT_SETUP_CHANGED, wallet_selection as selection, *,
};
use crate::VaultNativeStatus;
use vault_store::multi_wallet::VaultDocument;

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
pub const VAULT_ADDITION_OUTCOME_EXPIRED: u32 = 6;
pub const VAULT_ADDITION_OUTCOME_STALE: u32 = 7;
pub const VAULT_ADDITION_OUTCOME_STORAGE: u32 = 8;
pub const VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN: u32 = 9;
pub const VAULT_ADDITION_OUTCOME_ABSENT: u32 = 10;
pub const VAULT_ADDITION_OUTCOME_INVALID_REQUEST: u32 = 11;

pub const VAULT_ADDITION_FLAG_PAINTED: u32 = 1;
pub const VAULT_ADDITION_FLAG_CLEANUP_UNCERTAIN: u32 = 2;
pub const VAULT_ADDITION_FLAG_LOCK_OWED: u32 = 4;
pub const VAULT_ADDITION_FLAG_RETIRED: u32 = 8;

const ACTION_TIMEOUT_MS: u64 = 120_000;
const RETRY_FIRST_MS: u64 = 10;
const RETRY_MAX_MS: u64 = 1_000;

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
            Self::Expired => VAULT_ADDITION_OUTCOME_EXPIRED,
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
    painted: bool,
    transfer_started: bool,
    deadline_ms: u64,
    lock_deadline_ms: Option<u64>,
    retry_at_ms: u64,
    retry_delay_ms: u64,
    revoke_reason: Option<RevokeReason>,
    preserved_outcome: Option<u32>,
    cleanup_uncertain: bool,
    retired: bool,
}

impl AdditionFlow {
    fn new(ticket: u64, painted: bool, deadline_ms: u64) -> Self {
        Self {
            ticket,
            phase: Phase::Capacity,
            action: VAULT_ADDITION_ACTION_CHECK_CAPACITY,
            revision: 1,
            unacked: true,
            resend: false,
            outcome: VAULT_ADDITION_OUTCOME_NONE,
            painted,
            transfer_started: false,
            deadline_ms,
            lock_deadline_ms: None,
            retry_at_ms: 0,
            retry_delay_ms: RETRY_FIRST_MS,
            revoke_reason: None,
            preserved_outcome: None,
            cleanup_uncertain: false,
            retired: false,
        }
    }

    fn active(&self) -> bool {
        !self.phase.terminal()
    }

    fn pending_effect(&self) -> bool {
        self.unacked || self.resend
    }

    fn bump(&mut self) {
        self.revision = self.revision.saturating_add(1).max(1);
        self.unacked = true;
    }

    fn wake(&self, now_ms: u64) -> Option<u64> {
        if self.phase.terminal() {
            return None;
        }
        let mut earliest: Option<u64> = None;
        let mut consider = |target: u64| {
            let wait = target.saturating_sub(now_ms).max(1);
            earliest = Some(earliest.map_or(wait, |current| current.min(wait)));
        };
        if matches!(self.phase, Phase::Capacity | Phase::Transferring) {
            consider(self.deadline_ms);
        }
        if self.retry_at_ms > 0 {
            consider(self.retry_at_ms);
        }
        if let Some(lock_deadline) = self.lock_deadline_ms {
            consider(lock_deadline);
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
        }
    }

    fn set_terminal(&mut self, phase: Phase, outcome: u32) {
        self.retry_at_ms = 0;
        self.retry_delay_ms = RETRY_FIRST_MS;
        self.lock_deadline_ms = None;
        self.phase = phase;
        self.outcome = outcome;
        self.action = VAULT_ADDITION_ACTION_RETIRE;
        self.bump();
    }

    fn enter_locking(&mut self, outcome: u32, now_ms: u64) {
        if self.preserved_outcome.is_none() {
            self.preserved_outcome = Some(outcome);
        }
        if self.lock_deadline_ms.is_none() {
            self.lock_deadline_ms = now_ms.checked_add(ACTION_TIMEOUT_MS);
        }
        self.retry_at_ms = 0;
        self.retry_delay_ms = RETRY_FIRST_MS;
        self.phase = Phase::Locking;
        self.action = VAULT_ADDITION_ACTION_LOCK;
        self.bump();
    }

    fn revoke(&mut self, reason: RevokeReason, now_ms: u64) {
        if self.revoke_reason.is_none() {
            self.revoke_reason = Some(reason);
        }
        if !self.active() || self.phase == Phase::Locking {
            return;
        }
        if self.transfer_started {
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
        self.retry_at_ms = now_ms.saturating_add(delay);
        self.action = match self.phase {
            Phase::Transferring => VAULT_ADDITION_ACTION_TRANSFER,
            Phase::Locking => VAULT_ADDITION_ACTION_LOCK,
            _ => self.action,
        };
        self.bump();
    }
}

#[derive(Default)]
pub(crate) struct AdditionFlows {
    flow: Option<AdditionFlow>,
}

impl AdditionFlows {
    pub(super) fn active(&self) -> bool {
        self.flow.as_ref().is_some_and(AdditionFlow::active)
    }

    pub(super) fn pending_effect(&self) -> bool {
        self.flow
            .as_ref()
            .is_some_and(AdditionFlow::pending_effect)
    }

    pub(super) fn wake(&self, now_ms: u64) -> Option<u64> {
        self.flow.as_ref().and_then(|flow| flow.wake(now_ms))
    }

    pub(super) fn observe(&mut self, event: AutoLockEvent, now_ms: u64, lock: bool) {
        let Some(flow) = self.flow.as_mut() else {
            return;
        };
        if !flow.active() {
            return;
        }
        let reason = match event {
            AutoLockEvent::LockNow => Some(RevokeReason::Lock),
            AutoLockEvent::Background => Some(RevokeReason::Background),
            AutoLockEvent::Inactive if lock => Some(RevokeReason::Lock),
            _ => None,
        };
        if let Some(reason) = reason {
            flow.revoke(reason, now_ms);
        }
    }

    #[cfg(any(test, target_os = "android"))]
    pub(super) fn undelivered(&mut self) {
        if let Some(flow) = self.flow.as_mut()
            && flow.active()
        {
            flow.resend = true;
        }
    }

    pub(super) fn work_ended(&mut self, ticket: u64) {
        if let Some(flow) = self.flow.as_mut()
            && flow.ticket == ticket
        {
            flow.retired = true;
            if flow.phase.terminal() {
                self.flow = None;
            }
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
        effects: if flow.pending_effect() {
            LIFECYCLE_EFFECT_SETUP_CHANGED
        } else {
            0
        },
        reply,
        flags: 0,
        ticket: flow.ticket,
        wake_ms: flow.wake(now_ms).unwrap_or(0),
    }
}

pub(super) fn observe(owner: &mut ViewingOwner, event: AutoLockEvent, now_ms: u64, lock: bool) {
    owner.addition.observe(event, now_ms, lock);
}

pub(super) fn detached(now_ms: u64) -> bool {
    let Ok(mut owner) = healthy_lock() else {
        return false;
    };
    let Some(flow) = owner.addition.flow.as_mut() else {
        return false;
    };
    if flow.active() {
        flow.revoke(RevokeReason::Destroy, now_ms);
    }
    flow.pending_effect()
}

pub(super) fn follow(now_ms: u64, result: &mut VaultLifecycleResult) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    let ViewingOwner {
        addition,
        session_control,
        ..
    } = &mut *owner;
    let Some(flow) = addition.flow.as_mut() else {
        return;
    };
    if flow.active() {
        if matches!(flow.phase, Phase::Capacity | Phase::Transferring) && now_ms >= flow.deadline_ms
        {
            flow.revoke(RevokeReason::Expired, now_ms);
        } else if flow.phase == Phase::Locking
            && flow
                .lock_deadline_ms
                .is_some_and(|deadline| now_ms >= deadline)
        {
            flow.cleanup_uncertain = true;
            session_control.report_cleanup_fault();
            flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN);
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
    if flow.pending_effect() {
        result.effects |= LIFECYCLE_EFFECT_SETUP_CHANGED;
    }
    if let Some(wake) = flow.wake(now_ms) {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
}

pub(super) fn work_ended(owner: &mut ViewingOwner, ticket: u64) {
    owner.addition.work_ended(ticket);
}

fn check_capacity_command_16() -> Result<bool, VaultNativeStatus> {
    let document = match crate::storage::with_wallet(|files| files.document()) {
        Ok(Some(document)) => document,
        Ok(None) => return Ok(false),
        Err(_) => return Err(VaultNativeStatus::Internal),
    };
    VaultDocument::capacity_reached_hint(&document[..]).map_err(|_| VaultNativeStatus::Internal)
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
    catch_unwind(|| {
        if ticket == 0
            || painted > 1
            || facts & !KNOWN_FACTS != 0
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let Some(deadline_ms) = now_ms.checked_add(ACTION_TIMEOUT_MS) else {
            return invalid_result();
        };
        let mut owner = match healthy_lock() {
            Ok(value) => value,
            Err(_) => return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal),
        };
        match admission::decide_start(&owner, facts) {
            VAULT_ADMISSION_OK => {}
            VAULT_ADMISSION_STORAGE => return refused_result(VAULT_ADDITION_OUTCOME_STORAGE),
            VAULT_ADMISSION_INACTIVE => return refused_result(VAULT_ADDITION_OUTCOME_INACTIVE),
            _ => return refused_result(VAULT_ADDITION_OUTCOME_BUSY),
        }
        if !owner.private_work.live_kind(ticket, VAULT_WORK_CREDENTIAL) {
            return refused_result(VAULT_ADDITION_OUTCOME_STALE);
        }
        if owner.addition.active() || owner.wallet_transition || owner.wallet_addition.is_some() {
            return refused_result(VAULT_ADDITION_OUTCOME_BUSY);
        }
        if owner.wallet.is_none() {
            return refused_result(VAULT_ADDITION_OUTCOME_STALE);
        }
        let flow = AdditionFlow::new(ticket, painted != 0, deadline_ms);
        let result = result_for(&flow, VAULT_ADDITION_OUTCOME_NONE, now_ms);
        owner.addition.flow = Some(flow);
        result
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_addition_snapshot(ticket: u64) -> VaultAdditionSnapshot {
    catch_unwind(|| {
        let Ok(owner) = healthy_lock() else {
            return VaultAdditionSnapshot::default();
        };
        owner
            .addition
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket && ticket != 0)
            .map(AdditionFlow::snapshot)
            .unwrap_or_default()
    })
    .unwrap_or_default()
}

/// Worker step executing command 16 (capacity), command 17 (transfer), or
/// lock-after-failure-or-stale without polling loops.
#[unsafe(no_mangle)]
pub extern "C" fn vault_addition_step(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let phase = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let ViewingOwner {
                addition,
                private_work,
                session_control,
                ..
            } = &mut *owner;
            let live = private_work.live(ticket);
            let Some(flow) = addition.flow.as_mut().filter(|flow| flow.ticket == ticket) else {
                return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
            };
            if flow.phase.terminal() {
                return result_for(flow, flow.outcome, now_ms);
            }
            if flow.revision != revision {
                return result_for(flow, VAULT_ADDITION_OUTCOME_STALE, now_ms);
            }
            if flow.retry_at_ms > 0 && now_ms < flow.retry_at_ms {
                return result_for(flow, VAULT_ADDITION_OUTCOME_NONE, now_ms);
            }
            if matches!(flow.phase, Phase::Capacity | Phase::Transferring) {
                if !live {
                    flow.revoke(RevokeReason::Lock, now_ms);
                    return result_for(flow, flow.outcome, now_ms);
                }
                if now_ms >= flow.deadline_ms {
                    flow.revoke(RevokeReason::Expired, now_ms);
                    return result_for(flow, flow.outcome, now_ms);
                }
            } else if flow.phase == Phase::Locking
                && flow
                    .lock_deadline_ms
                    .is_some_and(|deadline| now_ms >= deadline)
            {
                flow.cleanup_uncertain = true;
                session_control.report_cleanup_fault();
                flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN);
                return result_for(flow, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN, now_ms);
            }
            if flow.phase == Phase::Transferring {
                flow.transfer_started = true;
            }
            flow.phase
        };

        let _worker = crate::wallet_api::Worker::begin();
        match phase {
            Phase::Capacity => {
                let capacity = check_capacity_command_16();
                let Ok(mut owner) = healthy_lock() else {
                    return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                };
                let live = owner.private_work.live(ticket);
                let Some(flow) = owner
                    .addition
                    .flow
                    .as_mut()
                    .filter(|flow| flow.ticket == ticket)
                else {
                    return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
                };
                if flow.phase != Phase::Capacity || flow.revision != revision {
                    return result_for(flow, flow.outcome, now_ms);
                }
                if !live || flow.revoke_reason.is_some() {
                    let outcome = flow
                        .revoke_reason
                        .map_or(VAULT_ADDITION_OUTCOME_INACTIVE, RevokeReason::outcome);
                    let terminal = if flow.revoke_reason == Some(RevokeReason::User) {
                        Phase::Cancelled
                    } else {
                        Phase::Failed
                    };
                    flow.set_terminal(terminal, outcome);
                    return result_for(flow, outcome, now_ms);
                }
                if now_ms >= flow.deadline_ms {
                    flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_EXPIRED);
                    return result_for(flow, VAULT_ADDITION_OUTCOME_EXPIRED, now_ms);
                }
                match capacity {
                    Ok(true) => {
                        flow.set_terminal(Phase::Full, VAULT_ADDITION_OUTCOME_FULL);
                        result_for(flow, VAULT_ADDITION_OUTCOME_FULL, now_ms)
                    }
                    Ok(false) => {
                        flow.phase = Phase::Transferring;
                        flow.action = VAULT_ADDITION_ACTION_TRANSFER;
                        flow.bump();
                        result_for(flow, VAULT_ADDITION_OUTCOME_NONE, now_ms)
                    }
                    Err(_) => {
                        flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_STORAGE);
                        result_for(flow, VAULT_ADDITION_OUTCOME_STORAGE, now_ms)
                    }
                }
            }
            Phase::Transferring => {
                let transfer = selection::begin_addition();
                let Ok(mut owner) = healthy_lock() else {
                    return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                };
                let live = owner.private_work.live(ticket);
                let Some(flow) = owner
                    .addition
                    .flow
                    .as_mut()
                    .filter(|flow| flow.ticket == ticket)
                else {
                    return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
                };
                if flow.phase != Phase::Transferring || flow.revision != revision {
                    return result_for(flow, flow.outcome, now_ms);
                }
                match transfer {
                    Ok(false) => {
                        if !live || flow.revoke_reason.is_some() {
                            let outcome = flow
                                .revoke_reason
                                .map_or(VAULT_ADDITION_OUTCOME_INACTIVE, RevokeReason::outcome);
                            flow.enter_locking(outcome, now_ms);
                            return result_for(flow, outcome, now_ms);
                        }
                        if now_ms >= flow.deadline_ms {
                            flow.enter_locking(VAULT_ADDITION_OUTCOME_EXPIRED, now_ms);
                            return result_for(flow, VAULT_ADDITION_OUTCOME_EXPIRED, now_ms);
                        }
                        flow.schedule_retry(now_ms);
                        result_for(flow, VAULT_ADDITION_OUTCOME_NONE, now_ms)
                    }
                    Ok(true) => {
                        if !live || flow.revoke_reason.is_some() {
                            let outcome = flow
                                .revoke_reason
                                .map_or(VAULT_ADDITION_OUTCOME_INACTIVE, RevokeReason::outcome);
                            flow.enter_locking(outcome, now_ms);
                            return result_for(flow, outcome, now_ms);
                        }
                        if now_ms >= flow.deadline_ms {
                            flow.enter_locking(VAULT_ADDITION_OUTCOME_EXPIRED, now_ms);
                            return result_for(flow, VAULT_ADDITION_OUTCOME_EXPIRED, now_ms);
                        }
                        flow.set_terminal(Phase::Locked, VAULT_ADDITION_OUTCOME_LOCKED);
                        result_for(flow, VAULT_ADDITION_OUTCOME_LOCKED, now_ms)
                    }
                    Err(status) => {
                        let outcome = match status {
                            VaultNativeStatus::ViewingStale
                            | VaultNativeStatus::ViewingUnavailable => VAULT_ADDITION_OUTCOME_STALE,
                            VaultNativeStatus::Pending => VAULT_ADDITION_OUTCOME_BUSY,
                            _ => VAULT_ADDITION_OUTCOME_STORAGE,
                        };
                        flow.enter_locking(outcome, now_ms);
                        result_for(flow, outcome, now_ms)
                    }
                }
            }
            Phase::Locking => {
                let lock_status = selection::lock();
                let Ok(mut owner) = healthy_lock() else {
                    return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                };
                let ViewingOwner {
                    addition,
                    session_control,
                    ..
                } = &mut *owner;
                let Some(flow) = addition.flow.as_mut().filter(|flow| flow.ticket == ticket) else {
                    return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
                };
                if flow.phase != Phase::Locking || flow.revision != revision {
                    return result_for(flow, flow.outcome, now_ms);
                }
                match lock_status {
                    VaultNativeStatus::Ok => {
                        let outcome = flow
                            .preserved_outcome
                            .unwrap_or(VAULT_ADDITION_OUTCOME_STORAGE);
                        let phase = if outcome == VAULT_ADDITION_OUTCOME_CANCELLED {
                            Phase::Cancelled
                        } else {
                            Phase::Failed
                        };
                        flow.set_terminal(phase, outcome);
                        result_for(flow, outcome, now_ms)
                    }
                    VaultNativeStatus::Pending => {
                        if flow
                            .lock_deadline_ms
                            .is_some_and(|deadline| now_ms >= deadline)
                        {
                            flow.cleanup_uncertain = true;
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
                        flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN);
                        result_for(flow, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN, now_ms)
                    }
                }
            }
            _ => refused_result(VAULT_ADDITION_OUTCOME_ABSENT),
        }
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_addition_cancel(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    }
    catch_unwind(|| {
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let Ok(mut owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        let Some(flow) = owner
            .addition
            .flow
            .as_mut()
            .filter(|flow| flow.ticket == ticket)
        else {
            return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
        };
        flow.revoke(RevokeReason::User, now_ms);
        result_for(flow, flow.outcome, now_ms)
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_addition_ack(ticket: u64, revision: u32) -> VaultLifecycleResult {
    catch_unwind(|| {
        let Ok(mut owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        let Some(flow) = owner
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
        result_for(flow, VAULT_ADDITION_OUTCOME_NONE, 0)
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_addition_effects_done(
    ticket: u64,
    facts: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    }
    catch_unwind(|| {
        if ticket == 0
            || facts & !KNOWN_FACTS != 0
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let Ok(mut owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        let ViewingOwner {
            addition,
            session_control,
            ..
        } = &mut *owner;
        let Some(flow) = addition.flow.as_mut().filter(|flow| flow.ticket == ticket) else {
            return refused_result(VAULT_ADDITION_OUTCOME_ABSENT);
        };
        if facts & VAULT_FACT_CLEANUP_FAULT != 0 {
            flow.cleanup_uncertain = true;
            session_control.report_cleanup_fault();
            flow.set_terminal(Phase::Failed, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN);
            return result_for(flow, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN, now_ms);
        }
        flow.unacked = false;
        flow.resend = false;
        result_for(flow, flow.outcome, now_ms)
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
}

#[cfg(test)]
mod tests;
