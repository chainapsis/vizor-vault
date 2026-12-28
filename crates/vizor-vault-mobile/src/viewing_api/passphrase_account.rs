//! Passphrase-account input capability and hidden-context open/close owner.
//!
//! Rust owns the one-use 32-byte input capability, retry-after-cleanup gate,
//! sleep-inclusive 300-second attempt deadline, prepare -> commit order,
//! cancel-by-wake draining, and user-close ordering (input first, then hidden
//! context). Passphrase-account bytes are never stored here: valid input transfers into
//! the single `HiddenAuthorization` inside `ViewingOwner::pending_hidden` and
//! raw buffers are zeroized on every exit. No passphrase, length, hash, or
//! hidden-wallet existence signal ever enters a snapshot, effect, log, error,
//! or `Debug` output.
//!
//! Pending actions have an independent owner bit and exact revision ACK.

use super::{
    admission::*, auto_lock::AutoLockEvent, cleanup_deadline::CleanupDeadline, lifecycle::*,
    passphrase_context, private_work::VAULT_WORK_CREDENTIAL, *,
};
use crate::VaultNativeStatus;
use vizor_vault_store::native_vault::PAYLOAD_BYTES;
use vizor_vault_store::passphrase::MAX_RAW_PASSPHRASE_BYTES;
use zeroize::{Zeroize, Zeroizing};

pub const VAULT_PASSPHRASE_ACCOUNT_PHASE_INPUT: u32 = 1;
pub const VAULT_PASSPHRASE_ACCOUNT_PHASE_PREPARING: u32 = 2;
pub const VAULT_PASSPHRASE_ACCOUNT_PHASE_COMMITTING: u32 = 3;
pub const VAULT_PASSPHRASE_ACCOUNT_PHASE_RETRY_CLEANUP: u32 = 4;
pub const VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING: u32 = 5;
pub const VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSING_CONTEXT: u32 = 6;
pub const VAULT_PASSPHRASE_ACCOUNT_PHASE_OPENED: u32 = 7;
pub const VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLED: u32 = 8;
pub const VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSED: u32 = 9;
pub const VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED: u32 = 10;

pub const VAULT_PASSPHRASE_ACCOUNT_ACTION_INPUT: u32 = 1;
pub const VAULT_PASSPHRASE_ACCOUNT_ACTION_PREPARE: u32 = 1 << 1;
pub const VAULT_PASSPHRASE_ACCOUNT_ACTION_COMMIT: u32 = 1 << 2;
pub const VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL: u32 = 1 << 3;
pub const VAULT_PASSPHRASE_ACCOUNT_ACTION_CLOSE_CONTEXT: u32 = 1 << 4;
pub const VAULT_PASSPHRASE_ACCOUNT_ACTION_RETIRE: u32 = 1 << 5;

pub const VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_NONE: u32 = 0;
pub const VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_MISMATCH: u32 = 1;
pub const VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_INVALID: u32 = 2;
pub const VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_LIMIT: u32 = 3;

pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE: u32 = 0;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED: u32 = 1;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED: u32 = 2;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLOSED: u32 = 3;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT: u32 = 4;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY: u32 = 5;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE: u32 = 6;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED: u32 = 7;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_DENIED: u32 = 8;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE: u32 = 9;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE: u32 = 10;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN: u32 = 11;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE: u32 = 12;
pub const VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INVALID_REQUEST: u32 = 13;

pub const VAULT_PASSPHRASE_ACCOUNT_FLAG_CAPABILITY_READY: u32 = 1;
pub const VAULT_PASSPHRASE_ACCOUNT_FLAG_CONTEXT_ACTIVE: u32 = 2;
pub const VAULT_PASSPHRASE_ACCOUNT_FLAG_RETRYING: u32 = 4;
pub const VAULT_PASSPHRASE_ACCOUNT_FLAG_CLOSING_AFTER_INPUT: u32 = 8;
pub const VAULT_PASSPHRASE_ACCOUNT_FLAG_CLEANUP_UNCERTAIN: u32 = 16;
pub const VAULT_PASSPHRASE_ACCOUNT_FLAG_RETIRED: u32 = 32;

#[cfg(test)]
thread_local! {
    static AFTER_SUBMIT_INSTALL: std::cell::RefCell<Option<Box<dyn FnOnce()>>> =
        std::cell::RefCell::new(None);
    static AFTER_COMMIT_INNER: std::cell::RefCell<Option<Box<dyn FnOnce()>>> =
        std::cell::RefCell::new(None);
    static AFTER_ACK_LOCK: std::cell::RefCell<Option<Box<dyn FnOnce()>>> =
        std::cell::RefCell::new(None);
    static BEFORE_CANCEL_INNER: std::cell::RefCell<Option<Box<dyn FnOnce()>>> =
        std::cell::RefCell::new(None);
}

const CAPABILITY_BYTES: usize = 32;
const ATTEMPT_TIMEOUT_MS: u64 = crate::SESSION_TIMEOUT.as_millis() as u64;
const CANCEL_TIMEOUT_MS: u64 = crate::CLEANUP_TIMEOUT_MS;
const RETRY_FIRST_MS: u64 = 10;
const RETRY_MAX_MS: u64 = 1_000;

/// Public snapshot of one passphrase-account flow. Contains only fixed public integers;
/// no capability, context token, passphrase, length, or hidden-existence flag.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultPassphraseAccountSnapshot {
    pub ticket: u64,
    pub phase: u32,
    pub action: u32,
    pub revision: u32,
    pub outcome: u32,
    pub feedback: u32,
    pub flags: u32,
    pub close_ticket: u64,
    pub reserved: u64,
    /// 0 = run the action now; above 0 = wait this many ms, then send WAKE.
    pub retry_delay_ms: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Phase {
    Input,
    Preparing,
    Committing,
    RetryCleanup,
    Cancelling,
    ClosingContext,
    Opened,
    Cancelled,
    Closed,
    Failed,
}

impl Phase {
    const fn public(self) -> u32 {
        match self {
            Self::Input => VAULT_PASSPHRASE_ACCOUNT_PHASE_INPUT,
            Self::Preparing => VAULT_PASSPHRASE_ACCOUNT_PHASE_PREPARING,
            Self::Committing => VAULT_PASSPHRASE_ACCOUNT_PHASE_COMMITTING,
            Self::RetryCleanup => VAULT_PASSPHRASE_ACCOUNT_PHASE_RETRY_CLEANUP,
            Self::Cancelling => VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING,
            Self::ClosingContext => VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSING_CONTEXT,
            Self::Opened => VAULT_PASSPHRASE_ACCOUNT_PHASE_OPENED,
            Self::Cancelled => VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLED,
            Self::Closed => VAULT_PASSPHRASE_ACCOUNT_PHASE_CLOSED,
            Self::Failed => VAULT_PASSPHRASE_ACCOUNT_PHASE_FAILED,
        }
    }

    const fn terminal(self) -> bool {
        matches!(
            self,
            Self::Opened | Self::Cancelled | Self::Closed | Self::Failed
        )
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum CancelReason {
    User,
    AuthCancelled,
    Denied,
    Unavailable,
    Storage,
    CommitFailed,
    Lock,
    Background,
    Destroy,
    Cover,
    Expired,
}

impl CancelReason {
    const fn outcome(self) -> u32 {
        match self {
            Self::User | Self::AuthCancelled => VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED,
            Self::Denied => VAULT_PASSPHRASE_ACCOUNT_OUTCOME_DENIED,
            Self::Unavailable => VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE,
            Self::Storage | Self::CommitFailed => VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE,
            Self::Lock | Self::Background | Self::Destroy | Self::Cover => {
                VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE
            }
            Self::Expired => VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED,
        }
    }

    const fn terminal_phase(self) -> Phase {
        match self {
            Self::User | Self::AuthCancelled => Phase::Cancelled,
            _ => Phase::Failed,
        }
    }
}

// Intentionally no Debug derive: owns capability and context token handles.
struct PassphraseAccountFlow {
    ticket: u64,
    phase: Phase,
    action: u32,
    revision: u32,
    unacked: bool,
    resend: bool,
    outcome: u32,
    feedback: u32,
    now_ms: u64,
    capability: Option<Zeroizing<[u8; CAPABILITY_BYTES]>>,
    context_token: Option<Zeroizing<[u8; HANDLE_BYTES]>>,
    attempt_deadline_ms: Option<u64>,
    cleanup_deadline: Option<CleanupDeadline>,
    retry_at_ms: u64,
    retry_delay_ms: u64,
    retry_feedback: u32,
    cancel_reason: Option<CancelReason>,
    close_after_cleanup: bool,
    close_ticket: u64,
    close_terminal: Option<(Phase, u32)>,
    close_asked: bool,
    context_active: bool,
    input_cleanup_done: bool,
    context_drained: bool,
    cleanup_uncertain: bool,
    retired: bool,
}

impl PassphraseAccountFlow {
    fn new(ticket: u64, capability: Zeroizing<[u8; CAPABILITY_BYTES]>, now_ms: u64) -> Self {
        Self {
            ticket,
            phase: Phase::Input,
            action: VAULT_PASSPHRASE_ACCOUNT_ACTION_INPUT,
            revision: 1,
            unacked: true,
            resend: false,
            outcome: VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE,
            feedback: VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_NONE,
            now_ms,
            capability: Some(capability),
            context_token: None,
            attempt_deadline_ms: None,
            cleanup_deadline: None,
            retry_at_ms: 0,
            retry_delay_ms: RETRY_FIRST_MS,
            retry_feedback: VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_NONE,
            cancel_reason: None,
            close_after_cleanup: false,
            close_ticket: 0,
            close_terminal: None,
            close_asked: false,
            context_active: false,
            input_cleanup_done: false,
            context_drained: true,
            cleanup_uncertain: false,
            retired: false,
        }
    }

    fn active(&self) -> bool {
        !self.phase.terminal()
    }

    fn pending_effect(&self) -> bool {
        !self.retired && (self.unacked || self.resend)
    }

    fn wipe_capability(&mut self) {
        self.capability = None;
    }

    fn wipe_context_token(&mut self) {
        self.context_token = None;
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
        if self.phase == Phase::ClosingContext {
            // Ask once for the answer. A still-pending close is driven by the
            // session's own wake; the completed drain asks once with 1 ms.
            return (!self.close_asked).then_some(1);
        }
        let mut earliest: Option<u64> = None;
        fn consider(earliest: &mut Option<u64>, target: u64, now_ms: u64) {
            let wait = target.saturating_sub(now_ms).max(1);
            *earliest = Some(earliest.map_or(wait, |current| current.min(wait)));
        }
        if matches!(self.phase, Phase::Preparing | Phase::Committing) {
            if let Some(deadline) = self.attempt_deadline_ms {
                consider(&mut earliest, deadline, now_ms);
            }
            if self.phase == Phase::Committing && self.retry_at_ms > 0 {
                consider(&mut earliest, self.retry_at_ms, now_ms);
            }
        }
        if matches!(self.phase, Phase::Cancelling | Phase::RetryCleanup) {
            if !self.context_drained && !self.context_active {
                if !self.cleanup_uncertain
                    && let Some(deadline) = self.cleanup_deadline
                    && now_ms < deadline.due_ms()
                {
                    consider(&mut earliest, deadline.due_ms(), now_ms);
                }
                if self.retry_at_ms > 0 {
                    consider(&mut earliest, self.retry_at_ms, now_ms);
                } else {
                    consider(&mut earliest, now_ms.saturating_add(1), now_ms);
                }
            }
            if self.context_drained && self.input_cleanup_done {
                consider(&mut earliest, now_ms.saturating_add(1), now_ms);
            }
        }
        earliest
    }

    fn snapshot(&self) -> VaultPassphraseAccountSnapshot {
        let mut flags = 0;
        if self.capability.is_some() {
            flags |= VAULT_PASSPHRASE_ACCOUNT_FLAG_CAPABILITY_READY;
        }
        if self.context_token.is_some() || self.context_active {
            flags |= VAULT_PASSPHRASE_ACCOUNT_FLAG_CONTEXT_ACTIVE;
        }
        if self.phase == Phase::RetryCleanup
            || self.retry_feedback != VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_NONE
        {
            flags |= VAULT_PASSPHRASE_ACCOUNT_FLAG_RETRYING;
        }
        if self.close_after_cleanup {
            flags |= VAULT_PASSPHRASE_ACCOUNT_FLAG_CLOSING_AFTER_INPUT;
        }
        if self.cleanup_uncertain {
            flags |= VAULT_PASSPHRASE_ACCOUNT_FLAG_CLEANUP_UNCERTAIN;
        }
        if self.retired {
            flags |= VAULT_PASSPHRASE_ACCOUNT_FLAG_RETIRED;
        }
        VaultPassphraseAccountSnapshot {
            ticket: self.ticket,
            phase: self.phase.public(),
            action: self.action,
            revision: self.revision,
            outcome: self.outcome,
            feedback: self.feedback,
            flags,
            close_ticket: self.close_ticket,
            reserved: 0,
            retry_delay_ms: self.retry_remaining(),
        }
    }

    fn retry_remaining(&self) -> u64 {
        // Only the Committing action is native's to repeat. CANCEL closes and
        // wipes the input page at once and never waits for Rust's own drain.
        if self.phase == Phase::Committing && !self.retired && self.retry_at_ms > self.now_ms {
            self.retry_at_ms - self.now_ms
        } else {
            0
        }
    }

    fn set_terminal(&mut self, phase: Phase, outcome: u32) {
        self.wipe_capability();
        self.wipe_context_token();
        self.attempt_deadline_ms = None;
        self.cleanup_deadline = None;
        self.retry_at_ms = 0;
        self.retry_delay_ms = RETRY_FIRST_MS;
        self.retry_feedback = VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_NONE;
        self.context_active = false;
        self.context_drained = true;
        self.phase = phase;
        self.outcome = outcome;
        self.action = VAULT_PASSPHRASE_ACCOUNT_ACTION_RETIRE;
        self.bump();
    }

    fn enter_cancelling(&mut self, reason: CancelReason, now_ms: u64) {
        self.wipe_capability();
        self.attempt_deadline_ms = None;
        self.retry_feedback = VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_NONE;
        self.retry_at_ms = 0;
        self.retry_delay_ms = RETRY_FIRST_MS;
        if self.cancel_reason.is_none() {
            self.cancel_reason = Some(reason);
        }
        if self.cleanup_deadline.is_none() {
            self.cleanup_deadline = now_ms
                .checked_add(CANCEL_TIMEOUT_MS)
                .map(|base_ms| CleanupDeadline::new(now_ms, base_ms));
        }
        self.context_drained = self.context_token.is_none() && !self.context_active;
        self.input_cleanup_done = false;
        self.phase = Phase::Cancelling;
        self.action = VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL;
        self.bump();
    }

    fn current_reply(&self) -> u32 {
        if self.phase.terminal() {
            self.outcome
        } else if self.cleanup_uncertain {
            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN
        } else if self.phase == Phase::Cancelling
            && self.cancel_reason == Some(CancelReason::CommitFailed)
        {
            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE
        } else {
            self.outcome
        }
    }
}

impl Drop for PassphraseAccountFlow {
    fn drop(&mut self) {
        self.wipe_capability();
        self.wipe_context_token();
    }
}

/// An ended ticket's cancelling context that a worker still claims. The flow
/// is gone, so this small owner keeps draining the slot until the claim drops.
struct OrphanedClosingContext {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    retry_at_ms: u64,
    retry_delay_ms: u64,
    deadline: CleanupDeadline,
    uncertain: bool,
}

impl OrphanedClosingContext {
    fn wake(&self, now_ms: u64) -> Option<u64> {
        let retry = self.retry_at_ms.saturating_sub(now_ms).max(1);
        if self.uncertain {
            return Some(retry);
        }
        let due = self.deadline.due_ms();
        if now_ms < due {
            Some(retry.min(due.saturating_sub(now_ms).max(1)))
        } else {
            Some(1)
        }
    }
}

#[derive(Default)]
pub(crate) struct PassphraseAccountFlows {
    flow: Option<PassphraseAccountFlow>,
    orphan: Option<OrphanedClosingContext>,
}

impl PassphraseAccountFlows {
    // Only the unsubmitted editor can follow the base vault's grace period.
    // Authorization, preparation and commit still stop on background.
    pub(super) fn input_ticket(&self) -> Option<u64> {
        self.flow
            .as_ref()
            .filter(|flow| flow.phase == Phase::Input && !flow.retired)
            .map(|flow| flow.ticket)
    }

    pub(super) fn opening_in_flight(&self) -> bool {
        self.flow.as_ref().is_some_and(|flow| {
            !flow.retired
                && matches!(flow.phase, Phase::Preparing | Phase::Committing)
                && flow.cancel_reason.is_none()
        })
    }

    pub(crate) fn active(&self) -> bool {
        self.flow
            .as_ref()
            .is_some_and(PassphraseAccountFlow::active)
    }

    pub(super) fn pending_effect(&self) -> bool {
        self.flow
            .as_ref()
            .is_some_and(PassphraseAccountFlow::pending_effect)
    }

    pub(super) fn wake(&self, now_ms: u64) -> Option<u64> {
        let flow = self.flow.as_ref().and_then(|flow| flow.wake(now_ms));
        let orphan = self.orphan.as_ref().and_then(|orphan| orphan.wake(now_ms));
        match (flow, orphan) {
            (Some(flow), Some(orphan)) => Some(flow.min(orphan)),
            (flow, orphan) => flow.or(orphan),
        }
    }

    pub(super) fn observe(&mut self, event: AutoLockEvent, now_ms: u64, lock: bool) {
        let Some(flow) = self.flow.as_mut() else {
            return;
        };
        if !flow.active() || flow.retired {
            return;
        }
        flow.now_ms = now_ms;
        let reason = match event {
            AutoLockEvent::Background => Some(CancelReason::Background),
            AutoLockEvent::LockNow => Some(CancelReason::Lock),
            _ if lock => Some(CancelReason::Lock),
            _ => None,
        };
        if let Some(reason) = reason {
            if flow.phase == Phase::ClosingContext {
                // Close already owns hidden-context drain; wipe local tokens only.
                flow.wipe_capability();
                return;
            }
            flow.close_after_cleanup = false;
            flow.enter_cancelling(reason, now_ms);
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

fn mint_capability() -> Result<Zeroizing<[u8; CAPABILITY_BYTES]>, VaultNativeStatus> {
    let mut bytes = Zeroizing::new([0u8; CAPABILITY_BYTES]);
    if getrandom::fill(&mut *bytes).is_err() || bytes.iter().all(|byte| *byte == 0) {
        return Err(VaultNativeStatus::Unavailable);
    }
    Ok(bytes)
}

fn constant_time_equal(left: &[u8], right: &[u8]) -> bool {
    if left.len() != right.len() {
        return false;
    }
    let mut difference = 0u8;
    for (a, b) in left.iter().zip(right.iter()) {
        difference |= a ^ b;
    }
    difference == 0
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
        reply: VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INVALID_REQUEST,
        ..VaultLifecycleResult::new(0, 0)
    }
}

fn result_for(flow: &PassphraseAccountFlow, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    VaultLifecycleResult {
        status: VaultNativeStatus::Ok,
        effects: 0,
        dirty_owners: if flow.pending_effect() {
            crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT
        } else {
            0
        },
        reply,
        flags: 0,
        ticket: flow.ticket,
        wake_ms: flow.wake(now_ms).unwrap_or(0),
    }
}

/// Adds every owner's pending effects and the earliest wake, and queues the
/// worker step the session or round owner owes. Used after dropping the owner.
pub(super) fn merge_direct_result(
    now_ms: u64,
    mut result: VaultLifecycleResult,
) -> VaultLifecycleResult {
    if result.status != VaultNativeStatus::Ok {
        return result;
    }
    let Ok(mut owner) = healthy_lock() else {
        return result;
    };
    merge_direct_in_lock(&mut owner, now_ms, &mut result);
    result
}

fn merge_direct_in_lock(owner: &mut ViewingOwner, now_ms: u64, result: &mut VaultLifecycleResult) {
    let now_ms = owner.observe_clock(now_ms);
    let earlier = result.wake_ms;
    merge_owner_result(owner, now_ms, result);
    lifecycle::keep_earlier_wake(result, earlier);
}

/// Same merge while the caller already holds the owner lock.
pub(super) fn merge_owner_result(
    owner: &mut ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    lifecycle::wait(owner, now_ms, result);
    lifecycle::finalize_envelope_locked(owner, now_ms, result);
}

fn erase_after_panic() {
    if !cleanup_if_poisoned() {
        // A panic outside a poisoned mutex still erases this owner's secrets
        // and latches a cleanup fault instead of resuming.
        let faulted = healthy_lock().ok().map(|mut owner| {
            if let Some(flow) = owner.flows.passphrase_account.flow.as_mut() {
                flow.wipe_capability();
                flow.feedback = VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_NONE;
            }
            owner.flows.passphrase_account.flow = None;
            owner.selection.pending_hidden = None;
            owner.lifecycle.session_control.report_cleanup_fault();
        });
        let _ = faulted;
    }
}

fn guarded<F>(now_ms: u64, body: F) -> VaultLifecycleResult
where
    F: FnOnce() -> VaultLifecycleResult,
{
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(result) => merge_direct_result(now_ms, result),
        Err(_) => {
            erase_after_panic();
            VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
        }
    }
}

fn drain_context_step(ticket: u64, now_ms: u64) {
    enum Action {
        Cancel(VaultNativeToken),
        External,
        Active,
        Gone,
    }
    let action = {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.flows.passphrase_account.flow.as_mut() else {
            return;
        };
        if flow.ticket != ticket
            || !matches!(flow.phase, Phase::Cancelling | Phase::RetryCleanup)
            || flow.context_drained
            || flow.context_active
            || flow.retired && flow.input_cleanup_done && flow.context_token.is_none()
        {
            return;
        }
        flow.now_ms = now_ms;
        let deadline_due = !flow.cleanup_uncertain
            && flow
                .cleanup_deadline
                .as_ref()
                .is_some_and(|deadline| deadline.due(now_ms));
        if !deadline_due && flow.retry_at_ms > now_ms {
            return;
        }
        if let Some(token) = flow.context_token.as_ref() {
            let token_bytes = **token;
            let pending_ours = owner
                .selection
                .pending_hidden
                .as_ref()
                .is_some_and(|pending| *pending.token == token_bytes);
            let closing_ours = owner
                .selection
                .closing_hidden
                .as_ref()
                .filter(|closing| *closing.token == token_bytes);
            let active_ours = owner
                .selection
                .active_hidden
                .as_ref()
                .is_some_and(|active| *active.token == token_bytes);
            if pending_ours {
                Action::Cancel(VaultNativeToken { bytes: token_bytes })
            } else if let Some(closing) = closing_ours {
                if closing.kind == ClosingKind::ContextCancel {
                    Action::Cancel(VaultNativeToken { bytes: token_bytes })
                } else {
                    Action::External
                }
            } else if active_ours {
                Action::Active
            } else if owner.selection.closing_hidden.is_some() {
                // A Lock or close took the pending context first; its own
                // owner drains the claims before it clears the closing slot.
                Action::External
            } else {
                Action::Gone
            }
        } else {
            Action::Gone
        }
    };
    let status = match action {
        Action::Cancel(mut handle) => {
            #[cfg(test)]
            BEFORE_CANCEL_INNER.with(|hook| {
                if let Some(hook) = hook.borrow_mut().take() {
                    hook();
                }
            });
            let status = passphrase_context::cancel_inner(&handle);
            handle.zeroize();
            status
        }
        Action::External => VaultNativeStatus::Pending,
        Action::Active => {
            if let Ok(mut owner) = healthy_lock()
                && let Some(flow) = owner
                    .flows
                    .passphrase_account
                    .flow
                    .as_mut()
                    .filter(|flow| flow.ticket == ticket && flow.active())
            {
                flow.context_active = true;
                flow.retry_at_ms = 0;
                flow.retry_delay_ms = RETRY_FIRST_MS;
                flow.unacked = true;
            }
            return;
        }
        Action::Gone => VaultNativeStatus::Ok,
    };
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    let now_ms = owner.observe_clock(now_ms);
    let ViewingOwner {
        lifecycle: crate::viewing_api::SessionLifecycle {
            session_control, ..
        },
        flows: crate::viewing_api::FlowOwners {
            passphrase_account, ..
        },
        ..
    } = &mut *owner;
    let Some(flow) = passphrase_account.flow.as_mut() else {
        return;
    };
    if flow.ticket != ticket || !matches!(flow.phase, Phase::Cancelling | Phase::RetryCleanup) {
        return;
    }
    match status {
        VaultNativeStatus::Ok => {
            flow.wipe_context_token();
            flow.context_drained = true;
            flow.context_active = false;
            flow.retry_at_ms = 0;
            flow.retry_delay_ms = RETRY_FIRST_MS;
        }
        VaultNativeStatus::Pending | VaultNativeStatus::ViewingStale => {
            let delay = flow.retry_delay_ms.clamp(RETRY_FIRST_MS, RETRY_MAX_MS);
            flow.retry_delay_ms = delay.saturating_mul(2).min(RETRY_MAX_MS);
            flow.retry_at_ms = now_ms.saturating_add(delay);
            let ended = !flow.cleanup_uncertain
                && flow
                    .cleanup_deadline
                    .as_mut()
                    .is_some_and(|deadline| deadline.pending(now_ms));
            if ended {
                flow.cleanup_uncertain = true;
                flow.outcome = VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN;
                session_control.report_cleanup_fault();
                flow.bump();
            }
        }
        _ => {
            // A failed cancel never loses its token: keep retrying the exact
            // context until it is gone before the terminal state can wipe it.
            if !flow.cleanup_uncertain {
                flow.cleanup_uncertain = true;
                flow.outcome = VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN;
                session_control.report_cleanup_fault();
                flow.bump();
            }
            let delay = flow.retry_delay_ms.clamp(RETRY_FIRST_MS, RETRY_MAX_MS);
            flow.retry_delay_ms = delay.saturating_mul(2).min(RETRY_MAX_MS);
            flow.retry_at_ms = now_ms.saturating_add(delay);
        }
    }
}

enum Advance {
    None,
    MintRetry,
    StartCloseUser,
    StartCloseCancel(CancelReason),
    StartCloseUncertain,
    Terminal { phase: Phase, outcome: u32 },
}

fn maybe_advance_after_cleanup(ticket: u64, now_ms: u64) {
    let next = {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        let Some(flow) = owner.flows.passphrase_account.flow.as_mut() else {
            return;
        };
        if flow.ticket != ticket || !flow.active() {
            return;
        }
        if !flow.input_cleanup_done || (!flow.context_drained && !flow.context_active) {
            return;
        }
        match flow.phase {
            Phase::RetryCleanup if flow.cleanup_uncertain => Advance::Terminal {
                phase: Phase::Failed,
                outcome: VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN,
            },
            Phase::RetryCleanup => Advance::MintRetry,
            Phase::Cancelling => {
                if flow.cleanup_uncertain {
                    if flow.context_active {
                        flow.retry_at_ms = 0;
                        Advance::StartCloseUncertain
                    } else {
                        Advance::Terminal {
                            phase: Phase::Failed,
                            outcome: VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN,
                        }
                    }
                } else if flow.close_after_cleanup {
                    flow.retry_at_ms = 0;
                    Advance::StartCloseUser
                } else if flow.context_active {
                    flow.retry_at_ms = 0;
                    Advance::StartCloseCancel(flow.cancel_reason.unwrap_or(CancelReason::Lock))
                } else {
                    let reason = flow.cancel_reason.unwrap_or(CancelReason::User);
                    Advance::Terminal {
                        phase: reason.terminal_phase(),
                        outcome: reason.outcome(),
                    }
                }
            }
            _ => Advance::None,
        }
    };
    match next {
        Advance::None => {}
        Advance::MintRetry => {
            let capability = mint_capability();
            let Ok(mut owner) = healthy_lock() else {
                return;
            };
            let now_ms = owner.observe_clock(now_ms);
            let Some(flow) = owner.flows.passphrase_account.flow.as_mut() else {
                return;
            };
            if flow.ticket != ticket
                || flow.phase != Phase::RetryCleanup
                || flow.retired
                || !flow.context_drained
                || !flow.input_cleanup_done
            {
                return;
            }
            match capability {
                Ok(capability) => {
                    flow.capability = Some(capability);
                    flow.feedback = flow.retry_feedback;
                    flow.retry_feedback = VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_NONE;
                    flow.cleanup_deadline = None;
                    flow.retry_at_ms = 0;
                    flow.retry_delay_ms = RETRY_FIRST_MS;
                    flow.input_cleanup_done = false;
                    flow.context_drained = true;
                    flow.context_active = false;
                    flow.now_ms = now_ms;
                    flow.phase = Phase::Input;
                    flow.action = VAULT_PASSPHRASE_ACCOUNT_ACTION_INPUT;
                    flow.bump();
                }
                Err(_) => {
                    flow.set_terminal(Phase::Failed, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE);
                }
            }
        }
        Advance::StartCloseUser => start_context_close(ticket, now_ms, None),
        Advance::StartCloseCancel(reason) => {
            start_context_close(
                ticket,
                now_ms,
                Some((reason.terminal_phase(), reason.outcome())),
            );
        }
        Advance::StartCloseUncertain => {
            start_context_close(
                ticket,
                now_ms,
                Some((
                    Phase::Failed,
                    VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN,
                )),
            );
        }
        Advance::Terminal { phase, outcome } => {
            let Ok(mut owner) = healthy_lock() else {
                return;
            };
            let now_ms = owner.observe_clock(now_ms);
            let Some(flow) = owner.flows.passphrase_account.flow.as_mut().filter(|flow| {
                flow.ticket == ticket
                    && matches!(flow.phase, Phase::Cancelling | Phase::RetryCleanup)
            }) else {
                return;
            };
            if flow.retired {
                owner.flows.passphrase_account.flow = None;
                return;
            }
            flow.now_ms = now_ms;
            flow.set_terminal(phase, outcome);
        }
    }
}

fn start_context_close(ticket: u64, now_ms: u64, terminal: Option<(Phase, u32)>) {
    let requested = session::request_close(now_ms);
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    let now_ms = owner.observe_clock(now_ms);
    let ViewingOwner {
        lifecycle: crate::viewing_api::SessionLifecycle {
            session_control, ..
        },
        flows: crate::viewing_api::FlowOwners {
            passphrase_account, ..
        },
        ..
    } = &mut *owner;
    let Some(flow) = passphrase_account
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket && flow.active())
    else {
        return;
    };
    match requested {
        Ok((close_ticket, had_context)) => {
            session_control.close_granted(close_ticket);
            flow.wipe_capability();
            flow.wipe_context_token();
            flow.close_ticket = close_ticket;
            flow.close_after_cleanup = false;
            flow.cleanup_deadline = None;
            flow.retry_at_ms = 0;
            flow.retry_feedback = VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_NONE;
            flow.context_active = false;
            flow.context_drained = true;
            flow.now_ms = now_ms;
            flow.phase = Phase::ClosingContext;
            flow.action = VAULT_PASSPHRASE_ACCOUNT_ACTION_CLOSE_CONTEXT;
            flow.close_terminal = terminal;
            // While the session owes a close step only its wake drives the
            // answer. Without one, ask once with the 1 ms wake.
            flow.close_asked = had_context;
            flow.outcome = if had_context {
                VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE
            } else {
                VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT
            };
            flow.bump();
        }
        Err(_) => {
            flow.cleanup_uncertain = true;
            flow.now_ms = now_ms;
            session_control.report_cleanup_fault();
            flow.set_terminal(
                Phase::Failed,
                VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN,
            );
        }
    }
}

fn handle_close_reply(ticket: u64) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    let generation = owner.selection.generation;
    let close_ticket = owner
        .flows
        .passphrase_account
        .flow
        .as_ref()
        .filter(|flow| {
            flow.ticket == ticket
                && flow.active()
                && flow.phase == Phase::ClosingContext
                && flow.close_ticket != 0
        })
        .map(|flow| flow.close_ticket);
    let Some(close_ticket) = close_ticket else {
        return;
    };
    let reply = owner
        .lifecycle
        .session_control
        .reply(close_ticket, generation);
    if reply == 0 {
        return;
    }
    owner.lifecycle.session_control.answered(close_ticket);
    let ViewingOwner {
        lifecycle: crate::viewing_api::SessionLifecycle {
            session_control, ..
        },
        flows: crate::viewing_api::FlowOwners {
            passphrase_account, ..
        },
        ..
    } = &mut *owner;
    let Some(flow) = passphrase_account
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket && flow.phase == Phase::ClosingContext)
    else {
        return;
    };
    match reply {
        LIFECYCLE_REPLY_CLOSED => match flow.close_terminal {
            Some((phase, outcome)) => flow.set_terminal(phase, outcome),
            None => flow.set_terminal(Phase::Closed, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLOSED),
        },
        LIFECYCLE_REPLY_NOT_OPEN => match flow.close_terminal {
            Some((phase, outcome)) => flow.set_terminal(phase, outcome),
            None => flow.set_terminal(Phase::Closed, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT),
        },
        LIFECYCLE_REPLY_INTERRUPTED => match flow.close_terminal {
            Some((phase, outcome)) => flow.set_terminal(phase, outcome),
            None => flow.set_terminal(Phase::Failed, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE),
        },
        _ => {
            flow.cleanup_uncertain = true;
            session_control.report_cleanup_fault();
            flow.set_terminal(
                Phase::Failed,
                VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN,
            );
        }
    }
}

pub(super) fn observe(owner: &mut ViewingOwner, event: AutoLockEvent, now_ms: u64, lock: bool) {
    let retired_input = owner
        .flows
        .passphrase_account
        .input_ticket()
        .is_some_and(|ticket| !owner.lifecycle.private_work.live(ticket));
    owner
        .flows
        .passphrase_account
        .observe(event, now_ms, lock || retired_input);
}

pub(super) fn detached_locked(owner: &mut crate::viewing_api::ViewingOwner, now_ms: u64) -> bool {
    let Some(flow) = owner.flows.passphrase_account.flow.as_mut() else {
        return false;
    };
    flow.now_ms = now_ms;
    if flow.active() && !flow.retired && flow.phase != Phase::ClosingContext {
        flow.close_after_cleanup = false;
        flow.enter_cancelling(CancelReason::Destroy, now_ms);
    }
    flow.pending_effect()
}

fn drain_orphaned_closing(owner: &mut ViewingOwner, now_ms: u64) {
    let Some(orphan) = owner.flows.passphrase_account.orphan.as_ref() else {
        return;
    };
    let token = *orphan.token;
    let Some(closing) = owner
        .selection
        .closing_hidden
        .as_ref()
        .filter(|closing| *closing.token == token)
    else {
        owner.flows.passphrase_account.orphan = None;
        return;
    };
    if closing.kind != ClosingKind::ContextCancel {
        owner.flows.passphrase_account.orphan = None;
        return;
    }
    if !closing.has_claims() {
        owner.selection.closing_hidden = None;
        owner.flows.passphrase_account.orphan = None;
        return;
    }
    if now_ms < orphan.retry_at_ms && !orphan.deadline.due(now_ms) {
        return;
    }
    let mut fault = false;
    if let Some(orphan) = owner.flows.passphrase_account.orphan.as_mut() {
        let ended = orphan.deadline.pending(now_ms);
        if ended && !orphan.uncertain {
            orphan.uncertain = true;
            fault = true;
        }
        let delay = orphan.retry_delay_ms.clamp(RETRY_FIRST_MS, RETRY_MAX_MS);
        orphan.retry_delay_ms = delay.saturating_mul(2).min(RETRY_MAX_MS);
        orphan.retry_at_ms = now_ms.saturating_add(delay);
    }
    if fault {
        owner.lifecycle.session_control.report_cleanup_fault();
    }
}

pub(super) fn follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    post: &mut super::lifecycle::PostLockActions,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    let mut work: Option<(u64, bool, bool)> = None;
    let mut active = false;
    {
        if owner.flows.passphrase_account.orphan.is_some() {
            active = true;
            drain_orphaned_closing(owner, now_ms);
        }
        let ViewingOwner {
            flows:
                crate::viewing_api::FlowOwners {
                    passphrase_account, ..
                },
            ..
        } = owner;
        if let Some(flow) = passphrase_account.flow.as_mut() {
            active = true;
            if !flow.phase.terminal() {
                flow.now_ms = now_ms;
                if matches!(flow.phase, Phase::Preparing | Phase::Committing)
                    && flow
                        .attempt_deadline_ms
                        .is_some_and(|deadline| now_ms >= deadline)
                {
                    flow.enter_cancelling(CancelReason::Expired, now_ms);
                } else if flow.phase == Phase::Committing
                    && flow.retry_at_ms > 0
                    && now_ms >= flow.retry_at_ms
                {
                    flow.retry_at_ms = 0;
                    flow.action = VAULT_PASSPHRASE_ACCOUNT_ACTION_COMMIT;
                    flow.bump();
                }
                if matches!(flow.phase, Phase::Cancelling | Phase::RetryCleanup) {
                    let pending_context = !flow.context_drained && !flow.context_active;
                    let deadline_due = pending_context
                        && !flow.cleanup_uncertain
                        && flow
                            .cleanup_deadline
                            .as_ref()
                            .is_some_and(|deadline| deadline.due(now_ms));
                    let drain_due = pending_context
                        && (deadline_due || flow.retry_at_ms == 0 || now_ms >= flow.retry_at_ms);
                    work = Some((flow.ticket, drain_due, false));
                } else if flow.phase == Phase::ClosingContext {
                    // The first check consumes the one own-wake request.
                    flow.close_asked = true;
                    work = Some((flow.ticket, false, true));
                }
            }
        }
    }
    if !active {
        return;
    }
    post.extra = work;
    if post.extra.is_none() {
        merge_owner_result(owner, now_ms, result);
    }
}

pub(super) fn run_follow(work: (u64, bool, bool), now_ms: u64) {
    let (ticket, drain_due, check_close) = work;
    if drain_due {
        drain_context_step(ticket, now_ms);
    }
    maybe_advance_after_cleanup(ticket, now_ms);
    if check_close {
        handle_close_reply(ticket);
    }
}

fn pending_has_claims(pending: &PendingHiddenContext) -> bool {
    pending
        .authorization
        .as_ref()
        .is_some_and(|value| Arc::strong_count(value) != 1)
        || pending
            .staged
            .as_ref()
            .is_some_and(|value| Arc::strong_count(value) != 1)
}

pub(super) fn work_ended(owner: &mut ViewingOwner, ticket: u64) {
    let Some(flow) = owner.flows.passphrase_account.flow.as_mut() else {
        return;
    };
    if flow.ticket != ticket {
        return;
    }
    flow.wipe_capability();
    flow.retired = true;
    let now_ms = flow.now_ms.max(owner.scans.round.reported_ms());
    let cleanup_deadline = flow
        .cleanup_deadline
        .unwrap_or_else(|| CleanupDeadline::new(now_ms, now_ms.saturating_add(CANCEL_TIMEOUT_MS)));
    let token = flow.context_token.take().map(|value| *value);
    let closing_ticket = (flow.phase == Phase::ClosingContext && flow.close_ticket != 0)
        .then_some(flow.close_ticket);
    if let Some(close_ticket) = closing_ticket {
        owner.lifecycle.session_control.answered(close_ticket);
    }
    let active_ours = token.is_some_and(|token| {
        owner
            .selection
            .active_hidden
            .as_ref()
            .is_some_and(|active| *active.token == token)
    });
    if active_ours && session::request_close_locked(owner, now_ms).is_err() {
        owner.lifecycle.session_control.report_cleanup_fault();
    }
    // The registered work is gone, so the visible flow ends at once. A context
    // a worker still claims stays in the closing slot until that claim drains.
    owner.flows.passphrase_account.flow = None;
    if active_ours {
        return;
    }
    let Some(token) = token else {
        return;
    };
    let pending_ours = owner
        .selection
        .pending_hidden
        .as_ref()
        .is_some_and(|pending| *pending.token == token);
    if pending_ours {
        if !pending_has_claims(
            owner
                .selection
                .pending_hidden
                .as_ref()
                .expect("checked above"),
        ) {
            owner.selection.pending_hidden = None;
            return;
        }
        let pending = owner
            .selection
            .pending_hidden
            .take()
            .expect("checked above");
        owner.selection.closing_hidden = Some(ClosingHiddenContext {
            token: pending.token,
            authorization: pending.authorization,
            identity: pending.staged,
            kind: ClosingKind::ContextCancel,
            round_closing: None,
        });
        owner.flows.passphrase_account.orphan = Some(OrphanedClosingContext {
            token: Zeroizing::new(token),
            retry_at_ms: now_ms.saturating_add(RETRY_FIRST_MS),
            retry_delay_ms: RETRY_FIRST_MS.saturating_mul(2).min(RETRY_MAX_MS),
            deadline: cleanup_deadline,
            uncertain: false,
        });
        return;
    }
    let closing_kind = owner
        .selection
        .closing_hidden
        .as_ref()
        .filter(|closing| *closing.token == token)
        .map(|closing| closing.kind);
    let Some(kind) = closing_kind else {
        return;
    };
    if kind != ClosingKind::ContextCancel {
        if owner
            .flows
            .passphrase_account
            .orphan
            .as_ref()
            .is_some_and(|orphan| *orphan.token == token)
        {
            owner.flows.passphrase_account.orphan = None;
        }
        return;
    }
    if owner
        .selection
        .closing_hidden
        .as_ref()
        .is_some_and(ClosingHiddenContext::has_claims)
    {
        owner.flows.passphrase_account.orphan = Some(OrphanedClosingContext {
            token: Zeroizing::new(token),
            retry_at_ms: now_ms.saturating_add(RETRY_FIRST_MS),
            retry_delay_ms: RETRY_FIRST_MS.saturating_mul(2).min(RETRY_MAX_MS),
            deadline: cleanup_deadline,
            uncertain: false,
        });
    } else {
        owner.selection.closing_hidden = None;
        if owner
            .flows
            .passphrase_account
            .orphan
            .as_ref()
            .is_some_and(|orphan| *orphan.token == token)
        {
            owner.flows.passphrase_account.orphan = None;
        }
    }
}

// ---------------------------------------------------------------------------
// C ABI.
// ---------------------------------------------------------------------------

/// Reads the selected wallet's protected payload for the active passphrase-account
/// context. The context token stays inside Rust; only the 80-byte record is
/// returned for the one synchronous prepare call.
pub(crate) fn selected_payload_for_native(
    ticket: u64,
    root: &[u8],
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    if root.len() != 64 {
        return Err(VaultNativeStatus::InvalidInput);
    }
    let token = {
        let Ok(owner) = healthy_lock() else {
            return Err(VaultNativeStatus::Internal);
        };
        let Some(flow) = owner
            .flows
            .passphrase_account
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket && flow.active() && !flow.retired)
        else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        let Some(token) = flow.context_token.as_ref() else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        Zeroizing::new(**token)
    };
    let fields: [&[u8]; 8] = [root, &[], &[], &[], &[], &[], token.as_slice(), &[]];
    let mut input = Zeroizing::new(Vec::with_capacity(32 + root.len() + token.len()));
    for field in fields {
        input.extend_from_slice(&(field.len() as u32).to_be_bytes());
        input.extend_from_slice(field);
    }
    // SAFETY: input is a live bounded encoding of command 5 fields.
    let finish = unsafe { crate::vault_wallet_call(5, input.as_ptr(), input.len()) };
    let status = finish.status;
    let buffer = finish.response;
    let parsed = if status == VaultNativeStatus::Ok && !buffer.data.is_null() && buffer.len <= 4096
    {
        // SAFETY: finish owns this live response buffer.
        let raw = unsafe { std::slice::from_raw_parts(buffer.data, buffer.len) };
        let bytes = Zeroizing::new(raw.to_vec());
        parse_selected_payload(bytes.as_slice())
    } else {
        Err(VaultNativeStatus::Internal)
    };
    // SAFETY: exact allocation returned by vault_wallet_call, freed once.
    unsafe { crate::vault_mobile_free(buffer) };
    parsed
}

fn parse_selected_payload(bytes: &[u8]) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    if bytes.len() < 56 {
        return Err(VaultNativeStatus::Internal);
    }
    let code = u32::from_be_bytes(
        bytes[..4]
            .try_into()
            .map_err(|_| VaultNativeStatus::Internal)?,
    );
    match code {
        0 => {}
        6 => return Err(VaultNativeStatus::ViewingStale),
        7 => return Err(VaultNativeStatus::Pending),
        _ => return Err(VaultNativeStatus::Internal),
    }
    let mut cursor = 44usize;
    let mut extra = Zeroizing::new(Vec::new());
    for index in 0..3 {
        let end = cursor.checked_add(4).ok_or(VaultNativeStatus::Internal)?;
        if end > bytes.len() {
            return Err(VaultNativeStatus::Internal);
        }
        let len = u32::from_be_bytes(
            bytes[cursor..end]
                .try_into()
                .map_err(|_| VaultNativeStatus::Internal)?,
        ) as usize;
        cursor = end;
        let field_end = cursor.checked_add(len).ok_or(VaultNativeStatus::Internal)?;
        if field_end > bytes.len() {
            return Err(VaultNativeStatus::Internal);
        }
        if index == 2 {
            extra.extend_from_slice(&bytes[cursor..field_end]);
        }
        cursor = field_end;
    }
    if cursor != bytes.len() || extra.len() != PAYLOAD_BYTES {
        return Err(VaultNativeStatus::Internal);
    }
    Ok(extra)
}

#[cfg(test)]
mod tests;

mod abi;
pub use abi::*;
