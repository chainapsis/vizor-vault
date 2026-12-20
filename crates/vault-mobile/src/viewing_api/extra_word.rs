//! Extra-word input capability and hidden-context open/close owner.
//!
//! Rust owns the one-use 32-byte input capability, retry-after-cleanup gate,
//! sleep-inclusive 120-second attempt deadline, prepare -> commit order,
//! cancel-by-wake draining, and user-close ordering (input first, then hidden
//! context). Extra-word bytes are never stored here: valid input transfers into
//! the single `HiddenAuthorization` inside `ViewingOwner::pending_hidden` and
//! raw buffers are zeroized on every exit. No passphrase, length, hash, or
//! hidden-wallet existence signal ever enters a snapshot, effect, log, error,
//! or `Debug` output.
//!
//! Additive ABI: reuses S5a's `LIFECYCLE_EFFECT_SETUP_CHANGED` (bit 31) and
//! its snapshot/ack pattern. No new effect bit and no new lifecycle event.
//! Bit 31 is shared by the setup, extra-word and addition owners. When native
//! sees bit 31 it reads every live owner's snapshot and runs each pending
//! action; each owner has its own `ack(ticket, revision)` and a pending action
//! of one owner is never hidden or cleared by another owner's snapshot or ack.

use super::{
    admission::*, auto_lock::AutoLockEvent, cleanup_deadline::CleanupDeadline, lifecycle::*,
    passphrase_context, private_work::VAULT_WORK_CREDENTIAL,
    setup_flow::LIFECYCLE_EFFECT_SETUP_CHANGED, *,
};
use crate::VaultNativeStatus;
use vault_store::native_vault::PAYLOAD_BYTES;
use vault_store::passphrase::MAX_RAW_PASSPHRASE_BYTES;
use zeroize::{Zeroize, Zeroizing};

pub const VAULT_EXTRA_WORD_PHASE_INPUT: u32 = 1;
pub const VAULT_EXTRA_WORD_PHASE_PREPARING: u32 = 2;
pub const VAULT_EXTRA_WORD_PHASE_COMMITTING: u32 = 3;
pub const VAULT_EXTRA_WORD_PHASE_RETRY_CLEANUP: u32 = 4;
pub const VAULT_EXTRA_WORD_PHASE_CANCELLING: u32 = 5;
pub const VAULT_EXTRA_WORD_PHASE_CLOSING_CONTEXT: u32 = 6;
pub const VAULT_EXTRA_WORD_PHASE_OPENED: u32 = 7;
pub const VAULT_EXTRA_WORD_PHASE_CANCELLED: u32 = 8;
pub const VAULT_EXTRA_WORD_PHASE_CLOSED: u32 = 9;
pub const VAULT_EXTRA_WORD_PHASE_FAILED: u32 = 10;

pub const VAULT_EXTRA_WORD_ACTION_INPUT: u32 = 1;
pub const VAULT_EXTRA_WORD_ACTION_PREPARE: u32 = 1 << 1;
pub const VAULT_EXTRA_WORD_ACTION_COMMIT: u32 = 1 << 2;
pub const VAULT_EXTRA_WORD_ACTION_CANCEL: u32 = 1 << 3;
pub const VAULT_EXTRA_WORD_ACTION_CLOSE_CONTEXT: u32 = 1 << 4;
pub const VAULT_EXTRA_WORD_ACTION_RETIRE: u32 = 1 << 5;

pub const VAULT_EXTRA_WORD_FEEDBACK_NONE: u32 = 0;
pub const VAULT_EXTRA_WORD_FEEDBACK_MISMATCH: u32 = 1;
pub const VAULT_EXTRA_WORD_FEEDBACK_INVALID: u32 = 2;
pub const VAULT_EXTRA_WORD_FEEDBACK_LIMIT: u32 = 3;

pub const VAULT_EXTRA_WORD_OUTCOME_NONE: u32 = 0;
pub const VAULT_EXTRA_WORD_OUTCOME_OPENED: u32 = 1;
pub const VAULT_EXTRA_WORD_OUTCOME_CANCELLED: u32 = 2;
pub const VAULT_EXTRA_WORD_OUTCOME_CLOSED: u32 = 3;
pub const VAULT_EXTRA_WORD_OUTCOME_ABSENT: u32 = 4;
pub const VAULT_EXTRA_WORD_OUTCOME_BUSY: u32 = 5;
pub const VAULT_EXTRA_WORD_OUTCOME_INACTIVE: u32 = 6;
pub const VAULT_EXTRA_WORD_OUTCOME_EXPIRED: u32 = 7;
pub const VAULT_EXTRA_WORD_OUTCOME_DENIED: u32 = 8;
pub const VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE: u32 = 9;
pub const VAULT_EXTRA_WORD_OUTCOME_STORAGE: u32 = 10;
pub const VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN: u32 = 11;
pub const VAULT_EXTRA_WORD_OUTCOME_STALE: u32 = 12;
pub const VAULT_EXTRA_WORD_OUTCOME_INVALID_REQUEST: u32 = 13;

pub const VAULT_EXTRA_WORD_FLAG_CAPABILITY_READY: u32 = 1;
pub const VAULT_EXTRA_WORD_FLAG_CONTEXT_ACTIVE: u32 = 2;
pub const VAULT_EXTRA_WORD_FLAG_RETRYING: u32 = 4;
pub const VAULT_EXTRA_WORD_FLAG_CLOSING_AFTER_INPUT: u32 = 8;
pub const VAULT_EXTRA_WORD_FLAG_CLEANUP_UNCERTAIN: u32 = 16;
pub const VAULT_EXTRA_WORD_FLAG_RETIRED: u32 = 32;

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
const ATTEMPT_TIMEOUT_MS: u64 = 120_000;
const CANCEL_TIMEOUT_MS: u64 = 120_000;
const RETRY_FIRST_MS: u64 = 10;
const RETRY_MAX_MS: u64 = 1_000;

/// Public snapshot of one extra-word flow. Contains only fixed public integers;
/// no capability, context token, passphrase, length, or hidden-existence flag.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultExtraWordSnapshot {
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
            Self::Input => VAULT_EXTRA_WORD_PHASE_INPUT,
            Self::Preparing => VAULT_EXTRA_WORD_PHASE_PREPARING,
            Self::Committing => VAULT_EXTRA_WORD_PHASE_COMMITTING,
            Self::RetryCleanup => VAULT_EXTRA_WORD_PHASE_RETRY_CLEANUP,
            Self::Cancelling => VAULT_EXTRA_WORD_PHASE_CANCELLING,
            Self::ClosingContext => VAULT_EXTRA_WORD_PHASE_CLOSING_CONTEXT,
            Self::Opened => VAULT_EXTRA_WORD_PHASE_OPENED,
            Self::Cancelled => VAULT_EXTRA_WORD_PHASE_CANCELLED,
            Self::Closed => VAULT_EXTRA_WORD_PHASE_CLOSED,
            Self::Failed => VAULT_EXTRA_WORD_PHASE_FAILED,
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
            Self::User | Self::AuthCancelled => VAULT_EXTRA_WORD_OUTCOME_CANCELLED,
            Self::Denied => VAULT_EXTRA_WORD_OUTCOME_DENIED,
            Self::Unavailable => VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE,
            Self::Storage | Self::CommitFailed => VAULT_EXTRA_WORD_OUTCOME_STORAGE,
            Self::Lock | Self::Background | Self::Destroy | Self::Cover => {
                VAULT_EXTRA_WORD_OUTCOME_INACTIVE
            }
            Self::Expired => VAULT_EXTRA_WORD_OUTCOME_EXPIRED,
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
struct ExtraWordFlow {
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

impl ExtraWordFlow {
    fn new(ticket: u64, capability: Zeroizing<[u8; CAPABILITY_BYTES]>, now_ms: u64) -> Self {
        Self {
            ticket,
            phase: Phase::Input,
            action: VAULT_EXTRA_WORD_ACTION_INPUT,
            revision: 1,
            unacked: true,
            resend: false,
            outcome: VAULT_EXTRA_WORD_OUTCOME_NONE,
            feedback: VAULT_EXTRA_WORD_FEEDBACK_NONE,
            now_ms,
            capability: Some(capability),
            context_token: None,
            attempt_deadline_ms: None,
            cleanup_deadline: None,
            retry_at_ms: 0,
            retry_delay_ms: RETRY_FIRST_MS,
            retry_feedback: VAULT_EXTRA_WORD_FEEDBACK_NONE,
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

    fn snapshot(&self) -> VaultExtraWordSnapshot {
        let mut flags = 0;
        if self.capability.is_some() {
            flags |= VAULT_EXTRA_WORD_FLAG_CAPABILITY_READY;
        }
        if self.context_token.is_some() || self.context_active {
            flags |= VAULT_EXTRA_WORD_FLAG_CONTEXT_ACTIVE;
        }
        if self.phase == Phase::RetryCleanup
            || self.retry_feedback != VAULT_EXTRA_WORD_FEEDBACK_NONE
        {
            flags |= VAULT_EXTRA_WORD_FLAG_RETRYING;
        }
        if self.close_after_cleanup {
            flags |= VAULT_EXTRA_WORD_FLAG_CLOSING_AFTER_INPUT;
        }
        if self.cleanup_uncertain {
            flags |= VAULT_EXTRA_WORD_FLAG_CLEANUP_UNCERTAIN;
        }
        if self.retired {
            flags |= VAULT_EXTRA_WORD_FLAG_RETIRED;
        }
        VaultExtraWordSnapshot {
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
        self.retry_feedback = VAULT_EXTRA_WORD_FEEDBACK_NONE;
        self.context_active = false;
        self.context_drained = true;
        self.phase = phase;
        self.outcome = outcome;
        self.action = VAULT_EXTRA_WORD_ACTION_RETIRE;
        self.bump();
    }

    fn enter_cancelling(&mut self, reason: CancelReason, now_ms: u64) {
        self.wipe_capability();
        self.attempt_deadline_ms = None;
        self.retry_feedback = VAULT_EXTRA_WORD_FEEDBACK_NONE;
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
        self.action = VAULT_EXTRA_WORD_ACTION_CANCEL;
        self.bump();
    }

    fn current_reply(&self) -> u32 {
        if self.phase.terminal() {
            self.outcome
        } else if self.cleanup_uncertain {
            VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN
        } else if self.phase == Phase::Cancelling
            && self.cancel_reason == Some(CancelReason::CommitFailed)
        {
            VAULT_EXTRA_WORD_OUTCOME_STORAGE
        } else {
            self.outcome
        }
    }
}

impl Drop for ExtraWordFlow {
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
pub(crate) struct ExtraWordFlows {
    flow: Option<ExtraWordFlow>,
    orphan: Option<OrphanedClosingContext>,
}

impl ExtraWordFlows {
    pub(crate) fn active(&self) -> bool {
        self.flow.as_ref().is_some_and(ExtraWordFlow::active)
    }

    pub(super) fn pending_effect(&self) -> bool {
        self.flow
            .as_ref()
            .is_some_and(ExtraWordFlow::pending_effect)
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
        reply: VAULT_EXTRA_WORD_OUTCOME_INVALID_REQUEST,
        ..VaultLifecycleResult::new(0, 0)
    }
}

fn result_for(flow: &ExtraWordFlow, reply: u32, now_ms: u64) -> VaultLifecycleResult {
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
    if owner.camera_permission.has_pending_effect()
        && result.effects & camera_permission::LIFECYCLE_EFFECT_PERMISSION_CHANGED == 0
    {
        result.effects |= camera_permission::LIFECYCLE_EFFECT_PERMISSION_CHANGED;
    }
    if owner.operation.pending_effect()
        || owner.biometric_settings.pending_effect()
        || owner.presentation_write.pending_effect()
    {
        result.effects |= operation::LIFECYCLE_EFFECT_CREDENTIAL_CHANGED;
    }
    if owner.setup.pending_effect()
        || owner.extra_word.pending_effect()
        || owner.addition.pending_effect()
    {
        result.effects |= LIFECYCLE_EFFECT_SETUP_CHANGED;
    }
    lifecycle::wait(owner, now_ms, result);
}

fn erase_after_panic() {
    if !cleanup_if_poisoned() {
        // A panic outside a poisoned mutex still erases this owner's secrets
        // and latches a cleanup fault instead of resuming.
        let faulted = healthy_lock().ok().map(|mut owner| {
            if let Some(flow) = owner.extra_word.flow.as_mut() {
                flow.wipe_capability();
                flow.feedback = VAULT_EXTRA_WORD_FEEDBACK_NONE;
            }
            owner.extra_word.flow = None;
            owner.pending_hidden = None;
            owner.session_control.report_cleanup_fault();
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
        let Some(flow) = owner.extra_word.flow.as_mut() else {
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
                .pending_hidden
                .as_ref()
                .is_some_and(|pending| *pending.token == token_bytes);
            let closing_ours = owner
                .closing_hidden
                .as_ref()
                .filter(|closing| *closing.token == token_bytes);
            let active_ours = owner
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
            } else if owner.closing_hidden.is_some() {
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
                    .extra_word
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
    let ViewingOwner {
        extra_word,
        session_control,
        ..
    } = &mut *owner;
    let Some(flow) = extra_word.flow.as_mut() else {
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
                flow.outcome = VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN;
                session_control.report_cleanup_fault();
                flow.bump();
            }
        }
        _ => {
            // A failed cancel never loses its token: keep retrying the exact
            // context until it is gone before the terminal state can wipe it.
            if !flow.cleanup_uncertain {
                flow.cleanup_uncertain = true;
                flow.outcome = VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN;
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
        let Some(flow) = owner.extra_word.flow.as_mut() else {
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
                outcome: VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN,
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
                            outcome: VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN,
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
            let Some(flow) = owner.extra_word.flow.as_mut() else {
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
                    flow.retry_feedback = VAULT_EXTRA_WORD_FEEDBACK_NONE;
                    flow.cleanup_deadline = None;
                    flow.retry_at_ms = 0;
                    flow.retry_delay_ms = RETRY_FIRST_MS;
                    flow.input_cleanup_done = false;
                    flow.context_drained = true;
                    flow.context_active = false;
                    flow.now_ms = now_ms;
                    flow.phase = Phase::Input;
                    flow.action = VAULT_EXTRA_WORD_ACTION_INPUT;
                    flow.bump();
                }
                Err(_) => {
                    flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE);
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
                Some((Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN)),
            );
        }
        Advance::Terminal { phase, outcome } => {
            let Ok(mut owner) = healthy_lock() else {
                return;
            };
            let Some(flow) = owner.extra_word.flow.as_mut().filter(|flow| {
                flow.ticket == ticket
                    && matches!(flow.phase, Phase::Cancelling | Phase::RetryCleanup)
            }) else {
                return;
            };
            if flow.retired {
                owner.extra_word.flow = None;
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
    let ViewingOwner {
        extra_word,
        session_control,
        ..
    } = &mut *owner;
    let Some(flow) = extra_word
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
            flow.retry_feedback = VAULT_EXTRA_WORD_FEEDBACK_NONE;
            flow.context_active = false;
            flow.context_drained = true;
            flow.now_ms = now_ms;
            flow.phase = Phase::ClosingContext;
            flow.action = VAULT_EXTRA_WORD_ACTION_CLOSE_CONTEXT;
            flow.close_terminal = terminal;
            // While the session owes a close step only its wake drives the
            // answer. Without one, ask once with the 1 ms wake.
            flow.close_asked = had_context;
            flow.outcome = if had_context {
                VAULT_EXTRA_WORD_OUTCOME_NONE
            } else {
                VAULT_EXTRA_WORD_OUTCOME_ABSENT
            };
            flow.bump();
        }
        Err(_) => {
            flow.cleanup_uncertain = true;
            flow.now_ms = now_ms;
            session_control.report_cleanup_fault();
            flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN);
        }
    }
}

fn handle_close_reply(ticket: u64) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    let generation = owner.generation;
    let close_ticket = owner
        .extra_word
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
    let reply = owner.session_control.reply(close_ticket, generation);
    if reply == 0 {
        return;
    }
    owner.session_control.answered(close_ticket);
    let ViewingOwner {
        extra_word,
        session_control,
        ..
    } = &mut *owner;
    let Some(flow) = extra_word
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket && flow.phase == Phase::ClosingContext)
    else {
        return;
    };
    match reply {
        LIFECYCLE_REPLY_CLOSED => match flow.close_terminal {
            Some((phase, outcome)) => flow.set_terminal(phase, outcome),
            None => flow.set_terminal(Phase::Closed, VAULT_EXTRA_WORD_OUTCOME_CLOSED),
        },
        LIFECYCLE_REPLY_NOT_OPEN => match flow.close_terminal {
            Some((phase, outcome)) => flow.set_terminal(phase, outcome),
            None => flow.set_terminal(Phase::Closed, VAULT_EXTRA_WORD_OUTCOME_ABSENT),
        },
        LIFECYCLE_REPLY_INTERRUPTED => match flow.close_terminal {
            Some((phase, outcome)) => flow.set_terminal(phase, outcome),
            None => flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_INACTIVE),
        },
        _ => {
            flow.cleanup_uncertain = true;
            session_control.report_cleanup_fault();
            flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN);
        }
    }
}

pub(super) fn observe(owner: &mut ViewingOwner, event: AutoLockEvent, now_ms: u64, lock: bool) {
    owner.extra_word.observe(event, now_ms, lock);
}

pub(super) fn detached(now_ms: u64) -> bool {
    let Ok(mut owner) = healthy_lock() else {
        return false;
    };
    let Some(flow) = owner.extra_word.flow.as_mut() else {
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
    let Some(orphan) = owner.extra_word.orphan.as_ref() else {
        return;
    };
    let token = *orphan.token;
    let Some(closing) = owner
        .closing_hidden
        .as_ref()
        .filter(|closing| *closing.token == token)
    else {
        owner.extra_word.orphan = None;
        return;
    };
    if closing.kind != ClosingKind::ContextCancel {
        owner.extra_word.orphan = None;
        return;
    }
    if !closing.has_claims() {
        owner.closing_hidden = None;
        owner.extra_word.orphan = None;
        return;
    }
    if now_ms < orphan.retry_at_ms && !orphan.deadline.due(now_ms) {
        return;
    }
    let mut fault = false;
    if let Some(orphan) = owner.extra_word.orphan.as_mut() {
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
        owner.session_control.report_cleanup_fault();
    }
}

pub(super) fn follow(now_ms: u64, result: &mut VaultLifecycleResult) {
    let mut work: Option<(u64, bool, bool)> = None;
    let mut active = false;
    {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        if owner.extra_word.orphan.is_some() {
            active = true;
            drain_orphaned_closing(&mut owner, now_ms);
        }
        let ViewingOwner { extra_word, .. } = &mut *owner;
        if let Some(flow) = extra_word.flow.as_mut() {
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
                    flow.action = VAULT_EXTRA_WORD_ACTION_COMMIT;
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
    if let Some((ticket, drain_due, check_close)) = work {
        if drain_due {
            drain_context_step(ticket, now_ms);
        }
        maybe_advance_after_cleanup(ticket, now_ms);
        if check_close {
            handle_close_reply(ticket);
        }
    }
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    merge_owner_result(&mut owner, now_ms, result);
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
    let Some(flow) = owner.extra_word.flow.as_mut() else {
        return;
    };
    if flow.ticket != ticket {
        return;
    }
    flow.wipe_capability();
    flow.retired = true;
    let now_ms = flow.now_ms;
    let cleanup_deadline = flow
        .cleanup_deadline
        .unwrap_or_else(|| CleanupDeadline::new(now_ms, now_ms.saturating_add(CANCEL_TIMEOUT_MS)));
    let token = flow.context_token.take().map(|value| *value);
    let closing_ticket = (flow.phase == Phase::ClosingContext && flow.close_ticket != 0)
        .then_some(flow.close_ticket);
    if let Some(close_ticket) = closing_ticket {
        owner.session_control.answered(close_ticket);
    }
    let active_ours = token.is_some_and(|token| {
        owner
            .active_hidden
            .as_ref()
            .is_some_and(|active| *active.token == token)
    });
    if active_ours && session::request_close_locked(owner, now_ms).is_err() {
        owner.session_control.report_cleanup_fault();
    }
    // The registered work is gone, so the visible flow ends at once. A context
    // a worker still claims stays in the closing slot until that claim drains.
    owner.extra_word.flow = None;
    if active_ours {
        return;
    }
    let Some(token) = token else {
        return;
    };
    let pending_ours = owner
        .pending_hidden
        .as_ref()
        .is_some_and(|pending| *pending.token == token);
    if pending_ours {
        if !pending_has_claims(owner.pending_hidden.as_ref().expect("checked above")) {
            owner.pending_hidden = None;
            return;
        }
        let pending = owner.pending_hidden.take().expect("checked above");
        owner.closing_hidden = Some(ClosingHiddenContext {
            token: pending.token,
            authorization: pending.authorization,
            identity: pending.staged,
            kind: ClosingKind::ContextCancel,
            round_closing: None,
        });
        owner.extra_word.orphan = Some(OrphanedClosingContext {
            token: Zeroizing::new(token),
            retry_at_ms: now_ms.saturating_add(RETRY_FIRST_MS),
            retry_delay_ms: RETRY_FIRST_MS.saturating_mul(2).min(RETRY_MAX_MS),
            deadline: cleanup_deadline,
            uncertain: false,
        });
        return;
    }
    let closing_kind = owner
        .closing_hidden
        .as_ref()
        .filter(|closing| *closing.token == token)
        .map(|closing| closing.kind);
    let Some(kind) = closing_kind else {
        return;
    };
    if kind != ClosingKind::ContextCancel {
        if owner
            .extra_word
            .orphan
            .as_ref()
            .is_some_and(|orphan| *orphan.token == token)
        {
            owner.extra_word.orphan = None;
        }
        return;
    }
    if owner
        .closing_hidden
        .as_ref()
        .is_some_and(ClosingHiddenContext::has_claims)
    {
        owner.extra_word.orphan = Some(OrphanedClosingContext {
            token: Zeroizing::new(token),
            retry_at_ms: now_ms.saturating_add(RETRY_FIRST_MS),
            retry_delay_ms: RETRY_FIRST_MS.saturating_mul(2).min(RETRY_MAX_MS),
            deadline: cleanup_deadline,
            uncertain: false,
        });
    } else {
        owner.closing_hidden = None;
        if owner
            .extra_word
            .orphan
            .as_ref()
            .is_some_and(|orphan| *orphan.token == token)
        {
            owner.extra_word.orphan = None;
        }
    }
}

// ---------------------------------------------------------------------------
// C ABI.
// ---------------------------------------------------------------------------

/// Starts one untimed extra-word input flow on a live `VAULT_WORK_CREDENTIAL`
/// ticket. The 120-second attempt deadline starts only on an accepted submit.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_begin(
    ticket: u64,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || {
        if ticket == 0
            || facts & !KNOWN_FACTS != 0
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let mut owner = match healthy_lock() {
            Ok(value) => value,
            Err(_) => return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal),
        };
        if facts & VAULT_FACT_CLEANUP_FAULT != 0 || owner.session_control.cleanup_faulted() {
            return refused_result(VAULT_EXTRA_WORD_OUTCOME_STORAGE);
        }
        match admission::decide_start(&owner, facts) {
            VAULT_ADMISSION_OK => {}
            VAULT_ADMISSION_STORAGE => return refused_result(VAULT_EXTRA_WORD_OUTCOME_STORAGE),
            VAULT_ADMISSION_INACTIVE => return refused_result(VAULT_EXTRA_WORD_OUTCOME_INACTIVE),
            _ => return refused_result(VAULT_EXTRA_WORD_OUTCOME_BUSY),
        }
        if facts & VAULT_FACT_UNCOVERED == 0 {
            return refused_result(VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE);
        }
        if !owner.private_work.live_kind(ticket, VAULT_WORK_CREDENTIAL) {
            return refused_result(VAULT_EXTRA_WORD_OUTCOME_STALE);
        }
        if owner.extra_word.active()
            || owner.addition.active()
            || owner.operation.active()
            || owner.biometric_settings.active()
            || owner.presentation_write.active()
            || owner.protected.slot_busy()
            || owner.pending_hidden.is_some()
            || owner.active_hidden.is_some()
            || owner.closing_hidden.is_some()
        {
            return refused_result(VAULT_EXTRA_WORD_OUTCOME_BUSY);
        }
        if owner.base_ready.is_none() {
            return refused_result(VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE);
        }
        let capability = match mint_capability() {
            Ok(value) => value,
            Err(_) => return refused_result(VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE),
        };
        let flow = ExtraWordFlow::new(ticket, capability, now_ms);
        let result = result_for(&flow, VAULT_EXTRA_WORD_OUTCOME_NONE, now_ms);
        owner.extra_word.flow = Some(flow);
        result
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_snapshot(ticket: u64) -> VaultExtraWordSnapshot {
    catch_unwind(|| {
        let Ok(owner) = healthy_lock() else {
            return VaultExtraWordSnapshot::default();
        };
        owner
            .extra_word
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket && ticket != 0)
            .map(ExtraWordFlow::snapshot)
            .unwrap_or_default()
    })
    .unwrap_or_default()
}

/// Copies the active one-use 32-byte input capability into `out[32]`.
/// Refused during retry cleanup so a new capability is never readable before
/// cleanup completes.
///
/// # Safety
/// `out` must be valid for writing 32 bytes for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_extra_word_token(ticket: u64, out: *mut u8) -> VaultNativeStatus {
    catch_unwind(AssertUnwindSafe(|| {
        if ticket == 0 || out.is_null() {
            return VaultNativeStatus::InvalidInput;
        }
        let owner = match healthy_lock() {
            Ok(value) => value,
            Err(status) => return status,
        };
        let Some(flow) = owner
            .extra_word
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket)
        else {
            return VaultNativeStatus::ViewingStale;
        };
        if flow.phase != Phase::Input || flow.retired || !owner.private_work.live(ticket) {
            return VaultNativeStatus::Pending;
        }
        let Some(capability) = flow.capability.as_ref() else {
            return VaultNativeStatus::Pending;
        };
        // SAFETY: `out` is non-null and the caller guarantees 32 writable bytes.
        unsafe {
            std::ptr::copy_nonoverlapping(capability.as_ptr(), out, CAPABILITY_BYTES);
        }
        VaultNativeStatus::Ok
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

/// Submits one extra-word pair against the exact one-use capability.
///
/// # Safety
/// `token` must remain valid for `token_len` bytes, and each nonempty input
/// buffer must remain valid, readable, and unchanged for its exact length
/// during this call. A zero-length input may use a null pointer. Native clears
/// its mutable source buffers on return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_extra_word_submit(
    ticket: u64,
    token: *const u8,
    token_len: usize,
    first: *const u8,
    first_len: usize,
    confirmation: *const u8,
    confirmation_len: usize,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || {
        if ticket == 0
            || token.is_null()
            || token_len != CAPABILITY_BYTES
            || (first_len != 0 && first.is_null())
            || (confirmation_len != 0 && confirmation.is_null())
            || facts & !KNOWN_FACTS != 0
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        // SAFETY: Checked non-null and exact 32-byte length above.
        let supplied_token = unsafe { std::slice::from_raw_parts(token, CAPABILITY_BYTES) };
        let under_cover = {
            let mut owner = match healthy_lock() {
                Ok(value) => value,
                Err(_) => return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal),
            };
            let live = owner.private_work.live(ticket);
            let admitted = owner.auto_lock.admitted();
            let Some(flow) = owner
                .extra_word
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.phase != Phase::Input || flow.cancel_reason.is_some() {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_CANCELLED, now_ms);
            }
            if !live || flow.retired {
                let result = result_for(flow, VAULT_EXTRA_WORD_OUTCOME_CANCELLED, now_ms);
                flow.wipe_capability();
                owner.extra_word.flow = None;
                return result;
            }
            if facts & VAULT_FACT_FOREGROUND == 0 || facts & VAULT_FACT_UNCOVERED == 0 || !admitted
            {
                let reason =
                    if facts & VAULT_FACT_UNCOVERED == 0 && facts & VAULT_FACT_FOREGROUND != 0 {
                        CancelReason::Cover
                    } else {
                        CancelReason::Background
                    };
                flow.enter_cancelling(reason, now_ms);
                Some(result_for(flow, reason.outcome(), now_ms))
            } else {
                let Some(stored) = flow.capability.as_ref() else {
                    return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_CANCELLED, now_ms);
                };
                if !constant_time_equal(stored.as_slice(), supplied_token) {
                    return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_CANCELLED, now_ms);
                }
                // One-use capability is spent and zeroized before reading any input.
                flow.wipe_capability();
                None
            }
        };
        if let Some(result) = under_cover {
            return result;
        }
        let enter_retry = |feedback: u32| -> VaultLifecycleResult {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let Some(flow) = owner
                .extra_word
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
            };
            if flow.phase != Phase::Input || flow.retired || flow.cancel_reason.is_some() {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_CANCELLED, now_ms);
            }
            flow.now_ms = now_ms;
            flow.retry_feedback = feedback;
            flow.input_cleanup_done = false;
            flow.context_drained = true;
            flow.context_active = false;
            flow.cleanup_deadline = now_ms
                .checked_add(CANCEL_TIMEOUT_MS)
                .map(|base_ms| CleanupDeadline::new(now_ms, base_ms));
            flow.retry_at_ms = 0;
            flow.retry_delay_ms = RETRY_FIRST_MS;
            flow.phase = Phase::RetryCleanup;
            flow.action = VAULT_EXTRA_WORD_ACTION_CANCEL;
            flow.bump();
            result_for(flow, VAULT_EXTRA_WORD_OUTCOME_NONE, now_ms)
        };
        if first_len > MAX_RAW_PASSPHRASE_BYTES || confirmation_len > MAX_RAW_PASSPHRASE_BYTES {
            return enter_retry(VAULT_EXTRA_WORD_FEEDBACK_LIMIT);
        }
        let first = if first_len == 0 {
            Zeroizing::new(Vec::new())
        } else {
            // SAFETY: Nonzero length and non-null pointer were checked above.
            Zeroizing::new(unsafe { std::slice::from_raw_parts(first, first_len) }.to_vec())
        };
        let confirmation = if confirmation_len == 0 {
            Zeroizing::new(Vec::new())
        } else {
            // SAFETY: Nonzero length and non-null pointer were checked above.
            Zeroizing::new(
                unsafe { std::slice::from_raw_parts(confirmation, confirmation_len) }.to_vec(),
            )
        };
        let passphrase = match passphrase_context::parse_passphrase_pair(first, confirmation) {
            Ok(value) => value,
            Err(VaultNativeStatus::PassphraseMismatch) => {
                return enter_retry(VAULT_EXTRA_WORD_FEEDBACK_MISMATCH);
            }
            Err(VaultNativeStatus::InvalidInput) => {
                return enter_retry(VAULT_EXTRA_WORD_FEEDBACK_INVALID);
            }
            Err(VaultNativeStatus::ResourceLimit) => {
                return enter_retry(VAULT_EXTRA_WORD_FEEDBACK_LIMIT);
            }
            Err(_) => return enter_retry(VAULT_EXTRA_WORD_FEEDBACK_INVALID),
        };
        let Some(deadline) = now_ms.checked_add(ATTEMPT_TIMEOUT_MS) else {
            return invalid_result();
        };
        let context_token = match passphrase_context::begin_and_install_authorization(passphrase) {
            Ok(token) => token,
            Err(status) => {
                let (phase, outcome) = match status {
                    VaultNativeStatus::Pending => (Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_BUSY),
                    VaultNativeStatus::ViewingUnavailable | VaultNativeStatus::Unavailable => {
                        (Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE)
                    }
                    _ => (Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_STORAGE),
                };
                let Ok(mut owner) = healthy_lock() else {
                    return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                };
                let Some(flow) = owner
                    .extra_word
                    .flow
                    .as_mut()
                    .filter(|flow| flow.ticket == ticket)
                else {
                    return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
                };
                if flow.phase != Phase::Input || flow.cancel_reason.is_some() {
                    let reply = flow.current_reply();
                    return result_for(flow, reply, now_ms);
                }
                flow.set_terminal(phase, outcome);
                return result_for(flow, outcome, now_ms);
            }
        };
        #[cfg(test)]
        AFTER_SUBMIT_INSTALL.with(|hook| {
            if let Some(hook) = hook.borrow_mut().take() {
                hook();
            }
        });
        let mut abort_token = Some(context_token);
        let mut abort_reply = refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
        {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let live = owner.private_work.live(ticket);
            if let Some(flow) = owner
                .extra_word
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            {
                if flow.phase != Phase::Input || flow.cancel_reason.is_some() {
                    abort_reply = refused_result(VAULT_EXTRA_WORD_OUTCOME_CANCELLED);
                } else if !live || flow.retired {
                    flow.wipe_capability();
                    owner.extra_word.flow = None;
                    abort_reply = refused_result(VAULT_EXTRA_WORD_OUTCOME_CANCELLED);
                } else {
                    flow.context_token = abort_token.take();
                    flow.context_drained = false;
                    flow.context_active = false;
                    flow.feedback = VAULT_EXTRA_WORD_FEEDBACK_NONE;
                    flow.attempt_deadline_ms = Some(deadline);
                    flow.now_ms = now_ms;
                    flow.phase = Phase::Preparing;
                    flow.action = VAULT_EXTRA_WORD_ACTION_PREPARE;
                    flow.bump();
                    return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_NONE, now_ms);
                }
            }
        }
        if let Some(orphan) = abort_token {
            let mut handle = VaultNativeToken { bytes: *orphan };
            let _ = passphrase_context::cancel_inner(&handle);
            handle.zeroize();
        }
        abort_reply
    })
}

/// Worker step for `ACTION_PREPARE`: borrows the protected payload only for
/// derivation, then stages the viewing identity without retaining the seed.
///
/// # Safety
/// `payload` must remain valid, readable, and unchanged for exactly `len`
/// bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_extra_word_prepare(
    ticket: u64,
    revision: u32,
    payload: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || {
        if ticket == 0
            || payload.is_null()
            || len != PAYLOAD_BYTES
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let mut immediate = None;
        let mut context_bytes = Zeroizing::new([0u8; HANDLE_BYTES]);
        {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let live = owner.private_work.live(ticket);
            let Some(flow) = owner
                .extra_word
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.phase != Phase::Preparing
                || flow.revision != revision
                || flow.action != VAULT_EXTRA_WORD_ACTION_PREPARE
            {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STALE, now_ms);
            }
            if flow.retired {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_INACTIVE, now_ms);
            }
            if !live || flow.cancel_reason.is_some() {
                if flow.cancel_reason.is_none() {
                    flow.enter_cancelling(CancelReason::Lock, now_ms);
                }
                immediate = Some(result_for(
                    flow,
                    flow.cancel_reason
                        .map_or(VAULT_EXTRA_WORD_OUTCOME_INACTIVE, CancelReason::outcome),
                    now_ms,
                ));
            } else if flow
                .attempt_deadline_ms
                .is_some_and(|deadline| now_ms >= deadline)
            {
                flow.enter_cancelling(CancelReason::Expired, now_ms);
                immediate = Some(result_for(flow, VAULT_EXTRA_WORD_OUTCOME_EXPIRED, now_ms));
            } else if let Some(token) = flow.context_token.as_ref() {
                context_bytes = Zeroizing::new(**token);
            } else {
                flow.enter_cancelling(CancelReason::Storage, now_ms);
                immediate = Some(result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STORAGE, now_ms));
            }
        }
        if let Some(result) = immediate {
            let reply = result.reply;
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
            return finalize_after_worker(ticket, reply, now_ms);
        }
        let mut handle = VaultNativeToken {
            bytes: *context_bytes,
        };
        // SAFETY: `payload` is non-null and exactly `PAYLOAD_BYTES` long.
        let status = passphrase_context::prepare_inner(&handle, unsafe {
            std::slice::from_raw_parts(payload, len)
        });
        handle.zeroize();
        let should_drain = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let live = owner.private_work.live(ticket);
            let Some(flow) = owner
                .extra_word
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.phase != Phase::Preparing || flow.revision != revision {
                return result_for(flow, flow.current_reply(), now_ms);
            }
            if flow.retired && flow.phase != Phase::Cancelling {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_INACTIVE, now_ms);
            }
            if !live || flow.cancel_reason.is_some() {
                if flow.cancel_reason.is_none() {
                    flow.enter_cancelling(CancelReason::Lock, now_ms);
                }
                true
            } else if flow
                .attempt_deadline_ms
                .is_some_and(|deadline| now_ms >= deadline)
            {
                flow.enter_cancelling(CancelReason::Expired, now_ms);
                true
            } else if status == VaultNativeStatus::Ok {
                flow.phase = Phase::Committing;
                flow.action = VAULT_EXTRA_WORD_ACTION_COMMIT;
                flow.bump();
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_NONE, now_ms);
            } else {
                let reason = match status {
                    VaultNativeStatus::Unavailable | VaultNativeStatus::ViewingUnavailable => {
                        CancelReason::Unavailable
                    }
                    _ => CancelReason::Storage,
                };
                flow.enter_cancelling(reason, now_ms);
                true
            }
        };
        if should_drain {
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        finalize_after_worker(ticket, 0, now_ms)
    })
}

/// Publishes the staged hidden viewing identity after native closed its
/// storage handle. A Pending commit retries with back-off inside the attempt
/// window; a failed commit cancels once and only latches a fault if its
/// cleanup remains unproved.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_commit(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || {
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let mut immediate = None;
        let mut context_bytes = Zeroizing::new([0u8; HANDLE_BYTES]);
        {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let live = owner.private_work.live(ticket);
            let Some(flow) = owner
                .extra_word
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.phase != Phase::Committing
                || flow.revision != revision
                || flow.action != VAULT_EXTRA_WORD_ACTION_COMMIT
            {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STALE, now_ms);
            }
            if flow.retired {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_INACTIVE, now_ms);
            }
            if !live || flow.cancel_reason.is_some() {
                if flow.cancel_reason.is_none() {
                    flow.enter_cancelling(CancelReason::Lock, now_ms);
                }
                immediate = Some(result_for(
                    flow,
                    flow.cancel_reason
                        .map_or(VAULT_EXTRA_WORD_OUTCOME_INACTIVE, CancelReason::outcome),
                    now_ms,
                ));
            } else if flow
                .attempt_deadline_ms
                .is_some_and(|deadline| now_ms >= deadline)
            {
                flow.enter_cancelling(CancelReason::Expired, now_ms);
                immediate = Some(result_for(flow, VAULT_EXTRA_WORD_OUTCOME_EXPIRED, now_ms));
            } else if flow.retry_at_ms > now_ms {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_NONE, now_ms);
            } else if let Some(token) = flow.context_token.as_ref() {
                context_bytes = Zeroizing::new(**token);
            } else {
                flow.enter_cancelling(CancelReason::CommitFailed, now_ms);
                immediate = Some(result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STORAGE, now_ms));
            }
        };
        if let Some(result) = immediate {
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
            let reply = result.reply;
            return finalize_after_worker(ticket, reply, now_ms);
        }
        let mut handle = VaultNativeToken {
            bytes: *context_bytes,
        };
        let status = passphrase_context::commit_inner(&handle);
        handle.zeroize();
        #[cfg(test)]
        AFTER_COMMIT_INNER.with(|hook| {
            if let Some(hook) = hook.borrow_mut().take() {
                hook();
            }
        });

        let mut end_retired = false;
        let finish = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let live = owner.private_work.live(ticket);
            let Some(flow) = owner
                .extra_word
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.phase == Phase::Cancelling
                || flow.retired
                || !live
                || flow.cancel_reason.is_some()
            {
                if status == VaultNativeStatus::Ok {
                    if flow.phase != Phase::Cancelling {
                        flow.enter_cancelling(CancelReason::Lock, now_ms);
                    }
                    // The context became active after a cancel or retirement.
                    // It must be closed through the session close path.
                    flow.context_active = true;
                    (false, true, 0)
                } else if flow.phase == Phase::Cancelling || flow.cancel_reason.is_some() {
                    (false, true, 0)
                } else {
                    end_retired = true;
                    (false, false, 0)
                }
            } else if flow.phase != Phase::Committing || flow.revision != revision {
                (false, false, flow.current_reply())
            } else if status == VaultNativeStatus::Ok {
                flow.set_terminal(Phase::Opened, VAULT_EXTRA_WORD_OUTCOME_OPENED);
                return result_for(flow, flow.outcome, now_ms);
            } else if status == VaultNativeStatus::Pending {
                let delay = flow.retry_delay_ms.clamp(RETRY_FIRST_MS, RETRY_MAX_MS);
                flow.retry_delay_ms = delay.saturating_mul(2).min(RETRY_MAX_MS);
                flow.retry_at_ms = now_ms.saturating_add(delay);
                flow.action = VAULT_EXTRA_WORD_ACTION_COMMIT;
                flow.bump();
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_NONE, now_ms);
            } else {
                flow.enter_cancelling(CancelReason::CommitFailed, now_ms);
                (true, true, VAULT_EXTRA_WORD_OUTCOME_STORAGE)
            }
        };
        let (_, drain, reply) = finish;
        if end_retired {
            if let Ok(mut owner) = healthy_lock() {
                work_ended(&mut owner, ticket);
            }
            return refused_result(VAULT_EXTRA_WORD_OUTCOME_INACTIVE);
        }
        if drain {
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        finalize_after_worker(ticket, reply, now_ms)
    })
}

fn finalize_after_worker(ticket: u64, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    let Ok(owner) = healthy_lock() else {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    };
    let Some(flow) = owner
        .extra_word
        .flow
        .as_ref()
        .filter(|flow| flow.ticket == ticket)
    else {
        return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
    };
    let reply = if reply != 0 {
        reply
    } else {
        flow.current_reply()
    };
    result_for(flow, reply, now_ms)
}

/// Reports an authentication/host failure (cancelled, denied, unavailable, or
/// storage) during preparing or committing; drains by wake before terminal.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_fail(
    ticket: u64,
    revision: u32,
    outcome: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || {
        let reason = match outcome {
            VAULT_EXTRA_WORD_OUTCOME_CANCELLED => CancelReason::AuthCancelled,
            VAULT_EXTRA_WORD_OUTCOME_DENIED => CancelReason::Denied,
            VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE => CancelReason::Unavailable,
            VAULT_EXTRA_WORD_OUTCOME_STORAGE => CancelReason::Storage,
            _ => return invalid_result(),
        };
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let drain = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let Some(flow) = owner
                .extra_word
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.phase.terminal() {
                return result_for(flow, flow.outcome, now_ms);
            }
            if flow.revision != revision
                || !matches!(flow.phase, Phase::Preparing | Phase::Committing)
            {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STALE, now_ms);
            }
            flow.enter_cancelling(reason, now_ms);
            true
        };
        if drain {
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        finalize_after_worker(ticket, 0, now_ms)
    })
}

/// User cancel. Wipes capability and drains any pending open by wake.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_cancel(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    }
    guarded(now_ms, || {
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let drain = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let Some(flow) = owner
                .extra_word
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                let outcome = if owner.session_control.cleanup_faulted() {
                    VAULT_EXTRA_WORD_OUTCOME_STORAGE
                } else {
                    VAULT_EXTRA_WORD_OUTCOME_ABSENT
                };
                return refused_result(outcome);
            };
            flow.now_ms = now_ms;
            if flow.phase.terminal() {
                return result_for(flow, flow.outcome, now_ms);
            }
            if flow.retired {
                return result_for(flow, flow.current_reply(), now_ms);
            }
            if flow.phase != Phase::Cancelling {
                flow.enter_cancelling(CancelReason::User, now_ms);
            }
            true
        };
        if drain {
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        finalize_after_worker(ticket, 0, now_ms)
    })
}

/// User close of a hidden wallet: closes the active extra-word input and
/// drains any pending open FIRST, and only after confirmed cleanup starts the
/// hidden-context close via `session::request_close`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_close(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    }
    guarded(now_ms, || {
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        enum ClosePath {
            StartInputFirst(bool),
            CloseContextNow,
            Already(VaultLifecycleResult),
        }
        let path = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            if owner.session_control.cleanup_faulted() {
                return refused_result(VAULT_EXTRA_WORD_OUTCOME_STORAGE);
            }
            match owner.extra_word.flow.as_mut() {
                Some(flow) if flow.ticket == ticket && flow.active() && !flow.retired => {
                    flow.now_ms = now_ms;
                    if flow.phase == Phase::ClosingContext {
                        ClosePath::Already(result_for(flow, VAULT_EXTRA_WORD_OUTCOME_NONE, now_ms))
                    } else {
                        flow.close_after_cleanup = true;
                        flow.enter_cancelling(CancelReason::User, now_ms);
                        flow.retry_at_ms = 0;
                        ClosePath::StartInputFirst(!flow.context_drained)
                    }
                }
                Some(flow) if flow.active() => {
                    ClosePath::Already(refused_result(VAULT_EXTRA_WORD_OUTCOME_BUSY))
                }
                _ => ClosePath::CloseContextNow,
            }
        };
        match path {
            ClosePath::Already(result) => result,
            ClosePath::StartInputFirst(drain) => {
                if drain {
                    drain_context_step(ticket, now_ms);
                    maybe_advance_after_cleanup(ticket, now_ms);
                }
                finalize_after_worker(ticket, 0, now_ms)
            }
            ClosePath::CloseContextNow => {
                let requested = session::request_close(now_ms);
                let Ok(mut owner) = healthy_lock() else {
                    return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                };
                let (close_ticket, had_context) = match requested {
                    Ok(value) => value,
                    Err(_) => return refused_result(VAULT_EXTRA_WORD_OUTCOME_STORAGE),
                };
                owner.session_control.close_granted(close_ticket);
                if let Some(flow) = owner
                    .extra_word
                    .flow
                    .as_mut()
                    .filter(|flow| flow.ticket == ticket)
                {
                    flow.now_ms = now_ms;
                    flow.close_ticket = close_ticket;
                    flow.phase = Phase::ClosingContext;
                    flow.action = VAULT_EXTRA_WORD_ACTION_CLOSE_CONTEXT;
                    flow.close_terminal = None;
                    flow.close_asked = had_context;
                    flow.wipe_context_token();
                    flow.context_active = false;
                    flow.context_drained = true;
                    flow.outcome = if had_context {
                        VAULT_EXTRA_WORD_OUTCOME_NONE
                    } else {
                        VAULT_EXTRA_WORD_OUTCOME_ABSENT
                    };
                    flow.bump();
                    let mut result = result_for(flow, flow.outcome, now_ms);
                    merge_direct_in_lock(&mut owner, now_ms, &mut result);
                    return result;
                }
                let mut result = VaultLifecycleResult {
                    ticket: close_ticket,
                    reply: if had_context {
                        0
                    } else {
                        LIFECYCLE_REPLY_NOT_OPEN
                    },
                    ..VaultLifecycleResult::new(0, 0)
                };
                merge_direct_in_lock(&mut owner, now_ms, &mut result);
                if !had_context {
                    result.wake_ms = result.wake_ms.max(1);
                }
                result
            }
        }
    })
}

/// Acknowledges delivery of the exact active snapshot revision.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_ack(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(|| {
        let outcome = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let Some(flow) = owner
                .extra_word
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket && ticket != 0)
            else {
                return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
            };
            if flow.revision == revision {
                flow.unacked = false;
                flow.resend = false;
            }
            flow.now_ms = now_ms;
            result_for(flow, VAULT_EXTRA_WORD_OUTCOME_NONE, now_ms)
        };
        #[cfg(test)]
        AFTER_ACK_LOCK.with(|hook| {
            if let Some(hook) = hook.borrow_mut().take() {
                hook();
            }
        });
        merge_direct_result(now_ms, outcome)
    })
    .unwrap_or_else(|_| {
        erase_after_panic();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

/// Confirms native finished closing/wiping its input editors (or retiring the
/// owner). `facts` carries `VAULT_FACT_CLEANUP_FAULT` if erasure failed.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_effects_done(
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
        if fault {
            let mut work = false;
            let mut immediate = None;
            {
                let Ok(mut owner) = healthy_lock() else {
                    return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                };
                let ViewingOwner {
                    extra_word,
                    session_control,
                    ..
                } = &mut *owner;
                let Some(flow) = extra_word
                    .flow
                    .as_mut()
                    .filter(|flow| flow.ticket == ticket)
                else {
                    return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
                };
                flow.now_ms = now_ms;
                if flow.revision != revision {
                    return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STALE, now_ms);
                }
                let was_uncertain = flow.cleanup_uncertain;
                flow.cleanup_uncertain = true;
                flow.wipe_capability();
                session_control.report_cleanup_fault();
                if !was_uncertain {
                    flow.bump();
                }
                match flow.phase {
                    // An open or closing hidden wallet is not cancelled by an
                    // input-cleanup fault. Keep its owner so close still works.
                    Phase::Opened => {
                        flow.unacked = false;
                        flow.resend = false;
                        immediate = Some(result_for(flow, VAULT_EXTRA_WORD_OUTCOME_OPENED, now_ms));
                    }
                    Phase::ClosingContext => {
                        immediate = Some(result_for(flow, flow.current_reply(), now_ms));
                    }
                    // Keep the context token until the context is actually
                    // gone; drain and only then write the terminal state.
                    Phase::Input | Phase::Preparing | Phase::Committing => {
                        flow.cleanup_uncertain = true;
                        flow.outcome = VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN;
                        flow.close_after_cleanup = false;
                        flow.enter_cancelling(CancelReason::Destroy, now_ms);
                        flow.input_cleanup_done = true;
                        work = true;
                    }
                    Phase::Cancelling | Phase::RetryCleanup => {
                        flow.outcome = VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN;
                        flow.input_cleanup_done = true;
                        work = true;
                    }
                    Phase::Cancelled | Phase::Closed | Phase::Failed => {
                        let phase = if flow.phase == Phase::Cancelled {
                            Phase::Cancelled
                        } else {
                            Phase::Failed
                        };
                        flow.set_terminal(phase, VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN);
                        immediate = Some(result_for(
                            flow,
                            VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN,
                            now_ms,
                        ));
                    }
                }
            }
            if work {
                drain_context_step(ticket, now_ms);
                maybe_advance_after_cleanup(ticket, now_ms);
            }
            return immediate.unwrap_or_else(|| finalize_after_worker(ticket, 0, now_ms));
        }
        let advance = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let Some(flow) = owner
                .extra_word
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.revision != revision {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STALE, now_ms);
            }
            if matches!(flow.phase, Phase::Cancelling | Phase::RetryCleanup) {
                flow.input_cleanup_done = true;
                flow.unacked = false;
                flow.resend = false;
                true
            } else if flow.phase.terminal() {
                flow.unacked = false;
                flow.resend = false;
                false
            } else {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STALE, now_ms);
            }
        };
        if advance {
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        finalize_after_worker(ticket, 0, now_ms)
    })
}

/// Resolves the one-use context inside Rust without exporting its token or payload.
///
/// # Safety
/// `root` must remain readable and unchanged for `len` bytes during the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_extra_word_prepare_from_root(
    ticket: u64,
    revision: u32,
    root: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    if ticket == 0
        || root.is_null()
        || len != 64
        || crate::round_api::validate_now_ms(now_ms).is_err()
    {
        return invalid_result();
    }
    let snapshot = vault_extra_word_snapshot(ticket);
    if snapshot.ticket != ticket
        || snapshot.revision != revision
        || snapshot.action != VAULT_EXTRA_WORD_ACTION_PREPARE
    {
        return refused_result(VAULT_EXTRA_WORD_OUTCOME_STALE);
    }
    // SAFETY: caller lends the checked 64-byte root until this function returns.
    let root = unsafe { std::slice::from_raw_parts(root, len) };
    match catch_unwind(AssertUnwindSafe(|| {
        selected_payload_for_native(ticket, root)
    })) {
        Ok(Ok(payload)) => {
            // SAFETY: the zeroizing owner lives through prepare, which rechecks
            // the exact live revision before it consumes the borrowed record.
            unsafe {
                vault_extra_word_prepare(ticket, revision, payload.as_ptr(), payload.len(), now_ms)
            }
        }
        Ok(Err(status)) => {
            let outcome = match status {
                VaultNativeStatus::InvalidHandle | VaultNativeStatus::ViewingStale => {
                    VAULT_EXTRA_WORD_OUTCOME_CANCELLED
                }
                VaultNativeStatus::Pending => VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE,
                _ => VAULT_EXTRA_WORD_OUTCOME_STORAGE,
            };
            vault_extra_word_fail(ticket, revision, outcome, now_ms)
        }
        Err(_) => {
            erase_after_panic();
            VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
        }
    }
}

/// Reads the selected wallet's protected payload for the active extra-word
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
            .extra_word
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
