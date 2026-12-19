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

use super::{
    admission::*, auto_lock::AutoLockEvent, lifecycle::*, passphrase_context,
    private_work::VAULT_WORK_CREDENTIAL, setup_flow::LIFECYCLE_EFFECT_SETUP_CHANGED, *,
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
}

#[derive(Clone, Copy, PartialEq, Eq)]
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

#[derive(Clone, Copy, PartialEq, Eq)]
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
    Expired,
}

impl CancelReason {
    const fn outcome(self) -> u32 {
        match self {
            Self::User | Self::AuthCancelled => VAULT_EXTRA_WORD_OUTCOME_CANCELLED,
            Self::Denied => VAULT_EXTRA_WORD_OUTCOME_DENIED,
            Self::Unavailable => VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE,
            Self::Storage | Self::CommitFailed => VAULT_EXTRA_WORD_OUTCOME_STORAGE,
            Self::Lock | Self::Background | Self::Destroy => VAULT_EXTRA_WORD_OUTCOME_INACTIVE,
            Self::Expired => VAULT_EXTRA_WORD_OUTCOME_EXPIRED,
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
    capability: Option<Zeroizing<[u8; CAPABILITY_BYTES]>>,
    context_token: Option<Zeroizing<[u8; HANDLE_BYTES]>>,
    attempt_deadline_ms: Option<u64>,
    cancel_deadline_ms: Option<u64>,
    retry_at_ms: u64,
    retry_delay_ms: u64,
    retry_feedback: u32,
    cancel_reason: Option<CancelReason>,
    close_after_cleanup: bool,
    close_ticket: u64,
    input_cleanup_done: bool,
    context_drained: bool,
    cleanup_uncertain: bool,
    retired: bool,
}

impl ExtraWordFlow {
    fn new(ticket: u64, capability: Zeroizing<[u8; CAPABILITY_BYTES]>) -> Self {
        Self {
            ticket,
            phase: Phase::Input,
            action: VAULT_EXTRA_WORD_ACTION_INPUT,
            revision: 1,
            unacked: true,
            resend: false,
            outcome: VAULT_EXTRA_WORD_OUTCOME_NONE,
            feedback: VAULT_EXTRA_WORD_FEEDBACK_NONE,
            capability: Some(capability),
            context_token: None,
            attempt_deadline_ms: None,
            cancel_deadline_ms: None,
            retry_at_ms: 0,
            retry_delay_ms: RETRY_FIRST_MS,
            retry_feedback: VAULT_EXTRA_WORD_FEEDBACK_NONE,
            cancel_reason: None,
            close_after_cleanup: false,
            close_ticket: 0,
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
        self.unacked || self.resend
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
        if matches!(self.phase, Phase::Preparing | Phase::Committing)
            && let Some(deadline) = self.attempt_deadline_ms
        {
            consider(deadline);
        }
        if matches!(self.phase, Phase::Cancelling | Phase::RetryCleanup) {
            if self.retry_at_ms > 0 && self.context_token.is_some() {
                consider(self.retry_at_ms);
            }
            if let Some(deadline) = self.cancel_deadline_ms {
                consider(deadline);
            }
        }
        if self.phase == Phase::ClosingContext {
            consider(now_ms.saturating_add(1));
        }
        earliest
    }

    fn snapshot(&self) -> VaultExtraWordSnapshot {
        let mut flags = 0;
        if self.capability.is_some() {
            flags |= VAULT_EXTRA_WORD_FLAG_CAPABILITY_READY;
        }
        if self.context_token.is_some() {
            flags |= VAULT_EXTRA_WORD_FLAG_CONTEXT_ACTIVE;
        }
        if self.phase == Phase::RetryCleanup || self.retry_feedback != VAULT_EXTRA_WORD_FEEDBACK_NONE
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
        }
    }

    fn set_terminal(&mut self, phase: Phase, outcome: u32) {
        self.wipe_capability();
        self.wipe_context_token();
        self.attempt_deadline_ms = None;
        self.cancel_deadline_ms = None;
        self.retry_at_ms = 0;
        self.retry_delay_ms = RETRY_FIRST_MS;
        self.retry_feedback = VAULT_EXTRA_WORD_FEEDBACK_NONE;
        self.phase = phase;
        self.outcome = outcome;
        self.action = VAULT_EXTRA_WORD_ACTION_RETIRE;
        self.bump();
    }

    fn enter_cancelling(&mut self, reason: CancelReason, now_ms: u64) {
        self.wipe_capability();
        self.attempt_deadline_ms = None;
        self.retry_feedback = VAULT_EXTRA_WORD_FEEDBACK_NONE;
        if self.cancel_reason.is_none() {
            self.cancel_reason = Some(reason);
        }
        if self.cancel_deadline_ms.is_none() {
            self.cancel_deadline_ms = now_ms.checked_add(CANCEL_TIMEOUT_MS);
        }
        self.context_drained = self.context_token.is_none();
        if self.phase != Phase::Cancelling {
            self.input_cleanup_done = false;
        }
        self.phase = Phase::Cancelling;
        self.action = VAULT_EXTRA_WORD_ACTION_CANCEL;
        self.bump();
    }
}

impl Drop for ExtraWordFlow {
    fn drop(&mut self) {
        self.wipe_capability();
        self.wipe_context_token();
    }
}

#[derive(Default)]
pub(crate) struct ExtraWordFlows {
    flow: Option<ExtraWordFlow>,
}

impl ExtraWordFlows {
    pub(super) fn active(&self) -> bool {
        self.flow.as_ref().is_some_and(ExtraWordFlow::active)
    }

    pub(super) fn pending_effect(&self) -> bool {
        self.flow
            .as_ref()
            .is_some_and(ExtraWordFlow::pending_effect)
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
            AutoLockEvent::LockNow => Some(CancelReason::Lock),
            AutoLockEvent::Background => Some(CancelReason::Background),
            AutoLockEvent::Inactive if lock => Some(CancelReason::Lock),
            _ => None,
        };
        if let Some(reason) = reason {
            if flow.phase == Phase::ClosingContext {
                // Close already owns hidden-context drain; wipe local tokens only.
                flow.wipe_capability();
                flow.wipe_context_token();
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
        {
            flow.resend = true;
        }
    }

    pub(super) fn work_ended(&mut self, ticket: u64) {
        if let Some(flow) = self.flow.as_mut()
            && flow.ticket == ticket
        {
            flow.wipe_capability();
            flow.wipe_context_token();
            flow.retired = true;
            if flow.phase.terminal() {
                self.flow = None;
            }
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

fn merge_extra_word_wake(now_ms: u64, result: &mut VaultLifecycleResult) {
    let Ok(owner) = healthy_lock() else {
        return;
    };
    if owner.extra_word.pending_effect() {
        result.effects |= LIFECYCLE_EFFECT_SETUP_CHANGED;
    }
    if let Some(wake) = owner.extra_word.wake(now_ms) {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
}

fn drain_context_step(ticket: u64, now_ms: u64) {
    let token_bytes = {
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
        if flow.context_drained {
            return;
        }
        let Some(token) = flow.context_token.as_ref() else {
            flow.context_drained = true;
            return;
        };
        if flow
            .cancel_deadline_ms
            .is_some_and(|deadline| now_ms >= deadline)
        {
            flow.cleanup_uncertain = true;
            session_control.report_cleanup_fault();
            flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN);
            return;
        }
        Zeroizing::new(**token)
    };
    let mut handle = VaultNativeToken {
        bytes: *token_bytes,
    };
    let status = passphrase_context::cancel_inner(&handle);
    handle.zeroize();

    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    let already_gone = owner.pending_hidden.is_none() && owner.closing_hidden.is_none();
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
            flow.retry_at_ms = 0;
            flow.retry_delay_ms = RETRY_FIRST_MS;
        }
        VaultNativeStatus::ViewingStale if already_gone => {
            flow.wipe_context_token();
            flow.context_drained = true;
            flow.retry_at_ms = 0;
            flow.retry_delay_ms = RETRY_FIRST_MS;
        }
        VaultNativeStatus::Pending => {
            let delay = flow.retry_delay_ms.clamp(RETRY_FIRST_MS, RETRY_MAX_MS);
            flow.retry_delay_ms = delay.saturating_mul(2).min(RETRY_MAX_MS);
            flow.retry_at_ms = now_ms.saturating_add(delay);
        }
        _ => {
            flow.cleanup_uncertain = true;
            session_control.report_cleanup_fault();
            flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN);
        }
    }
}

fn maybe_advance_after_cleanup(ticket: u64, now_ms: u64) {
    enum Next {
        None,
        MintRetry,
        StartClose,
        Terminal {
            phase: Phase,
            outcome: u32,
            latch_fault: bool,
        },
    }
    let next = {
        let Ok(owner) = healthy_lock() else {
            return;
        };
        let Some(flow) = owner.extra_word.flow.as_ref() else {
            return;
        };
        if flow.ticket != ticket {
            return;
        }
        if !flow.context_drained || !flow.input_cleanup_done {
            return;
        }
        match flow.phase {
            Phase::RetryCleanup => Next::MintRetry,
            Phase::Cancelling if flow.close_after_cleanup => Next::StartClose,
            Phase::Cancelling => match flow.cancel_reason {
                Some(CancelReason::CommitFailed) => Next::Terminal {
                    phase: Phase::Failed,
                    outcome: VAULT_EXTRA_WORD_OUTCOME_STORAGE,
                    latch_fault: true,
                },
                Some(CancelReason::User | CancelReason::AuthCancelled) | None => Next::Terminal {
                    phase: Phase::Cancelled,
                    outcome: VAULT_EXTRA_WORD_OUTCOME_CANCELLED,
                    latch_fault: false,
                },
                Some(reason) => Next::Terminal {
                    phase: Phase::Failed,
                    outcome: reason.outcome(),
                    latch_fault: false,
                },
            },
            _ => Next::None,
        }
    };
    match next {
        Next::None => {}
        Next::MintRetry => {
            let capability = mint_capability();
            let Ok(mut owner) = healthy_lock() else {
                return;
            };
            let Some(flow) = owner.extra_word.flow.as_mut() else {
                return;
            };
            if flow.ticket != ticket || flow.phase != Phase::RetryCleanup {
                return;
            }
            match capability {
                Ok(capability) => {
                    flow.capability = Some(capability);
                    flow.feedback = flow.retry_feedback;
                    flow.retry_feedback = VAULT_EXTRA_WORD_FEEDBACK_NONE;
                    flow.cancel_deadline_ms = None;
                    flow.retry_at_ms = 0;
                    flow.retry_delay_ms = RETRY_FIRST_MS;
                    flow.input_cleanup_done = false;
                    flow.context_drained = true;
                    flow.phase = Phase::Input;
                    flow.action = VAULT_EXTRA_WORD_ACTION_INPUT;
                    flow.bump();
                }
                Err(_) => {
                    flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE);
                }
            }
        }
        Next::StartClose => {
            let requested = session::request_close(now_ms);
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
            if flow.ticket != ticket || flow.phase != Phase::Cancelling {
                return;
            }
            match requested {
                Ok((close_ticket, had_context)) => {
                    session_control.close_granted(close_ticket);
                    flow.close_ticket = close_ticket;
                    flow.close_after_cleanup = false;
                    flow.cancel_deadline_ms = None;
                    flow.phase = Phase::ClosingContext;
                    flow.action = VAULT_EXTRA_WORD_ACTION_CLOSE_CONTEXT;
                    flow.outcome = if had_context {
                        VAULT_EXTRA_WORD_OUTCOME_NONE
                    } else {
                        VAULT_EXTRA_WORD_OUTCOME_ABSENT
                    };
                    flow.bump();
                }
                Err(_) => {
                    flow.cleanup_uncertain = true;
                    session_control.report_cleanup_fault();
                    flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_STORAGE);
                }
            }
        }
        Next::Terminal {
            phase,
            outcome,
            latch_fault,
        } => {
            let Ok(mut owner) = healthy_lock() else {
                return;
            };
            if latch_fault {
                owner.session_control.report_cleanup_fault();
            }
            let Some(flow) = owner.extra_word.flow.as_mut() else {
                return;
            };
            if flow.ticket != ticket || flow.phase != Phase::Cancelling {
                return;
            }
            flow.set_terminal(phase, outcome);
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
    if flow.active() && flow.phase != Phase::ClosingContext {
        flow.close_after_cleanup = false;
        flow.enter_cancelling(CancelReason::Destroy, now_ms);
    }
    flow.pending_effect()
}

pub(super) fn follow(now_ms: u64, result: &mut VaultLifecycleResult) {
    let action_ticket = {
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
        if flow.phase.terminal() {
            let pending = flow.pending_effect();
            let wake = flow.wake(now_ms);
            if pending {
                result.effects |= LIFECYCLE_EFFECT_SETUP_CHANGED;
            }
            if let Some(wake) = wake {
                result.wake_ms = if result.wake_ms == 0 {
                    wake
                } else {
                    result.wake_ms.min(wake)
                };
            }
            return;
        }
        if matches!(flow.phase, Phase::Preparing | Phase::Committing)
            && flow
                .attempt_deadline_ms
                .is_some_and(|deadline| now_ms >= deadline)
        {
            flow.enter_cancelling(CancelReason::Expired, now_ms);
            Some((flow.ticket, true, false))
        } else if matches!(flow.phase, Phase::Cancelling | Phase::RetryCleanup) {
            if flow
                .cancel_deadline_ms
                .is_some_and(|deadline| now_ms >= deadline)
                && !flow.context_drained
            {
                flow.cleanup_uncertain = true;
                session_control.report_cleanup_fault();
                flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN);
                None
            } else {
                let step_drain =
                    !flow.context_drained && (flow.retry_at_ms == 0 || now_ms >= flow.retry_at_ms);
                Some((flow.ticket, step_drain, false))
            }
        } else if flow.phase == Phase::ClosingContext {
            Some((flow.ticket, false, true))
        } else {
            None
        }
    };
    if let Some((ticket, step_drain, check_close)) = action_ticket {
        if step_drain {
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        if check_close && let Ok(mut owner) = healthy_lock() {
            let generation = owner.generation;
            let close_ticket = owner
                .extra_word
                .flow
                .as_ref()
                .filter(|flow| flow.ticket == ticket && flow.phase == Phase::ClosingContext)
                .map(|flow| flow.close_ticket);
            if let Some(close_ticket) = close_ticket {
                let reply = owner.session_control.reply(close_ticket, generation);
                if reply != 0 {
                    owner.session_control.answered(close_ticket);
                    let ViewingOwner {
                        extra_word,
                        session_control,
                        ..
                    } = &mut *owner;
                    if let Some(flow) = extra_word.flow.as_mut() {
                        match reply {
                            LIFECYCLE_REPLY_CLOSED => {
                                flow.set_terminal(Phase::Closed, VAULT_EXTRA_WORD_OUTCOME_CLOSED);
                            }
                            LIFECYCLE_REPLY_NOT_OPEN => {
                                flow.set_terminal(Phase::Closed, VAULT_EXTRA_WORD_OUTCOME_ABSENT);
                            }
                            LIFECYCLE_REPLY_INTERRUPTED => {
                                flow.set_terminal(
                                    Phase::Failed,
                                    VAULT_EXTRA_WORD_OUTCOME_INACTIVE,
                                );
                            }
                            _ => {
                                flow.cleanup_uncertain = true;
                                session_control.report_cleanup_fault();
                                flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_STORAGE);
                            }
                        }
                    }
                }
            }
        }
    }
    merge_extra_word_wake(now_ms, result);
}

pub(super) fn work_ended(owner: &mut ViewingOwner, ticket: u64) {
    owner.extra_word.work_ended(ticket);
}

// ---------------------------------------------------------------------------
// C ABI.
// ---------------------------------------------------------------------------

/// Starts one untimed extra-word input flow on a live `VAULT_WORK_CREDENTIAL`
/// ticket. The 120-second attempt deadline starts only on submission.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_begin(
    ticket: u64,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        if ticket == 0 || facts & !KNOWN_FACTS != 0 || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let capability = match mint_capability() {
            Ok(value) => value,
            Err(_) => return refused_result(VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE),
        };
        let mut owner = match healthy_lock() {
            Ok(value) => value,
            Err(_) => return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal),
        };
        match admission::decide_start(&owner, facts) {
            VAULT_ADMISSION_OK => {}
            VAULT_ADMISSION_STORAGE => return refused_result(VAULT_EXTRA_WORD_OUTCOME_STORAGE),
            VAULT_ADMISSION_INACTIVE => return refused_result(VAULT_EXTRA_WORD_OUTCOME_INACTIVE),
            _ => return refused_result(VAULT_EXTRA_WORD_OUTCOME_BUSY),
        }
        if !owner.private_work.live_kind(ticket, VAULT_WORK_CREDENTIAL) {
            return refused_result(VAULT_EXTRA_WORD_OUTCOME_STALE);
        }
        if owner.extra_word.active() || owner.pending_hidden.is_some() || owner.active_hidden.is_some()
        {
            return refused_result(VAULT_EXTRA_WORD_OUTCOME_BUSY);
        }
        if owner.base_ready.is_none() {
            return refused_result(VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE);
        }
        let flow = ExtraWordFlow::new(ticket, capability);
        let result = result_for(&flow, VAULT_EXTRA_WORD_OUTCOME_NONE, now_ms);
        owner.extra_word.flow = Some(flow);
        result
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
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
        if flow.phase != Phase::Input || !owner.private_work.live(ticket) {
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
    catch_unwind(AssertUnwindSafe(|| {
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
        {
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
            if flow.phase != Phase::Input || !live || flow.cancel_reason.is_some() {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_CANCELLED, now_ms);
            }
            if facts & VAULT_FACT_FOREGROUND == 0 || !admitted {
                flow.enter_cancelling(CancelReason::Background, now_ms);
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_INACTIVE, now_ms);
            }
            let Some(stored) = flow.capability.as_ref() else {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_CANCELLED, now_ms);
            };
            if !constant_time_equal(stored.as_slice(), supplied_token) {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_CANCELLED, now_ms);
            }
            // One-use capability is spent and zeroized before reading any input.
            flow.wipe_capability();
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
            flow.retry_feedback = feedback;
            flow.input_cleanup_done = false;
            flow.context_drained = flow.context_token.is_none();
            flow.cancel_deadline_ms = now_ms.checked_add(CANCEL_TIMEOUT_MS);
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
        let deadline = match now_ms.checked_add(ATTEMPT_TIMEOUT_MS) {
            Some(value) => value,
            None => return invalid_result(),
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
                flow.set_terminal(phase, outcome);
                return result_for(flow, outcome, now_ms);
            }
        };
        let abort_token = {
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
            if flow.phase != Phase::Input || !live || flow.cancel_reason.is_some() {
                Some(context_token)
            } else {
                flow.context_token = Some(context_token);
                flow.context_drained = false;
                flow.feedback = VAULT_EXTRA_WORD_FEEDBACK_NONE;
                flow.attempt_deadline_ms = Some(deadline);
                flow.phase = Phase::Preparing;
                flow.action = VAULT_EXTRA_WORD_ACTION_PREPARE;
                flow.bump();
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_NONE, now_ms);
            }
        };
        if let Some(orphan) = abort_token {
            let mut handle = VaultNativeToken { bytes: *orphan };
            let _ = passphrase_context::cancel_inner(&handle);
            handle.zeroize();
        }
        refused_result(VAULT_EXTRA_WORD_OUTCOME_CANCELLED)
    }))
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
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
    catch_unwind(AssertUnwindSafe(|| {
        if ticket == 0
            || payload.is_null()
            || len != PAYLOAD_BYTES
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let context_bytes = {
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
            if flow.phase != Phase::Preparing
                || flow.revision != revision
                || flow.action != VAULT_EXTRA_WORD_ACTION_PREPARE
            {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STALE, now_ms);
            }
            if !live || flow.cancel_reason.is_some() {
                if flow.cancel_reason.is_none() {
                    flow.enter_cancelling(CancelReason::Lock, now_ms);
                }
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_INACTIVE, now_ms);
            }
            if flow
                .attempt_deadline_ms
                .is_some_and(|deadline| now_ms >= deadline)
            {
                flow.enter_cancelling(CancelReason::Expired, now_ms);
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_EXPIRED, now_ms);
            }
            let Some(token) = flow.context_token.as_ref() else {
                flow.enter_cancelling(CancelReason::Storage, now_ms);
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STORAGE, now_ms);
            };
            Zeroizing::new(**token)
        };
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
            if flow.phase != Phase::Preparing
                || flow.revision != revision
                || !live
                || flow.cancel_reason.is_some()
            {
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
        let Ok(owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        owner
            .extra_word
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket)
            .map(|flow| result_for(flow, flow.outcome, now_ms))
            .unwrap_or_else(|| refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT))
    }))
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
}

/// Publishes the staged hidden viewing identity after native closed its
/// storage handle. A commit failure cancels once (by wake if Pending) and
/// latches storage.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_commit(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let context_bytes = {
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
            if flow.phase != Phase::Committing
                || flow.revision != revision
                || flow.action != VAULT_EXTRA_WORD_ACTION_COMMIT
            {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STALE, now_ms);
            }
            if !live || flow.cancel_reason.is_some() {
                if flow.cancel_reason.is_none() {
                    flow.enter_cancelling(CancelReason::Lock, now_ms);
                }
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_INACTIVE, now_ms);
            }
            if flow
                .attempt_deadline_ms
                .is_some_and(|deadline| now_ms >= deadline)
            {
                flow.enter_cancelling(CancelReason::Expired, now_ms);
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_EXPIRED, now_ms);
            }
            let Some(token) = flow.context_token.as_ref() else {
                flow.enter_cancelling(CancelReason::CommitFailed, now_ms);
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STORAGE, now_ms);
            };
            Zeroizing::new(**token)
        };
        let mut handle = VaultNativeToken {
            bytes: *context_bytes,
        };
        let status = passphrase_context::commit_inner(&handle);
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
            if status == VaultNativeStatus::Ok {
                if !live || flow.cancel_reason.is_some() {
                    flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_INACTIVE);
                } else {
                    flow.set_terminal(Phase::Opened, VAULT_EXTRA_WORD_OUTCOME_OPENED);
                }
                return result_for(flow, flow.outcome, now_ms);
            }
            let reason = flow.cancel_reason.unwrap_or(CancelReason::CommitFailed);
            flow.enter_cancelling(reason, now_ms);
            true
        };
        if should_drain {
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        let Ok(owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        owner
            .extra_word
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket)
            .map(|flow| result_for(flow, flow.outcome, now_ms))
            .unwrap_or_else(|| refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT))
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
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
    catch_unwind(|| {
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
            if flow.phase.terminal() {
                return result_for(flow, flow.outcome, now_ms);
            }
            if flow.revision != revision {
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_STALE, now_ms);
            }
            flow.enter_cancelling(reason, now_ms);
            !flow.context_drained
        };
        if drain {
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        let Ok(owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        owner
            .extra_word
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket)
            .map(|flow| result_for(flow, flow.outcome, now_ms))
            .unwrap_or_else(|| refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT))
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
}

/// User cancel. Wipes capability and drains any pending open by wake.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_cancel(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    }
    catch_unwind(|| {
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
            if flow.phase.terminal() {
                return result_for(flow, flow.outcome, now_ms);
            }
            if flow.phase != Phase::Cancelling {
                flow.enter_cancelling(CancelReason::User, now_ms);
            }
            !flow.context_drained
        };
        if drain {
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        let Ok(owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        owner
            .extra_word
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket)
            .map(|flow| result_for(flow, flow.outcome, now_ms))
            .unwrap_or_else(|| refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT))
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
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
    catch_unwind(|| {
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
                Some(flow) if flow.ticket == ticket && flow.active() => {
                    if flow.phase == Phase::ClosingContext {
                        ClosePath::Already(result_for(
                            flow,
                            VAULT_EXTRA_WORD_OUTCOME_NONE,
                            now_ms,
                        ))
                    } else {
                        flow.close_after_cleanup = true;
                        flow.enter_cancelling(CancelReason::User, now_ms);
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
                let Ok(owner) = healthy_lock() else {
                    return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                };
                owner
                    .extra_word
                    .flow
                    .as_ref()
                    .filter(|flow| flow.ticket == ticket)
                    .map(|flow| result_for(flow, flow.outcome, now_ms))
                    .unwrap_or_else(|| refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT))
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
                    flow.close_ticket = close_ticket;
                    flow.phase = Phase::ClosingContext;
                    flow.action = VAULT_EXTRA_WORD_ACTION_CLOSE_CONTEXT;
                    flow.outcome = if had_context {
                        VAULT_EXTRA_WORD_OUTCOME_NONE
                    } else {
                        VAULT_EXTRA_WORD_OUTCOME_ABSENT
                    };
                    flow.bump();
                    return result_for(flow, flow.outcome, now_ms);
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
                wait(&mut owner, now_ms, &mut result);
                if !had_context {
                    result.wake_ms = result.wake_ms.max(1);
                }
                result
            }
        }
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
}

/// Acknowledges delivery of the exact active snapshot revision.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_ack(ticket: u64, revision: u32) -> VaultLifecycleResult {
    catch_unwind(|| {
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
        result_for(flow, VAULT_EXTRA_WORD_OUTCOME_NONE, 0)
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
}

/// Confirms native finished closing/wiping its input editors (or retiring the
/// owner). `facts` carries `VAULT_FACT_CLEANUP_FAULT` if erasure failed.
#[unsafe(no_mangle)]
pub extern "C" fn vault_extra_word_effects_done(
    ticket: u64,
    facts: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    }
    catch_unwind(|| {
        if ticket == 0 || facts & !KNOWN_FACTS != 0 || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let fault = facts & VAULT_FACT_CLEANUP_FAULT != 0;
        let advance = {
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
            if fault {
                flow.cleanup_uncertain = true;
                flow.wipe_capability();
                flow.wipe_context_token();
                session_control.report_cleanup_fault();
                flow.set_terminal(Phase::Failed, VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN);
                return result_for(flow, VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN, now_ms);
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
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        let Ok(owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        owner
            .extra_word
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket)
            .map(|flow| result_for(flow, flow.outcome, now_ms))
            .unwrap_or_else(|| refused_result(VAULT_EXTRA_WORD_OUTCOME_ABSENT))
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal))
}

#[cfg(test)]
mod tests;
