//! Biometric settings, enrollment changes and the signing-policy write.
//!
//! Rust owns the toggle order, the policy write and its mandatory readback, the
//! 300-second sleep-inclusive work deadline, the explicit outcome and
//! the action revision. Native keeps the OS biometric prompt/enrollment,
//! Keychain/Keystore record reads and writes, the credential prompt buffers and
//! protected-root reads. An unreadable or missing record never selects the
//! credential-only default, and a late successful enable is retired before the
//! flow may settle.
//!
//! The ABI uses an independent dirty owner bit and a
//! `VaultSettingsSnapshot` with one ordered action bit per revision. Results
//! carry that revision; an old result is ignored. Lock, background, expiry and
//! selection replacement revoke inside Rust at once. Fresh credential proof
//! runs the real wallet commands 2, 3, 33, 4 and releases its continuation with
//! command 10 off the Viewing lock.

use super::release::{ReleaseState, ReleaseTruth};
use super::{CancelOutcome, steps};
use crate::viewing_api::healthy_lock;
use crate::viewing_api::lifecycle::VaultLifecycleResult;
use crate::viewing_api::{
    VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED, VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT,
    VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE,
};

use crate::{VaultMobileBuffer, VaultNativeStatus, into_buffer};
use std::sync::Arc;
use vizor_vault_store::multi_wallet::RootRecord;
use zeroize::{Zeroize, Zeroizing};

/// Flow operations selected at admission.
pub const VAULT_SETTINGS_OPERATION_ENABLE: u32 = 1;
pub const VAULT_SETTINGS_OPERATION_DISABLE: u32 = 2;
pub const VAULT_SETTINGS_OPERATION_POLICY: u32 = 3;

/// Policy choices. Credential-only is the default; the second choice requires
/// an enrolled biometric.
pub const VAULT_SETTINGS_POLICY_CREDENTIAL: u32 = 1;
pub const VAULT_SETTINGS_POLICY_THEN_BIOMETRICS: u32 = 2;

/// Ordered native actions. One snapshot revision names one action.
pub const VAULT_SETTINGS_ACTION_POLICY_READ: u32 = 1;
pub const VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT: u32 = 1 << 1;
pub const VAULT_SETTINGS_ACTION_BIOMETRIC_BIND: u32 = 1 << 2;
pub const VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT: u32 = 1 << 3;
pub const VAULT_SETTINGS_ACTION_ROOT_READ: u32 = 1 << 4;
pub const VAULT_SETTINGS_ACTION_PROBE: u32 = 1 << 5;
pub const VAULT_SETTINGS_ACTION_STEP: u32 = 1 << 6;
pub const VAULT_SETTINGS_ACTION_POLICY_WRITE: u32 = 1 << 7;
pub const VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT: u32 = 1 << 8;
pub const VAULT_SETTINGS_ACTION_CANCEL: u32 = 1 << 9;

/// Native work requested by the current revision.
pub const VAULT_SETTINGS_WORK_NONE: u32 = 0;
pub const VAULT_SETTINGS_WORK_POLICY_READ: u32 = 1;
pub const VAULT_SETTINGS_WORK_POLICY_WRITE: u32 = 2;
pub const VAULT_SETTINGS_WORK_BIOMETRIC_BIND: u32 = 3;
pub const VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE: u32 = 4;
pub const VAULT_SETTINGS_WORK_ROOT_READ: u32 = 5;

/// Explicit native work results. Any value other than `OK` fails closed.
pub const VAULT_SETTINGS_WORK_RESULT_OK: u32 = 0;
pub const VAULT_SETTINGS_WORK_RESULT_FAILED: u32 = 1;
pub const VAULT_SETTINGS_WORK_RESULT_UNREADABLE: u32 = 2;
pub const VAULT_SETTINGS_WORK_RESULT_UNCERTAIN: u32 = 3;
pub const VAULT_SETTINGS_WORK_RESULT_MISSING: u32 = 4;
pub const VAULT_SETTINGS_WORK_RESULT_MISMATCH: u32 = 5;
pub const VAULT_SETTINGS_WORK_RESULT_LOST: u32 = 6;

/// OS biometric results. Only unavailability, invalidation and lockout permit
/// the credential fallback for an explicit removal; cancellation, mismatch,
/// noninteractive context and unknown errors never do.
pub const VAULT_SETTINGS_BIOMETRIC_SUCCESS: u32 = 1;
pub const VAULT_SETTINGS_BIOMETRIC_CANCELLED: u32 = 2;
pub const VAULT_SETTINGS_BIOMETRIC_MISMATCH: u32 = 3;
pub const VAULT_SETTINGS_BIOMETRIC_NONINTERACTIVE: u32 = 4;
pub const VAULT_SETTINGS_BIOMETRIC_ERROR: u32 = 5;
pub const VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE: u32 = 6;
pub const VAULT_SETTINGS_BIOMETRIC_INVALIDATED: u32 = 7;
pub const VAULT_SETTINGS_BIOMETRIC_LOCKOUT: u32 = 8;
pub const VAULT_SETTINGS_BIOMETRIC_STORAGE: u32 = 9;
pub const VAULT_SETTINGS_BIOMETRIC_NOT_CONFIGURED: u32 = 10;

/// Explicit terminal outcome and immediate reply code.
pub const VAULT_SETTINGS_OUTCOME_NONE: u32 = 0;
pub const VAULT_SETTINGS_OUTCOME_COMPLETED: u32 = 1;
pub const VAULT_SETTINGS_OUTCOME_CANCELLED: u32 = 2;
pub const VAULT_SETTINGS_OUTCOME_ABSENT: u32 = 3;
pub const VAULT_SETTINGS_OUTCOME_STORAGE: u32 = 4;
pub const VAULT_SETTINGS_OUTCOME_STALE: u32 = 5;
pub const VAULT_SETTINGS_OUTCOME_STALE_OPERATION: u32 = 6;
pub const VAULT_SETTINGS_OUTCOME_BUSY: u32 = 7;
pub const VAULT_SETTINGS_OUTCOME_INACTIVE: u32 = 8;
pub const VAULT_SETTINGS_OUTCOME_EXPIRED: u32 = 9;
pub const VAULT_SETTINGS_OUTCOME_UNAVAILABLE: u32 = 10;
pub const VAULT_SETTINGS_OUTCOME_INVALID_REQUEST: u32 = 11;
pub const VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN: u32 = 12;
pub const VAULT_SETTINGS_OUTCOME_DENIED: u32 = 13;

/// Cancellation reasons; an expiry is explicit and never inferred from a later
/// snapshot.
pub const VAULT_SETTINGS_REASON_USER: u32 = 1;
pub const VAULT_SETTINGS_REASON_BACKGROUND: u32 = 2;
pub const VAULT_SETTINGS_REASON_LOCK: u32 = 3;
pub const VAULT_SETTINGS_REASON_EXPIRED: u32 = 4;
pub const VAULT_SETTINGS_REASON_SELECTION_REPLACED: u32 = 5;
pub const VAULT_SETTINGS_REASON_DETACHED: u32 = 6;
pub const VAULT_SETTINGS_REASON_CAPTURE: u32 = 7;

/// Credential prompt feedback while a fallback or policy proof is retrying.
pub const VAULT_SETTINGS_FEEDBACK_NONE: u32 = 0;
pub const VAULT_SETTINGS_FEEDBACK_MISMATCH: u32 = 1;
pub const VAULT_SETTINGS_FEEDBACK_DUPLICATE: u32 = 2;
pub const VAULT_SETTINGS_FEEDBACK_DELAYED: u32 = 3;

/// Set while an off-main cleanup worker still owns a release and `outcome` is
/// not final. Native latches a cleanup fault only when this bit is clear.
pub const VAULT_SETTINGS_FLAG_RELEASE_PENDING: u32 = 1;

const FLOW_TIMEOUT_MS: u64 = crate::SESSION_TIMEOUT.as_millis() as u64;
const MAX_SECRET_BYTES: usize = 64;
const ROOT_RECORD_BYTES: usize = vizor_vault_store::multi_wallet::ROOT_RECORD_BYTES;
const WALLET_COUNTER_BYTES: usize = vizor_vault_store::multi_wallet::COUNTER_BYTES;
const WALLET_DOCUMENT_BYTES: usize = vizor_vault_store::multi_wallet::DOCUMENT_BYTES;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultSettingsSnapshot {
    /// Registered credential work ticket; zero for an unknown ticket.
    pub ticket: u64,
    /// `VAULT_SETTINGS_OPERATION_*`; zero when absent.
    pub operation: u32,
    /// `VAULT_SETTINGS_ACTION_*` for this revision.
    pub action: u32,
    /// `VAULT_SETTINGS_POLICY_*` for policy writes, or zero otherwise.
    pub target: u32,
    /// Action revision carried by every result and required by acknowledgements.
    pub revision: u32,
    /// `VAULT_SETTINGS_OUTCOME_*`; zero while active and after cancel cleanup.
    pub outcome: u32,
    /// `VAULT_SETTINGS_FLAG_*`; RELEASE_PENDING means outcome is not final.
    pub flags: u32,
    /// 0 = run the action now; above 0 = wait this many ms, then send WAKE.
    pub retry_delay_ms: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultSettingsPrompt {
    pub method: u32,
    pub feedback: u32,
    pub reserved: u32,
    pub reserved2: u32,
    pub delay_ms: u64,
}

#[repr(C)]
pub struct VaultSettingsWork {
    pub status: VaultNativeStatus,
    pub work: u32,
    pub revision: u32,
    pub reserved: u32,
    pub bytes: VaultMobileBuffer,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct PolicyRecord {
    enrolled: bool,
    policy: u32,
}

impl PolicyRecord {
    fn decode(bytes: &[u8]) -> Option<Self> {
        if bytes.len() != 2 {
            return None;
        }
        let enrolled = match bytes[0] {
            0 => false,
            1 => true,
            _ => return None,
        };
        let policy = u32::from(bytes[1]);
        if !matches!(
            policy,
            VAULT_SETTINGS_POLICY_CREDENTIAL | VAULT_SETTINGS_POLICY_THEN_BIOMETRICS
        ) {
            return None;
        }
        if !enrolled && policy != VAULT_SETTINGS_POLICY_CREDENTIAL {
            return None;
        }
        Some(Self { enrolled, policy })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ReadbackKind {
    Enable,
    PolicyWrite,
    Removal,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Phase {
    PolicyRead,
    BiometricPrompt,
    BiometricBind,
    CredentialPrompt,
    RootRead,
    Probe,
    Commit,
    Ack,
    BiometricCheck,
    PolicyWrite,
    PolicyReadback,
    RetireEnrollment,
    Cancel,
    Terminal,
}

struct SettingsFlow {
    ticket: u64,
    operation: u32,
    target: u32,
    identity: [u8; 17],
    session_epoch: u64,
    clock_boot: [u8; 16],
    phase: Phase,
    action: u32,
    revision: u32,
    outcome: u32,
    unacked: bool,
    prepared_outcome: Option<u32>,
    feedback: u32,
    delay_ms: u64,
    delay_until: u64,
    retry_at_ms: u64,
    retry_delay_ms: u64,
    deadline_ms: u64,
    deadline_started: bool,
    now_ms: u64,
    policy: Option<PolicyRecord>,
    readback: Option<ReadbackKind>,
    awaiting_foreground: bool,
    expected_enrolled: bool,
    expected_policy: u32,
    owns_new_enrollment: bool,
    bind_action_revision: Option<u32>,
    credential_identity_matched: bool,
    biometric_verified: bool,
    root: Option<Arc<Zeroizing<Vec<u8>>>>,
    challenge_token: Option<Zeroizing<Vec<u8>>>,
    commit_sent: bool,
    commit_in_flight: bool,
    ack_in_flight: bool,
    taken_revision: Option<u32>,
    release: ReleaseState,
    generation: u64,
}

impl SettingsFlow {
    #[allow(clippy::too_many_arguments)]
    fn new(
        ticket: u64,
        operation: u32,
        target: u32,
        identity: [u8; 17],
        session_epoch: u64,
        clock_boot: [u8; 16],
        now_ms: u64,
    ) -> Self {
        let mut flow = Self {
            ticket,
            operation,
            target,
            identity,
            session_epoch,
            clock_boot,
            phase: Phase::PolicyRead,
            action: VAULT_SETTINGS_ACTION_POLICY_READ,
            revision: 0,
            outcome: VAULT_SETTINGS_OUTCOME_NONE,
            unacked: false,
            prepared_outcome: None,
            feedback: VAULT_SETTINGS_FEEDBACK_NONE,
            delay_ms: 0,
            delay_until: 0,
            retry_at_ms: 0,
            retry_delay_ms: 0,
            deadline_ms: now_ms.saturating_add(FLOW_TIMEOUT_MS),
            deadline_started: true, // The initial policy read is native work.
            now_ms,
            policy: None,
            readback: None,
            awaiting_foreground: false,
            expected_enrolled: false,
            expected_policy: VAULT_SETTINGS_POLICY_CREDENTIAL,
            owns_new_enrollment: false,
            bind_action_revision: None,
            credential_identity_matched: false,
            biometric_verified: false,
            root: None,
            challenge_token: None,
            commit_sent: false,
            commit_in_flight: false,
            ack_in_flight: false,
            taken_revision: None,
            release: ReleaseState::new(),
            generation: 0,
        };
        flow.bump();
        flow
    }

    fn active(&self) -> bool {
        self.phase != Phase::Terminal
    }

    fn durable_wait(&self) -> bool {
        match self.phase {
            Phase::PolicyWrite => self.taken_revision == Some(self.revision),
            Phase::RetireEnrollment => {
                self.prepared_outcome.is_some() || self.taken_revision == Some(self.revision)
            }
            Phase::PolicyReadback => matches!(
                self.readback,
                Some(ReadbackKind::PolicyWrite | ReadbackKind::Removal)
            ),
            _ => false,
        }
    }

    fn expired(&self, now_ms: u64) -> bool {
        self.deadline_started && now_ms >= self.deadline_ms
    }

    fn request_policy_write(&mut self, foreground: bool) {
        self.readback = None;
        if foreground {
            self.awaiting_foreground = false;
            self.advance(Phase::PolicyWrite, VAULT_SETTINGS_ACTION_POLICY_WRITE);
        } else {
            self.awaiting_foreground = true;
            self.phase = Phase::PolicyWrite;
            self.action = 0;
            self.retry_at_ms = 0;
            self.retry_delay_ms = 0;
            self.bump();
        }
    }

    fn resume_policy_write(&mut self, foreground: bool) -> bool {
        if self.active()
            && self.awaiting_foreground
            && self.release.reason().is_none()
            && foreground
        {
            self.awaiting_foreground = false;
            self.advance(Phase::PolicyWrite, VAULT_SETTINGS_ACTION_POLICY_WRITE);
            true
        } else {
            false
        }
    }

    fn bump(&mut self) {
        self.revision = self.revision.saturating_add(1).max(1);
        self.unacked = true;
        self.taken_revision = None;
        self.generation = self.generation.wrapping_add(1);
    }

    fn retrying_biometric(&self) -> bool {
        self.operation == VAULT_SETTINGS_OPERATION_POLICY
            && self.credential_identity_matched
            && self.expected_enrolled
            && !self.biometric_verified
    }

    fn advance(&mut self, phase: Phase, action: u32) {
        if phase == Phase::CredentialPrompt && !self.retrying_biometric() {
            self.deadline_started = false;
        }
        self.phase = phase;
        self.action = action;
        self.retry_at_ms = 0;
        self.retry_delay_ms = 0;
        self.bump();
    }

    fn repeat(&mut self, phase: Phase, action: u32, now_ms: u64) {
        self.phase = phase;
        self.action = action;
        self.retry_delay_ms = if self.retry_delay_ms == 0 {
            10
        } else {
            (self.retry_delay_ms * 2).min(1_000)
        };
        self.now_ms = now_ms;
        self.retry_at_ms = now_ms.saturating_add(self.retry_delay_ms);
        self.bump();
    }

    fn clear_due_retry(&mut self, now_ms: u64) {
        self.now_ms = now_ms;
        if self.retry_at_ms > 0 && now_ms >= self.retry_at_ms {
            self.retry_at_ms = 0;
        }
    }

    fn next_wake(&self, now_ms: u64) -> Option<u64> {
        if self.release.running() {
            return Some(self.release.pending_wait_ms(now_ms));
        }
        if !self.active() || !self.deadline_started || self.expired(now_ms) {
            return None;
        }
        let deadline = self.deadline_ms - now_ms;
        if self.retry_at_ms > now_ms {
            Some(deadline.min(self.retry_at_ms - now_ms))
        } else {
            Some(deadline)
        }
    }

    fn pending_effect(&self) -> bool {
        self.action != 0 || self.unacked
    }

    fn snapshot(&self) -> VaultSettingsSnapshot {
        VaultSettingsSnapshot {
            ticket: self.ticket,
            operation: self.operation,
            action: self.action,
            target: self.target,
            revision: self.revision,
            outcome: self.outcome,
            flags: if self.release.running() {
                VAULT_SETTINGS_FLAG_RELEASE_PENDING
            } else {
                0
            },
            retry_delay_ms: self.retry_remaining(),
        }
    }

    fn retry_remaining(&self) -> u64 {
        if self.release.pending() {
            self.release.pending_wait_ms(self.now_ms)
        } else if self.active() && self.action != 0 && self.retry_at_ms > self.now_ms {
            self.retry_at_ms - self.now_ms
        } else {
            0
        }
    }

    fn prompt(&self) -> VaultSettingsPrompt {
        VaultSettingsPrompt {
            method: u32::from(self.identity[0]),
            feedback: self.feedback,
            reserved: 0,
            reserved2: 0,
            delay_ms: self.delay_ms,
        }
    }

    fn work(&self) -> (u32, Vec<u8>) {
        match self.phase {
            Phase::PolicyRead | Phase::PolicyReadback => {
                (VAULT_SETTINGS_WORK_POLICY_READ, self.identity.to_vec())
            }
            Phase::BiometricBind => (VAULT_SETTINGS_WORK_BIOMETRIC_BIND, self.identity.to_vec()),
            Phase::RootRead => (VAULT_SETTINGS_WORK_ROOT_READ, Vec::new()),
            Phase::PolicyWrite => {
                let mut bytes = self.identity.to_vec();
                bytes.push(self.target as u8);
                (VAULT_SETTINGS_WORK_POLICY_WRITE, bytes)
            }
            Phase::RetireEnrollment => {
                (VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE, self.identity.to_vec())
            }
            _ => (VAULT_SETTINGS_WORK_NONE, Vec::new()),
        }
    }

    fn clear_secrets(&mut self) {
        self.root = None;
        self.release.clear_if_idle();
        if let Some(previous) = self.challenge_token.as_mut() {
            previous.zeroize();
        }
        self.challenge_token = None;
    }

    fn revoke(&mut self, reason: u32) {
        self.release.remember_reason(reason);
        self.root = None;
        if let Some(previous) = self.challenge_token.as_mut() {
            previous.zeroize();
        }
        self.challenge_token = None;
        if self.release.running() || !self.active() {
            return;
        }
        // A durable write, removal or its readback already published to native
        // must finish before the flow may report the remembered interruption.
        if self.durable_wait() {
            return;
        }
        if self.commit_in_flight || self.ack_in_flight {
            return;
        }
        if self.phase == Phase::Cancel
            && (self.action == VAULT_SETTINGS_ACTION_CANCEL || self.bind_action_revision.is_some())
        {
            return;
        }
        self.phase = Phase::Cancel;
        self.action = VAULT_SETTINGS_ACTION_CANCEL;
        self.retry_at_ms = 0;
        self.retry_delay_ms = 0;
        self.bump();
    }

    fn complete(&mut self, outcome: u32) -> u32 {
        self.outcome = outcome;
        self.phase = Phase::Terminal;
        self.action = 0;
        self.retry_at_ms = 0;
        self.retry_delay_ms = 0;
        self.prepared_outcome = None;
        self.bind_action_revision = None;
        self.readback = None;
        self.awaiting_foreground = false;
        self.commit_in_flight = false;
        self.ack_in_flight = false;
        self.bump();
        self.clear_secrets();
        outcome
    }

    /// Starts a cleanup retirement that must finish before the prepared outcome
    /// may be reported. Used for a failed enable readback and for a late
    /// successful bind after this flow stopped owning the toggle.
    fn prepare_retirement(&mut self, outcome: u32, late_bind: bool) {
        self.readback = None;
        self.awaiting_foreground = false;
        self.phase = Phase::RetireEnrollment;
        self.action = VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT;
        self.prepared_outcome = Some(outcome);
        self.retry_at_ms = 0;
        self.retry_delay_ms = 0;
        self.bind_action_revision = if late_bind {
            self.bind_action_revision
        } else {
            None
        };
        self.bump();
    }

    fn fail_or_retire(&mut self, outcome: u32, retire: bool) -> u32 {
        if retire {
            self.prepare_retirement(outcome, false);
            VAULT_SETTINGS_OUTCOME_NONE
        } else {
            self.complete(outcome)
        }
    }
}

#[derive(Default)]
pub(crate) struct BiometricSettings {
    flow: Option<SettingsFlow>,
    resend: bool,
}

fn valid_operation(operation: u32, target: u32) -> bool {
    match operation {
        VAULT_SETTINGS_OPERATION_ENABLE => target <= 1,
        VAULT_SETTINGS_OPERATION_DISABLE => target <= 1,
        VAULT_SETTINGS_OPERATION_POLICY => matches!(
            target,
            VAULT_SETTINGS_POLICY_CREDENTIAL | VAULT_SETTINGS_POLICY_THEN_BIOMETRICS
        ),
        _ => false,
    }
}

fn result_for(flow: &SettingsFlow, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    if flow.pending_effect() {
        result.dirty_owners = crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS;
    }
    result.ticket = flow.ticket;
    result.reply = reply;
    result.wake_ms = flow.next_wake(now_ms).unwrap_or(0);
    result
}

fn refused(reply: u32, status: VaultNativeStatus) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    result.status = status;
    result.reply = reply;
    result
}

fn invalid_result() -> VaultLifecycleResult {
    refused(
        VAULT_SETTINGS_OUTCOME_INVALID_REQUEST,
        VaultNativeStatus::InvalidInput,
    )
}

fn copy_bounded(
    bytes: *const u8,
    len: usize,
    limit: usize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    if len > limit || (len != 0 && bytes.is_null()) {
        return Err(VaultNativeStatus::InvalidInput);
    }
    if len == 0 {
        return Ok(Zeroizing::new(Vec::new()));
    }
    // SAFETY: the caller keeps `len` readable bytes alive for this call and the
    // bound is checked before forming the slice.
    let source = unsafe { std::slice::from_raw_parts(bytes, len) };
    Ok(Zeroizing::new(source.to_vec()))
}

fn cancel_reason_valid(reason: u32) -> bool {
    matches!(
        reason,
        VAULT_SETTINGS_REASON_USER
            | VAULT_SETTINGS_REASON_BACKGROUND
            | VAULT_SETTINGS_REASON_LOCK
            | VAULT_SETTINGS_REASON_EXPIRED
            | VAULT_SETTINGS_REASON_SELECTION_REPLACED
            | VAULT_SETTINGS_REASON_DETACHED
            | VAULT_SETTINGS_REASON_CAPTURE
    )
}

fn valid_work_result(status: u32) -> bool {
    matches!(
        status,
        VAULT_SETTINGS_WORK_RESULT_OK
            | VAULT_SETTINGS_WORK_RESULT_FAILED
            | VAULT_SETTINGS_WORK_RESULT_UNREADABLE
            | VAULT_SETTINGS_WORK_RESULT_UNCERTAIN
            | VAULT_SETTINGS_WORK_RESULT_MISSING
            | VAULT_SETTINGS_WORK_RESULT_MISMATCH
            | VAULT_SETTINGS_WORK_RESULT_LOST
    )
}

fn valid_biometric_outcome(outcome: u32) -> bool {
    matches!(
        outcome,
        VAULT_SETTINGS_BIOMETRIC_SUCCESS
            | VAULT_SETTINGS_BIOMETRIC_CANCELLED
            | VAULT_SETTINGS_BIOMETRIC_MISMATCH
            | VAULT_SETTINGS_BIOMETRIC_NONINTERACTIVE
            | VAULT_SETTINGS_BIOMETRIC_ERROR
            | VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE
            | VAULT_SETTINGS_BIOMETRIC_INVALIDATED
            | VAULT_SETTINGS_BIOMETRIC_LOCKOUT
            | VAULT_SETTINGS_BIOMETRIC_STORAGE
            | VAULT_SETTINGS_BIOMETRIC_NOT_CONFIGURED
    )
}

fn fallback_allowed(outcome: u32) -> bool {
    matches!(
        outcome,
        VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE
            | VAULT_SETTINGS_BIOMETRIC_INVALIDATED
            | VAULT_SETTINGS_BIOMETRIC_LOCKOUT
    )
}

fn cancel_wallet(token: Option<Arc<Zeroizing<Vec<u8>>>>) -> CancelOutcome {
    super::cancel_wallet_with_retry(token)
}

// `cancel_wallet` reports a clean release only for an explicit unchanged
// settlement. Unknown or uncertain cleanup never allows the next step.

fn ended_reason_outcome(reason: Option<u32>) -> u32 {
    if reason == Some(VAULT_SETTINGS_REASON_EXPIRED) {
        VAULT_SETTINGS_OUTCOME_EXPIRED
    } else {
        VAULT_SETTINGS_OUTCOME_CANCELLED
    }
}

fn settings_truth(cancel: CancelOutcome, grant: bool, commit_sent: bool) -> ReleaseTruth {
    if grant {
        match cancel {
            CancelOutcome::NoToken | CancelOutcome::Unchanged | CancelOutcome::Unknown => {
                ReleaseTruth::Clean
            }
            CancelOutcome::Changed => ReleaseTruth::Changed,
            CancelOutcome::Uncertain => ReleaseTruth::Uncertain,
        }
    } else {
        ReleaseTruth::from_cancel(cancel, commit_sent)
    }
}

fn settings_forced_uncertain(flow: &SettingsFlow) -> bool {
    flow.owns_new_enrollment || flow.durable_wait() || flow.bind_action_revision.is_some()
}

fn settings_final_outcome(flow: &SettingsFlow, truth: ReleaseTruth, base: u32) -> u32 {
    let candidate = if settings_forced_uncertain(flow) || truth != ReleaseTruth::Clean {
        VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN
    } else {
        base
    };
    if candidate == VAULT_SETTINGS_OUTCOME_NONE && flow.outcome != VAULT_SETTINGS_OUTCOME_NONE {
        flow.outcome
    } else {
        candidate
    }
}

/// Finishes an ended flow's running release with the collected answer. Always
/// completes (bumping revision and pending effect) even when the outcome stays
/// the same, so clearing RELEASE_PENDING is observable.
fn resolve_ended_flow(flow: &mut SettingsFlow, cancel: CancelOutcome, grant: bool) {
    if flow.active() || !flow.release.running() {
        return;
    }
    let truth = settings_truth(cancel, grant, flow.commit_sent);
    flow.release.finish_truth(truth);
    let base = ended_reason_outcome(flow.release.reason());
    let outcome = settings_final_outcome(flow, truth, base);
    flow.complete(outcome);
}

fn settle_ended_cancel_result(
    ticket: u64,
    cancel: CancelOutcome,
    grant: bool,
    now_ms: u64,
) -> Option<VaultLifecycleResult> {
    let Ok(mut owner) = healthy_lock() else {
        return None;
    };
    let now_ms = owner.observe_clock(now_ms);
    let flow = owner.settings.biometric_settings.current_mut(ticket)?;
    if flow.active() {
        return None;
    }
    resolve_ended_flow(flow, cancel, grant);
    Some(result_for(flow, flow.outcome, now_ms))
}

impl BiometricSettings {
    pub(crate) fn biometric_prompt_pending(&self) -> bool {
        self.flow.as_ref().is_some_and(|flow| {
            matches!(flow.phase, Phase::BiometricPrompt | Phase::BiometricCheck)
        })
    }

    pub(crate) fn active(&self) -> bool {
        self.flow.as_ref().is_some_and(SettingsFlow::active)
    }

    pub(crate) fn busy(&self) -> bool {
        self.flow
            .as_ref()
            .is_some_and(|flow| flow.active() || flow.release.running())
    }

    fn current(&self, ticket: u64) -> Option<&SettingsFlow> {
        self.flow.as_ref().filter(|flow| flow.ticket == ticket)
    }

    fn current_mut(&mut self, ticket: u64) -> Option<&mut SettingsFlow> {
        self.flow.as_mut().filter(|flow| flow.ticket == ticket)
    }

    pub(crate) fn snapshot(&self, ticket: u64) -> VaultSettingsSnapshot {
        self.current(ticket)
            .map_or(VaultSettingsSnapshot::default(), SettingsFlow::snapshot)
    }

    pub(crate) fn prompt(&self, ticket: u64) -> VaultSettingsPrompt {
        self.current(ticket)
            .map_or(VaultSettingsPrompt::default(), SettingsFlow::prompt)
    }

    pub(crate) fn pending_effect(&self) -> bool {
        self.resend || self.flow.as_ref().is_some_and(SettingsFlow::pending_effect)
    }

    pub(crate) fn wake(&self, now_ms: u64) -> Option<u64> {
        self.flow.as_ref()?.next_wake(now_ms)
    }

    pub(crate) fn follow(&mut self, now_ms: u64, foreground: bool) -> bool {
        let resend = std::mem::take(&mut self.resend);
        let Some(flow) = self.flow.as_mut() else {
            return false;
        };
        flow.clear_due_retry(now_ms);
        if flow.active() && flow.expired(now_ms) && !flow.durable_wait() {
            flow.revoke(VAULT_SETTINGS_REASON_EXPIRED);
        } else if flow.active() && flow.awaiting_foreground && foreground {
            flow.resume_policy_write(true);
        }
        resend || flow.pending_effect()
    }

    pub(crate) fn revoke(&mut self, reason: u32) {
        if let Some(flow) = self.flow.as_mut() {
            flow.revoke(reason);
        }
    }

    pub(crate) fn observe(
        &mut self,
        event: crate::viewing_api::auto_lock::AutoLockEvent,
        now_ms: u64,
        lock: bool,
    ) {
        let Some(flow) = self.flow.as_mut() else {
            return;
        };
        flow.clear_due_retry(now_ms);
        if event == crate::viewing_api::auto_lock::AutoLockEvent::Wake
            && !lock
            && flow.release.on_wake(now_ms)
        {
            flow.unacked = true;
        }
        let reason = match event {
            crate::viewing_api::auto_lock::AutoLockEvent::Background => Some(if lock {
                VAULT_SETTINGS_REASON_LOCK
            } else {
                VAULT_SETTINGS_REASON_BACKGROUND
            }),
            crate::viewing_api::auto_lock::AutoLockEvent::Inactive
            | crate::viewing_api::auto_lock::AutoLockEvent::LockNow => {
                lock.then_some(VAULT_SETTINGS_REASON_LOCK)
            }
            crate::viewing_api::auto_lock::AutoLockEvent::Active
            | crate::viewing_api::auto_lock::AutoLockEvent::Admission
            | crate::viewing_api::auto_lock::AutoLockEvent::Wake => {
                lock.then_some(VAULT_SETTINGS_REASON_LOCK)
            }
        };
        if let Some(reason) = reason {
            flow.revoke(reason);
        } else if flow.active() && flow.expired(now_ms) && !flow.durable_wait() {
            flow.revoke(VAULT_SETTINGS_REASON_EXPIRED);
        }
    }

    #[cfg(any(test, target_os = "android"))]
    pub(crate) fn undelivered(&mut self) {
        if self.flow.is_some() {
            self.resend = true;
        }
    }

    fn resolve_ended_after_cancel(&mut self, ticket: u64, cancel: CancelOutcome, grant: bool) {
        if let Some(flow) = self.current_mut(ticket) {
            resolve_ended_flow(flow, cancel, grant);
        }
    }

    pub(crate) fn ticket_ended(&mut self, ticket: u64) -> Option<EndedSettingsRelease> {
        let flow = self.flow.as_mut()?;
        if flow.ticket != ticket || !flow.active() {
            return None;
        }
        let fixed_uncertain =
            flow.owns_new_enrollment || flow.durable_wait() || flow.bind_action_revision.is_some();
        let worker_owns_release = flow.commit_in_flight || flow.ack_in_flight;
        let phase = flow.phase;
        let base_outcome = ended_reason_outcome(flow.release.reason());
        let token = if worker_owns_release {
            // The worker owns the local token; drop the flow's duplicate and
            // mark the release running so its answer settles this ended flow.
            drop(flow.release.take_token());
            flow.release.start(None);
            None
        } else if flow.release.token().is_some() {
            flow.release.start(None);
            flow.release.take_token()
        } else {
            None
        };
        let outcome = if fixed_uncertain || (worker_owns_release && phase != Phase::Ack) {
            VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN
        } else {
            base_outcome
        };
        flow.complete(outcome);
        token.map(|token| EndedSettingsRelease { ticket, token })
    }
}

pub(crate) struct EndedSettingsRelease {
    ticket: u64,
    token: Arc<Zeroizing<Vec<u8>>>,
}

fn resolve_ended_release(ticket: u64, cancel: CancelOutcome) {
    if let Ok(mut owner) = healthy_lock() {
        owner
            .settings
            .biometric_settings
            .resolve_ended_after_cancel(ticket, cancel, false);
    }
}

pub(crate) fn release_ended_token(release: Option<EndedSettingsRelease>) {
    let Some(EndedSettingsRelease { ticket, token }) = release else {
        return;
    };
    let worker_token = Arc::clone(&token);
    let started = super::spawn_cleanup_worker(
        "vault-settings-release",
        move || {
            let cancel = cancel_wallet(Some(worker_token));
            resolve_ended_release(ticket, cancel);
        },
        move || resolve_ended_release(ticket, CancelOutcome::Uncertain),
    );
    if started.is_err() {
        resolve_ended_release(ticket, CancelOutcome::Uncertain);
    }
    drop(token);
}

fn lock_after_panic() {
    crate::wallet_api::invalidate_pending();
    let _ = crate::wallet_selection::lock();
}

fn abort_active_on_panic() {
    let token = {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        let Some(flow) = owner.settings.biometric_settings.flow.as_mut() else {
            return;
        };
        let running = flow.release.running();
        let held = flow.release.token().is_some();
        let active = flow.active();
        if !active && !running && !held {
            return;
        }
        flow.release.remember_reason(VAULT_SETTINGS_REASON_LOCK);
        let truth = flow.release.fail();
        let token = flow.release.take_token();
        if active {
            flow.complete(VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN);
        } else if running {
            let base = ended_reason_outcome(flow.release.reason());
            let outcome = settings_final_outcome(flow, truth, base);
            flow.complete(outcome);
        }
        token
    };
    let _ = cancel_wallet(token);
}

fn guarded(now_ms: u64, call: impl FnOnce() -> VaultLifecycleResult) -> VaultLifecycleResult {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let mut result = call();
        crate::viewing_api::lifecycle::merge_credential_result(now_ms, &mut result);
        result
    })) {
        Ok(result) => result,
        Err(_) => {
            lock_after_panic();
            abort_active_on_panic();
            refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal)
        }
    }
}

fn begin_inner(
    ticket: u64,
    operation: u32,
    target: u32,
    session: &[u8],
    now_ms: u64,
    facts: u32,
    clock_boot: [u8; 16],
) -> VaultLifecycleResult {
    if ticket == 0
        || !valid_operation(operation, target)
        || crate::round_api::validate_now_ms(now_ms).is_err()
        || !crate::viewing_api::wallet_settings_facts_known(facts)
        || clock_boot.iter().all(|byte| *byte == 0)
    {
        return invalid_result();
    }
    if crate::ensure_custody_healthy().is_err() {
        return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
    }
    let Ok(mut owner) = healthy_lock() else {
        return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
    };
    let now_ms = owner.observe_clock(now_ms);
    if owner.settings.biometric_settings.active()
        || owner.flows.operation.active()
        || owner.settings.presentation_write.active()
        || owner.flows.passphrase_account.active()
        || owner.flows.addition.active()
        || owner.flows.protected.slot_busy()
    {
        return refused(VAULT_SETTINGS_OUTCOME_BUSY, VaultNativeStatus::Ok);
    }
    if crate::viewing_api::wallet_settings_start_admission(&owner, facts)
        != crate::viewing_api::admission::VAULT_ADMISSION_OK
    {
        let reply = if crate::viewing_api::wallet_settings_start_admission(&owner, facts)
            == crate::viewing_api::admission::VAULT_ADMISSION_STORAGE
        {
            VAULT_SETTINGS_OUTCOME_STORAGE
        } else if crate::viewing_api::wallet_settings_start_admission(&owner, facts)
            == crate::viewing_api::admission::VAULT_ADMISSION_INACTIVE
        {
            VAULT_SETTINGS_OUTCOME_INACTIVE
        } else {
            VAULT_SETTINGS_OUTCOME_BUSY
        };
        return refused(reply, VaultNativeStatus::Ok);
    }
    if !crate::viewing_api::wallet_settings_work_live(&owner, ticket) {
        return invalid_result();
    }
    let Some(binding) = crate::viewing_api::wallet_settings_binding(&owner, session) else {
        return refused(VAULT_SETTINGS_OUTCOME_STALE, VaultNativeStatus::Ok);
    };
    let flow = SettingsFlow::new(
        ticket,
        operation,
        target,
        binding.identity,
        binding.epoch,
        clock_boot,
        now_ms,
    );
    let result = result_for(&flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    owner.settings.biometric_settings.flow = Some(flow);
    result
}

/// Starts an enable, disable or direct signing-policy operation on a live
/// registered credential-kind work ticket.
/// # Safety
/// `session`, `clock` and `facts` follow the bounded layout described by the C
/// header; `session` must be 8 bytes and `clock` 24 bytes.
#[allow(clippy::too_many_arguments)]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_settings_begin(
    ticket: u64,
    operation: u32,
    target: u32,
    session: *const u8,
    session_len: usize,
    now_ms: u64,
    facts: u32,
    clock: *const u8,
    clock_len: usize,
) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if session_len != 8 || clock_len != 24 {
            return invalid_result();
        }
        let session = match copy_bounded(session, session_len, 8) {
            Ok(value) => value,
            Err(_) => return invalid_result(),
        };
        let clock = match copy_bounded(clock, clock_len, 24) {
            Ok(value) => value,
            Err(_) => return invalid_result(),
        };
        let mut clock_boot = [0u8; 16];
        clock_boot.copy_from_slice(&clock[..16]);
        begin_inner(
            ticket, operation, target, &session, now_ms, facts, clock_boot,
        )
    })
}

/// Returns the current settings snapshot. Unknown tickets yield zeroes.
#[unsafe(no_mangle)]
pub extern "C" fn vault_settings_snapshot(ticket: u64) -> VaultSettingsSnapshot {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        healthy_lock()
            .map(|owner| owner.settings.biometric_settings.snapshot(ticket))
            .unwrap_or_default()
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultSettingsSnapshot::default()
    })
}

/// Returns the credential prompt metadata for a fallback or policy proof.
#[unsafe(no_mangle)]
pub extern "C" fn vault_settings_prompt(ticket: u64) -> VaultSettingsPrompt {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        healthy_lock()
            .map(|owner| owner.settings.biometric_settings.prompt(ticket))
            .unwrap_or_default()
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultSettingsPrompt::default()
    })
}

/// Returns the native work and bounded bytes for the current action revision.
#[unsafe(no_mangle)]
pub extern "C" fn vault_settings_work(ticket: u64) -> VaultSettingsWork {
    let empty = || VaultSettingsWork {
        status: VaultNativeStatus::InvalidHandle,
        work: VAULT_SETTINGS_WORK_NONE,
        revision: 0,
        reserved: 0,
        bytes: VaultMobileBuffer::empty(),
    };
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Ok(mut owner) = healthy_lock() else {
            let mut value = empty();
            value.status = VaultNativeStatus::Internal;
            return value;
        };
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
            return empty();
        };
        if !flow.active() || flow.awaiting_foreground || (!live && !flow.durable_wait()) {
            return empty();
        }
        let (work, bytes) = flow.work();
        if work == VAULT_SETTINGS_WORK_NONE {
            return empty();
        }
        flow.taken_revision = Some(flow.revision);
        if work == VAULT_SETTINGS_WORK_BIOMETRIC_BIND {
            flow.bind_action_revision = Some(flow.revision);
        }
        VaultSettingsWork {
            status: VaultNativeStatus::Ok,
            work,
            revision: flow.revision,
            reserved: 0,
            bytes: into_buffer(bytes),
        }
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        let mut value = empty();
        value.status = VaultNativeStatus::Internal;
        value
    })
}

/// Issues the one-use credential prompt token for a fallback or policy proof.
/// # Safety
/// `out` must be writable for 32 bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_settings_token(ticket: u64, out: *mut u8) -> VaultNativeStatus {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if out.is_null() {
            return VaultNativeStatus::InvalidInput;
        }
        if crate::ensure_custody_healthy().is_err() {
            return VaultNativeStatus::Internal;
        }
        let Ok(mut owner) = healthy_lock() else {
            return VaultNativeStatus::Internal;
        };
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
            return VaultNativeStatus::InvalidHandle;
        };
        if !live {
            flow.revoke(VAULT_SETTINGS_REASON_LOCK);
            return VaultNativeStatus::InvalidHandle;
        }
        if flow.phase != Phase::CredentialPrompt
            || flow.release.reason().is_some()
            || flow.expired(flow.now_ms)
        {
            return VaultNativeStatus::InvalidHandle;
        }
        let mut token = [0u8; 32];
        if getrandom::fill(&mut token).is_err() || token.iter().all(|b| *b == 0) {
            token.zeroize();
            return VaultNativeStatus::Unavailable;
        }
        if let Some(previous) = flow.challenge_token.as_mut() {
            previous.zeroize();
        }
        flow.challenge_token = Some(Zeroizing::new(token.to_vec()));
        // SAFETY: the caller supplies 32 writable bytes for this call.
        unsafe { std::slice::from_raw_parts_mut(out, 32) }.copy_from_slice(&token);
        token.zeroize();
        VaultNativeStatus::Ok
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultNativeStatus::Internal
    })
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

fn submit_inner(ticket: u64, supplied: &[u8], now_ms: u64) -> VaultLifecycleResult {
    let Ok(mut owner) = healthy_lock() else {
        return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
    };
    let now_ms = owner.observe_clock(now_ms);
    let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
    let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
        return refused(
            VAULT_SETTINGS_OUTCOME_STALE_OPERATION,
            VaultNativeStatus::Ok,
        );
    };
    flow.now_ms = now_ms;
    if !flow.active() {
        let outcome = flow.outcome;
        return result_for(flow, outcome, now_ms);
    }
    if flow.release.reason().is_some() {
        return result_for(flow, VAULT_SETTINGS_OUTCOME_CANCELLED, now_ms);
    }
    if flow.phase != Phase::CredentialPrompt {
        return result_for(flow, VAULT_SETTINGS_OUTCOME_STALE_OPERATION, now_ms);
    }
    if !live {
        flow.revoke(VAULT_SETTINGS_REASON_LOCK);
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    if flow.expired(now_ms) {
        flow.revoke(VAULT_SETTINGS_REASON_EXPIRED);
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    let valid = flow
        .challenge_token
        .as_ref()
        .is_some_and(|stored| constant_time_equal(stored.as_slice(), supplied));
    if !valid {
        return result_for(flow, VAULT_SETTINGS_OUTCOME_STALE_OPERATION, now_ms);
    }
    if let Some(previous) = flow.challenge_token.as_mut() {
        previous.zeroize();
    }
    flow.challenge_token = None;
    if flow.retrying_biometric() {
        flow.feedback = VAULT_SETTINGS_FEEDBACK_NONE;
        flow.advance(
            Phase::BiometricCheck,
            VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT,
        );
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    if flow.delay_until > now_ms {
        flow.delay_ms = flow.delay_until.saturating_sub(now_ms);
        flow.advance(
            Phase::CredentialPrompt,
            VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT,
        );
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    flow.delay_ms = 0;
    flow.delay_until = 0;
    flow.deadline_ms = now_ms.saturating_add(FLOW_TIMEOUT_MS);
    flow.deadline_started = true;
    flow.advance(Phase::RootRead, VAULT_SETTINGS_ACTION_ROOT_READ);
    result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
}

/// Consumes the one-use prompt token and advances to the protected-root read.
/// # Safety
/// `token` must be readable for `token_len == 32` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_settings_submit(
    ticket: u64,
    token: *const u8,
    token_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if crate::round_api::validate_now_ms(now_ms).is_err() || token_len != 32 {
            return invalid_result();
        }
        let supplied = match copy_bounded(token, token_len, 32) {
            Ok(value) => value,
            Err(_) => return invalid_result(),
        };
        submit_inner(ticket, &supplied, now_ms)
    })
}

fn work_done_root(
    ticket: u64,
    status: u32,
    revision: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    let Ok(mut owner) = healthy_lock() else {
        return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
    };
    let now_ms = owner.observe_clock(now_ms);
    let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
    let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
        return refused(
            VAULT_SETTINGS_OUTCOME_STALE_OPERATION,
            VaultNativeStatus::Ok,
        );
    };
    flow.now_ms = now_ms;
    if flow.revision != revision {
        return result_for(flow, VAULT_SETTINGS_OUTCOME_STALE_OPERATION, now_ms);
    }
    if !flow.active() {
        let outcome = flow.outcome;
        return result_for(flow, outcome, now_ms);
    }
    if flow.phase != Phase::RootRead {
        return result_for(flow, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST, now_ms);
    }
    if flow.release.reason().is_some() {
        return result_for(flow, VAULT_SETTINGS_OUTCOME_CANCELLED, now_ms);
    }
    if !live {
        flow.revoke(VAULT_SETTINGS_REASON_LOCK);
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    if flow.expired(now_ms) {
        flow.revoke(VAULT_SETTINGS_REASON_EXPIRED);
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    if status != VAULT_SETTINGS_WORK_RESULT_OK
        || bytes.len() != ROOT_RECORD_BYTES
        || RootRecord::from_protected_record(bytes).is_err()
    {
        flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
        return result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms);
    }
    flow.root = Some(Arc::new(Zeroizing::new(bytes.to_vec())));
    flow.feedback = VAULT_SETTINGS_FEEDBACK_NONE;
    flow.delay_ms = 0;
    flow.delay_until = 0;
    flow.advance(Phase::Probe, VAULT_SETTINGS_ACTION_PROBE);
    result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
}

fn work_done_late_bind(
    flow: &mut SettingsFlow,
    revision: u32,
    status: u32,
    now_ms: u64,
) -> Option<VaultLifecycleResult> {
    if flow.bind_action_revision != Some(revision) {
        return None;
    }
    if status == VAULT_SETTINGS_WORK_RESULT_OK {
        flow.bind_action_revision = None;
        flow.owns_new_enrollment = true;
        if flow.revision == revision && flow.active() && flow.release.reason().is_none() {
            return None;
        }
        let outcome = flow.prepared_outcome.unwrap_or_else(|| {
            let reason = flow.release.reason().unwrap_or(VAULT_SETTINGS_REASON_USER);
            if reason == VAULT_SETTINGS_REASON_EXPIRED {
                VAULT_SETTINGS_OUTCOME_EXPIRED
            } else if flow.outcome != VAULT_SETTINGS_OUTCOME_NONE {
                flow.outcome
            } else {
                VAULT_SETTINGS_OUTCOME_CANCELLED
            }
        });
        flow.prepare_retirement(outcome, false);
        return Some(result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms));
    }
    if flow.revision != revision {
        flow.bind_action_revision = None;
        if status == VAULT_SETTINGS_WORK_RESULT_UNCERTAIN
            || status == VAULT_SETTINGS_WORK_RESULT_LOST
        {
            flow.owns_new_enrollment = true;
            let outcome = flow
                .prepared_outcome
                .unwrap_or(VAULT_SETTINGS_OUTCOME_STORAGE);
            flow.prepare_retirement(outcome, false);
            return Some(result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms));
        }
        if flow.active() && flow.release.reason().is_some() {
            let outcome = flow.prepared_outcome.unwrap_or_else(|| {
                let reason = flow.release.reason().unwrap_or(VAULT_SETTINGS_REASON_USER);
                if reason == VAULT_SETTINGS_REASON_EXPIRED {
                    VAULT_SETTINGS_OUTCOME_EXPIRED
                } else {
                    VAULT_SETTINGS_OUTCOME_CANCELLED
                }
            });
            flow.complete(outcome);
            return Some(result_for(flow, outcome, now_ms));
        }
    }
    None
}

fn current_settings_flow(
    owner: &mut crate::viewing_api::ViewingOwner,
    ticket: u64,
    now_ms: u64,
) -> Result<(&mut SettingsFlow, bool), VaultLifecycleResult> {
    let binding_current = owner
        .settings
        .biometric_settings
        .current(ticket)
        .is_some_and(|flow| {
            crate::viewing_api::wallet_settings_binding_current(
                owner,
                &flow.identity,
                flow.session_epoch,
            )
        });
    let flow = owner
        .settings
        .biometric_settings
        .current_mut(ticket)
        .ok_or_else(|| {
            refused(
                VAULT_SETTINGS_OUTCOME_STALE_OPERATION,
                VaultNativeStatus::Ok,
            )
        })?;
    flow.now_ms = now_ms;
    Ok((flow, binding_current))
}

fn work_done_inner(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    if !valid_work_result(status) {
        return invalid_result();
    }
    if work == VAULT_SETTINGS_WORK_ROOT_READ {
        let root_phase = healthy_lock().ok().is_some_and(|owner| {
            owner
                .settings
                .biometric_settings
                .current(ticket)
                .is_some_and(|flow| flow.revision == revision && flow.phase == Phase::RootRead)
        });
        if root_phase {
            return work_done_root(ticket, status, revision, bytes, now_ms);
        }
    }
    {
        let Ok(mut owner) = healthy_lock() else {
            return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        let (flow, binding_current) = match current_settings_flow(&mut owner, ticket, now_ms) {
            Ok(current) => current,
            Err(result) => return result,
        };
        // An OS bind can complete on the very call that first observes
        // revocation. Move the owner out of Bind before consuming that result
        // so a new or uncertain enrollment is retired, never silently dropped.
        if work == VAULT_SETTINGS_WORK_BIOMETRIC_BIND
            && flow.bind_action_revision == Some(revision)
            && flow.phase == Phase::BiometricBind
            && flow.revision == revision
        {
            if !live {
                flow.revoke(VAULT_SETTINGS_REASON_LOCK);
            } else if flow.expired(now_ms) {
                flow.revoke(VAULT_SETTINGS_REASON_EXPIRED);
            } else if !binding_current {
                flow.revoke(VAULT_SETTINGS_REASON_SELECTION_REPLACED);
            }
        }
        let normal_bind = flow.phase == Phase::BiometricBind
            && flow.revision == revision
            && flow.active()
            && flow.release.reason().is_none();
        if !normal_bind
            && work == VAULT_SETTINGS_WORK_BIOMETRIC_BIND
            && let Some(result) = work_done_late_bind(flow, revision, status, now_ms)
        {
            return result;
        }
        if flow.revision != revision {
            return result_for(flow, VAULT_SETTINGS_OUTCOME_STALE_OPERATION, now_ms);
        }
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        let durable = flow.durable_wait();
        if flow.release.reason().is_some() && !durable {
            return result_for(flow, VAULT_SETTINGS_OUTCOME_CANCELLED, now_ms);
        }
        if !live && !durable {
            flow.revoke(VAULT_SETTINGS_REASON_LOCK);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if flow.expired(now_ms) && !durable {
            flow.revoke(VAULT_SETTINGS_REASON_EXPIRED);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if !binding_current && !durable {
            flow.revoke(VAULT_SETTINGS_REASON_SELECTION_REPLACED);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        match flow.phase {
            Phase::PolicyRead => {
                if work != VAULT_SETTINGS_WORK_POLICY_READ {
                    return result_for(flow, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST, now_ms);
                }
                if status != VAULT_SETTINGS_WORK_RESULT_OK {
                    flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
                    return result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms);
                }
                let Some(record) = PolicyRecord::decode(bytes) else {
                    flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
                    return result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms);
                };
                flow.policy = Some(record);
                match flow.operation {
                    VAULT_SETTINGS_OPERATION_ENABLE => {
                        if record.enrolled {
                            flow.complete(VAULT_SETTINGS_OUTCOME_COMPLETED);
                            result_for(flow, VAULT_SETTINGS_OUTCOME_COMPLETED, now_ms)
                        } else {
                            flow.expected_enrolled = true;
                            flow.expected_policy = VAULT_SETTINGS_POLICY_CREDENTIAL;
                            flow.advance(
                                Phase::BiometricPrompt,
                                VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT,
                            );
                            result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                        }
                    }
                    VAULT_SETTINGS_OPERATION_DISABLE => {
                        if !record.enrolled {
                            flow.complete(VAULT_SETTINGS_OUTCOME_COMPLETED);
                            result_for(flow, VAULT_SETTINGS_OUTCOME_COMPLETED, now_ms)
                        } else {
                            flow.expected_enrolled = false;
                            flow.expected_policy = VAULT_SETTINGS_POLICY_CREDENTIAL;
                            flow.advance(
                                Phase::BiometricPrompt,
                                VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT,
                            );
                            result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                        }
                    }
                    VAULT_SETTINGS_OPERATION_POLICY => {
                        if flow.target == VAULT_SETTINGS_POLICY_THEN_BIOMETRICS && !record.enrolled
                        {
                            flow.complete(VAULT_SETTINGS_OUTCOME_UNAVAILABLE);
                            return result_for(flow, VAULT_SETTINGS_OUTCOME_UNAVAILABLE, now_ms);
                        }
                        flow.expected_enrolled = record.enrolled;
                        flow.advance(
                            Phase::CredentialPrompt,
                            VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT,
                        );
                        result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                    }
                    _ => invalid_result(),
                }
            }
            Phase::BiometricBind => {
                if work != VAULT_SETTINGS_WORK_BIOMETRIC_BIND {
                    return result_for(flow, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST, now_ms);
                }
                if flow.bind_action_revision != Some(revision) {
                    return result_for(flow, VAULT_SETTINGS_OUTCOME_STALE_OPERATION, now_ms);
                }
                flow.bind_action_revision = None;
                if status != VAULT_SETTINGS_WORK_RESULT_OK {
                    let uncertain = matches!(
                        status,
                        VAULT_SETTINGS_WORK_RESULT_UNCERTAIN | VAULT_SETTINGS_WORK_RESULT_LOST
                    );
                    flow.owns_new_enrollment = uncertain;
                    let reply = flow.fail_or_retire(VAULT_SETTINGS_OUTCOME_STORAGE, uncertain);
                    result_for(flow, reply, now_ms)
                } else {
                    flow.owns_new_enrollment = true;
                    flow.expected_enrolled = true;
                    flow.expected_policy = VAULT_SETTINGS_POLICY_CREDENTIAL;
                    flow.readback = Some(ReadbackKind::Enable);
                    flow.advance(Phase::PolicyReadback, VAULT_SETTINGS_ACTION_POLICY_READ);
                    result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                }
            }
            Phase::PolicyWrite => {
                if flow.awaiting_foreground {
                    return result_for(flow, VAULT_SETTINGS_OUTCOME_STALE_OPERATION, now_ms);
                }
                if work != VAULT_SETTINGS_WORK_POLICY_WRITE {
                    return result_for(flow, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST, now_ms);
                }
                if status == VAULT_SETTINGS_WORK_RESULT_UNCERTAIN
                    || status == VAULT_SETTINGS_WORK_RESULT_LOST
                {
                    flow.complete(VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN);
                    return result_for(flow, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN, now_ms);
                }
                if status != VAULT_SETTINGS_WORK_RESULT_OK {
                    flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
                    return result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms);
                }
                flow.readback = Some(ReadbackKind::PolicyWrite);
                flow.advance(Phase::PolicyReadback, VAULT_SETTINGS_ACTION_POLICY_READ);
                result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
            }
            Phase::PolicyReadback => {
                if work != VAULT_SETTINGS_WORK_POLICY_READ {
                    return result_for(flow, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST, now_ms);
                }
                let record = (status == VAULT_SETTINGS_WORK_RESULT_OK)
                    .then(|| PolicyRecord::decode(bytes))
                    .flatten();
                let matches = record.is_some_and(|value| {
                    if flow.operation == VAULT_SETTINGS_OPERATION_POLICY {
                        value.policy == flow.target && value.enrolled == flow.expected_enrolled
                    } else {
                        value.enrolled == flow.expected_enrolled
                            && value.policy == VAULT_SETTINGS_POLICY_CREDENTIAL
                    }
                });
                if matches {
                    flow.complete(VAULT_SETTINGS_OUTCOME_COMPLETED);
                    result_for(flow, VAULT_SETTINGS_OUTCOME_COMPLETED, now_ms)
                } else if flow.readback == Some(ReadbackKind::Enable) && flow.owns_new_enrollment {
                    flow.prepare_retirement(VAULT_SETTINGS_OUTCOME_STORAGE, false);
                    result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                } else {
                    flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
                    result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms)
                }
            }
            Phase::RetireEnrollment => {
                if work != VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE {
                    return result_for(flow, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST, now_ms);
                }
                if status == VAULT_SETTINGS_WORK_RESULT_OK {
                    if let Some(outcome) = flow.prepared_outcome.take() {
                        flow.complete(outcome);
                        result_for(flow, outcome, now_ms)
                    } else {
                        flow.expected_enrolled = false;
                        flow.expected_policy = VAULT_SETTINGS_POLICY_CREDENTIAL;
                        flow.readback = Some(ReadbackKind::Removal);
                        flow.advance(Phase::PolicyReadback, VAULT_SETTINGS_ACTION_POLICY_READ);
                        result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                    }
                } else {
                    let outcome = if status == VAULT_SETTINGS_WORK_RESULT_FAILED {
                        VAULT_SETTINGS_OUTCOME_STORAGE
                    } else {
                        VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN
                    };
                    flow.complete(outcome);
                    result_for(flow, outcome, now_ms)
                }
            }
            _ => result_for(flow, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST, now_ms),
        }
    }
}

/// Reports the exact current native work result. Policy bytes are two bytes:
/// enrollment flag and signing-policy code. Any non-OK result fails closed.
/// # Safety
/// `bytes` must be null or readable for `len` bytes during this call.
#[allow(clippy::too_many_arguments)]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_settings_work_done(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let bytes = match copy_bounded(bytes, len, 128) {
            Ok(value) => value,
            Err(_) => return invalid_result(),
        };
        work_done_inner(ticket, work, status, revision, &bytes, now_ms)
    })
}

/// Reports the OS biometric result for the current prompt revision.
#[unsafe(no_mangle)]
pub extern "C" fn vault_settings_biometric_done(
    ticket: u64,
    revision: u32,
    outcome: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if crate::round_api::validate_now_ms(now_ms).is_err() || !valid_biometric_outcome(outcome) {
            return invalid_result();
        }
        let Ok(mut owner) = healthy_lock() else {
            return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        let foreground = crate::viewing_api::wallet_settings_foreground(&owner);
        let (flow, binding_current) = match current_settings_flow(&mut owner, ticket, now_ms) {
            Ok(current) => current,
            Err(result) => return result,
        };
        if flow.revision != revision {
            return result_for(flow, VAULT_SETTINGS_OUTCOME_STALE_OPERATION, now_ms);
        }
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if !matches!(flow.phase, Phase::BiometricPrompt | Phase::BiometricCheck) {
            return result_for(flow, VAULT_SETTINGS_OUTCOME_STALE_OPERATION, now_ms);
        }
        if flow.release.reason().is_some() {
            return result_for(flow, VAULT_SETTINGS_OUTCOME_CANCELLED, now_ms);
        }
        if !live {
            flow.revoke(VAULT_SETTINGS_REASON_LOCK);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if flow.expired(now_ms) {
            flow.revoke(VAULT_SETTINGS_REASON_EXPIRED);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if !binding_current {
            flow.revoke(VAULT_SETTINGS_REASON_SELECTION_REPLACED);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        match flow.phase {
            Phase::BiometricPrompt => match flow.operation {
                VAULT_SETTINGS_OPERATION_ENABLE => {
                    if outcome == VAULT_SETTINGS_BIOMETRIC_SUCCESS {
                        flow.advance(Phase::BiometricBind, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND);
                        result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                    } else if matches!(
                        outcome,
                        VAULT_SETTINGS_BIOMETRIC_STORAGE
                            | VAULT_SETTINGS_BIOMETRIC_NOT_CONFIGURED
                            | VAULT_SETTINGS_BIOMETRIC_INVALIDATED
                    ) {
                        flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
                        result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms)
                    } else if matches!(
                        outcome,
                        VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE | VAULT_SETTINGS_BIOMETRIC_LOCKOUT
                    ) {
                        flow.complete(VAULT_SETTINGS_OUTCOME_UNAVAILABLE);
                        result_for(flow, VAULT_SETTINGS_OUTCOME_UNAVAILABLE, now_ms)
                    } else {
                        flow.complete(VAULT_SETTINGS_OUTCOME_CANCELLED);
                        result_for(flow, VAULT_SETTINGS_OUTCOME_CANCELLED, now_ms)
                    }
                }
                VAULT_SETTINGS_OPERATION_DISABLE => {
                    if outcome == VAULT_SETTINGS_BIOMETRIC_SUCCESS {
                        flow.advance(
                            Phase::RetireEnrollment,
                            VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT,
                        );
                        result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                    } else if fallback_allowed(outcome) {
                        flow.feedback = VAULT_SETTINGS_FEEDBACK_NONE;
                        flow.advance(
                            Phase::CredentialPrompt,
                            VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT,
                        );
                        result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                    } else if matches!(
                        outcome,
                        VAULT_SETTINGS_BIOMETRIC_STORAGE
                            | VAULT_SETTINGS_BIOMETRIC_NOT_CONFIGURED
                            | VAULT_SETTINGS_BIOMETRIC_ERROR
                    ) {
                        flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
                        result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms)
                    } else {
                        flow.complete(VAULT_SETTINGS_OUTCOME_CANCELLED);
                        result_for(flow, VAULT_SETTINGS_OUTCOME_CANCELLED, now_ms)
                    }
                }
                _ => result_for(flow, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST, now_ms),
            },
            Phase::BiometricCheck => {
                if outcome == VAULT_SETTINGS_BIOMETRIC_SUCCESS {
                    flow.biometric_verified = true;
                    flow.request_policy_write(foreground);
                    result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                } else if outcome == VAULT_SETTINGS_BIOMETRIC_INVALIDATED {
                    flow.prepare_retirement(VAULT_SETTINGS_OUTCOME_UNAVAILABLE, false);
                    result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                } else if matches!(
                    outcome,
                    VAULT_SETTINGS_BIOMETRIC_STORAGE
                        | VAULT_SETTINGS_BIOMETRIC_NOT_CONFIGURED
                        | VAULT_SETTINGS_BIOMETRIC_ERROR
                ) {
                    flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
                    result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms)
                } else {
                    // Only the policy check follows a verified credential. Share
                    // the credential retry feedback codes across both relays.
                    flow.feedback = match outcome {
                        VAULT_SETTINGS_BIOMETRIC_CANCELLED | VAULT_SETTINGS_BIOMETRIC_MISMATCH => {
                            VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED
                        }
                        VAULT_SETTINGS_BIOMETRIC_LOCKOUT => {
                            VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT
                        }
                        _ => VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE,
                    };
                    flow.advance(
                        Phase::CredentialPrompt,
                        VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT,
                    );
                    result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
                }
            }
            _ => result_for(flow, VAULT_SETTINGS_OUTCOME_STALE_OPERATION, now_ms),
        }
    })
}

fn probe_inner(ticket: u64, credential: &[u8], mut now_ms: u64) -> VaultLifecycleResult {
    let (root, session, boot, generation) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
        };
        now_ms = owner.observe_clock(now_ms);
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        let (flow, binding_current) = match current_settings_flow(&mut owner, ticket, now_ms) {
            Ok(current) => current,
            Err(result) => return result,
        };
        if !flow.active() || flow.phase != Phase::Probe {
            return result_for(flow, VAULT_SETTINGS_OUTCOME_STALE_OPERATION, now_ms);
        }
        if flow.release.reason().is_some() {
            return result_for(flow, VAULT_SETTINGS_OUTCOME_CANCELLED, now_ms);
        }
        if !live {
            flow.revoke(VAULT_SETTINGS_REASON_LOCK);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if flow.expired(now_ms) {
            flow.revoke(VAULT_SETTINGS_REASON_EXPIRED);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if !binding_current {
            flow.revoke(VAULT_SETTINGS_REASON_SELECTION_REPLACED);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        let Some(root) = flow.root.clone() else {
            flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms);
        };
        flow.generation = flow.generation.wrapping_add(1);
        let generation = flow.generation;
        let session = flow.session_epoch.to_le_bytes();
        (root, session, flow.clock_boot, generation)
    };
    let reserved = steps::reserve(
        root.as_slice(),
        &[],
        &session,
        &[super::ENTRY_OLD_PASSCODE],
        now_ms,
        &boot,
    );
    let reserved_token = {
        let Ok(mut owner) = healthy_lock() else {
            return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
        };
        now_ms = owner.observe_clock(now_ms);
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
            let late = (reserved.code == steps::STEP_OK
                && reserved.token.len() == 32
                && !reserved.token_is_empty())
            .then(|| Arc::new(Zeroizing::new(reserved.token.to_vec())));
            drop(owner);
            if late.is_some() {
                let _ = cancel_wallet(late);
            }
            return refused(
                VAULT_SETTINGS_OUTCOME_STALE_OPERATION,
                VaultNativeStatus::Ok,
            );
        };
        if !flow.active()
            || flow.phase != Phase::Probe
            || flow.generation != generation
            || flow.release.reason().is_some()
            || !live
            || flow.expired(now_ms)
        {
            let late = (reserved.code == steps::STEP_OK
                && reserved.token.len() == 32
                && !reserved.token_is_empty())
            .then(|| Arc::new(Zeroizing::new(reserved.token.to_vec())));
            let outcome = flow.outcome;
            let result = result_for(
                flow,
                if flow.active() {
                    if flow.release.reason().is_some() {
                        VAULT_SETTINGS_OUTCOME_CANCELLED
                    } else {
                        VAULT_SETTINGS_OUTCOME_NONE
                    }
                } else {
                    outcome
                },
                now_ms,
            );
            drop(owner);
            if late.is_some() {
                let _ = cancel_wallet(late);
            }
            return result;
        }
        match reserved.code {
            steps::STEP_OK
                if reserved.token.len() == 32
                    && !reserved.token_is_empty()
                    && reserved.counter.len() == WALLET_COUNTER_BYTES =>
            {
                let token = Arc::new(Zeroizing::new(reserved.token.to_vec()));
                flow.release.set_token(Some(Arc::clone(&token)));
                flow.root = None;
                (token, flow.generation, flow.clock_boot)
            }
            steps::STEP_OK => {
                flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
                return result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms);
            }
            steps::STEP_DELAYED => {
                flow.root = None;
                flow.feedback = VAULT_SETTINGS_FEEDBACK_MISMATCH;
                flow.delay_ms = reserved.wait.min(3_600_000);
                flow.delay_until = now_ms.saturating_add(flow.delay_ms);
                flow.advance(
                    Phase::CredentialPrompt,
                    VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT,
                );
                return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
            }
            steps::STEP_PENDING => {
                flow.repeat(Phase::Probe, VAULT_SETTINGS_ACTION_PROBE, now_ms);
                return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
            }
            steps::STEP_STALE => {
                flow.complete(VAULT_SETTINGS_OUTCOME_STALE);
                return result_for(flow, VAULT_SETTINGS_OUTCOME_STALE, now_ms);
            }
            steps::STEP_INVALID => {
                flow.complete(VAULT_SETTINGS_OUTCOME_INVALID_REQUEST);
                return result_for(flow, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST, now_ms);
            }
            _ => {
                flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
                return result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms);
            }
        }
    };
    let (reserved_handle, generation, boot) = reserved_token;
    let reply = steps::probe(
        root.as_slice(),
        credential,
        &[],
        reserved_handle.as_slice(),
        now_ms,
        &boot,
    );
    drop(root);
    let Ok(mut owner) = healthy_lock() else {
        return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
        let cleanup = (reply.code == steps::STEP_PENDING && reply.token.len() == 32)
            .then(|| Arc::new(Zeroizing::new(reply.token.to_vec())));
        let result = refused(
            VAULT_SETTINGS_OUTCOME_STALE_OPERATION,
            VaultNativeStatus::Ok,
        );
        drop(owner);
        if cleanup.is_some() {
            let _ = cancel_wallet(cleanup);
        }
        return result;
    };
    if !flow.active() || flow.generation != generation {
        let cleanup = (reply.code == steps::STEP_PENDING && reply.token.len() == 32)
            .then(|| Arc::new(Zeroizing::new(reply.token.to_vec())));
        let outcome = flow.outcome;
        let result = result_for(
            flow,
            if flow.active() {
                VAULT_SETTINGS_OUTCOME_NONE
            } else {
                outcome
            },
            now_ms,
        );
        drop(owner);
        if cleanup.is_some() {
            let _ = cancel_wallet(cleanup);
        }
        return result;
    }
    if flow.release.reason().is_some() {
        return result_for(flow, VAULT_SETTINGS_OUTCOME_CANCELLED, now_ms);
    }
    if flow.expired(now_ms) {
        flow.revoke(VAULT_SETTINGS_REASON_EXPIRED);
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    if reply.code == steps::STEP_PENDING {
        if reply.token.len() != 32
            || reply.token_is_empty()
            || reply.counter.len() != WALLET_COUNTER_BYTES
            || reply.document.len() != WALLET_DOCUMENT_BYTES
            || !matches!(reply.extra.len(), 0 | 17)
        {
            let cleanup = (reply.token.len() == 32 && !reply.token_is_empty())
                .then(|| Arc::new(Zeroizing::new(reply.token.to_vec())));
            flow.release.set_token(cleanup.clone());
            flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
            let result = result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms);
            drop(owner);
            if cleanup.is_some() {
                let _ = cancel_wallet(cleanup);
            }
            return result;
        }
        let identity = if reply.extra.len() == 17 {
            let mut value = [0u8; 17];
            value.copy_from_slice(&reply.extra);
            Some(value)
        } else {
            None
        };
        if identity.is_some_and(|value| value != flow.identity) {
            let cleanup = Some(Arc::new(Zeroizing::new(reply.token.to_vec())));
            flow.release.set_token(cleanup.clone());
            flow.complete(VAULT_SETTINGS_OUTCOME_DENIED);
            let result = result_for(flow, VAULT_SETTINGS_OUTCOME_DENIED, now_ms);
            drop(owner);
            if cleanup.is_some() {
                let _ = cancel_wallet(cleanup);
            }
            return result;
        }
        flow.credential_identity_matched = identity.is_some();
        flow.release
            .set_token(Some(Arc::new(Zeroizing::new(reply.token.to_vec()))));
        flow.advance(Phase::Commit, VAULT_SETTINGS_ACTION_STEP);
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    let outcome = match reply.code {
        steps::STEP_STALE => VAULT_SETTINGS_OUTCOME_STALE,
        steps::STEP_INVALID => VAULT_SETTINGS_OUTCOME_INVALID_REQUEST,
        _ => VAULT_SETTINGS_OUTCOME_STORAGE,
    };
    flow.complete(outcome);
    result_for(flow, outcome, now_ms)
}

/// Borrows the vault credential once for the fallback or policy proof. The
/// real wallet commands reserve and probe are called inside this function off
/// the Viewing lock; the credential is zeroized on return.
/// # Safety
/// `credential` must be readable for `credential_len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_settings_probe(
    ticket: u64,
    credential: *const u8,
    credential_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if crate::round_api::validate_now_ms(now_ms).is_err()
            || credential_len == 0
            || credential_len > MAX_SECRET_BYTES
        {
            return invalid_result();
        }
        let credential = match copy_bounded(credential, credential_len, MAX_SECRET_BYTES) {
            Ok(value) if !value.is_empty() => value,
            _ => return invalid_result(),
        };
        probe_inner(ticket, credential.as_slice(), now_ms)
    })
}

fn step_commit(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let (token, generation) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        let (flow, binding_current) = match current_settings_flow(&mut owner, ticket, now_ms) {
            Ok(current) => current,
            Err(result) => return result,
        };
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if !live {
            flow.revoke(VAULT_SETTINGS_REASON_LOCK);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if !binding_current {
            flow.revoke(VAULT_SETTINGS_REASON_SELECTION_REPLACED);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if flow.phase != Phase::Commit {
            return result_for(flow, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST, now_ms);
        }
        if flow.expired(now_ms) || flow.release.reason().is_some() {
            flow.revoke(
                flow.release
                    .reason()
                    .unwrap_or(VAULT_SETTINGS_REASON_EXPIRED),
            );
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        let Some(token) = flow.release.token_cloned() else {
            flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms);
        };
        flow.commit_sent = true;
        flow.commit_in_flight = true;
        flow.generation = flow.generation.wrapping_add(1);
        (token, flow.generation)
    };
    let reply = steps::commit(token.as_slice());
    #[cfg(test)]
    crate::wallet_api::flow_test_hooks::pause(crate::wallet_api::flow_test_hooks::Point::Commit);
    let Ok(mut owner) = healthy_lock() else {
        let _ = cancel_wallet(Some(token));
        return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
    };
    let now_ms = owner.observe_clock(now_ms);
    if owner.settings.biometric_settings.current(ticket).is_none() {
        let result = refused(
            VAULT_SETTINGS_OUTCOME_STALE_OPERATION,
            VaultNativeStatus::Ok,
        );
        drop(owner);
        let cancel = cancel_wallet(Some(token));
        let _ = settle_ended_cancel_result(ticket, cancel, false, now_ms);
        return result;
    }
    let inactive = {
        let flow = owner
            .settings
            .biometric_settings
            .current(ticket)
            .expect("checked ticket flow");
        (!flow.active()).then(|| result_for(flow, flow.outcome, now_ms))
    };
    if let Some(result) = inactive {
        drop(owner);
        let cancel = cancel_wallet(Some(token));
        if let Some(updated) = settle_ended_cancel_result(ticket, cancel, false, now_ms) {
            return updated;
        }
        return result;
    }
    let flow = owner
        .settings
        .biometric_settings
        .current_mut(ticket)
        .expect("checked ticket flow");
    flow.commit_in_flight = false;
    if flow.phase != Phase::Commit || flow.generation != generation {
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    let settlement = reply
        .extra
        .first()
        .copied()
        .filter(|_| reply.extra.len() == 1);
    let cancelled = flow.release.reason().is_some() || flow.expired(now_ms);
    let (release_base, release_cancelled, release_uncertain_change) = match settlement {
        Some(1) => (VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN, cancelled, true),
        Some(0) if matches!(reply.code, steps::STEP_OK | steps::STEP_PENDING) && !cancelled => {
            flow.advance(Phase::Ack, VAULT_SETTINGS_ACTION_STEP);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        _ if !cancelled
            && matches!(reply.code, steps::STEP_STORAGE | steps::STEP_PENDING)
            && settlement.is_none() =>
        {
            flow.repeat(Phase::Commit, VAULT_SETTINGS_ACTION_STEP, now_ms);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        _ => {
            let reason = flow
                .release
                .reason()
                .unwrap_or(VAULT_SETTINGS_REASON_EXPIRED);
            let base = if cancelled {
                if reason == VAULT_SETTINGS_REASON_EXPIRED {
                    VAULT_SETTINGS_OUTCOME_EXPIRED
                } else {
                    VAULT_SETTINGS_OUTCOME_CANCELLED
                }
            } else {
                match reply.code {
                    steps::STEP_STALE => VAULT_SETTINGS_OUTCOME_STALE,
                    steps::STEP_INVALID => VAULT_SETTINGS_OUTCOME_INVALID_REQUEST,
                    _ if settlement == Some(2) => VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN,
                    _ => VAULT_SETTINGS_OUTCOME_STORAGE,
                }
            };
            (base, cancelled, false)
        }
    };
    flow.release.start(None);
    let pending = flow.release.take_token().or(Some(token));
    let commit_sent = flow.commit_sent;
    drop(owner);
    let canceled = cancel_wallet(pending);
    let Ok(mut owner) = healthy_lock() else {
        return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
        return refused(
            VAULT_SETTINGS_OUTCOME_STALE_OPERATION,
            VaultNativeStatus::Ok,
        );
    };
    let truth = if release_uncertain_change {
        ReleaseTruth::Uncertain
    } else if release_cancelled {
        if settlement == Some(0)
            && matches!(
                canceled,
                CancelOutcome::NoToken | CancelOutcome::Unchanged | CancelOutcome::Unknown
            )
        {
            ReleaseTruth::Clean
        } else {
            settings_truth(canceled, false, commit_sent)
        }
    } else if settlement == Some(1) {
        ReleaseTruth::Uncertain
    } else {
        settings_truth(canceled, false, commit_sent)
    };
    flow.release.finish_truth(truth);
    let base = if !flow.active() {
        ended_reason_outcome(flow.release.reason())
    } else if release_uncertain_change {
        VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN
    } else {
        release_base
    };
    if !flow.active() {
        let outcome = settings_final_outcome(flow, truth, base);
        flow.complete(outcome);
        return result_for(flow, outcome, now_ms);
    }
    let outcome = if truth != ReleaseTruth::Clean {
        VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN
    } else {
        release_base
    };
    flow.complete(outcome);
    result_for(flow, outcome, now_ms)
}

fn step_ack(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let (token, generation) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        let (flow, binding_current) = match current_settings_flow(&mut owner, ticket, now_ms) {
            Ok(current) => current,
            Err(result) => return result,
        };
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if !live {
            flow.revoke(VAULT_SETTINGS_REASON_LOCK);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if !binding_current {
            flow.revoke(VAULT_SETTINGS_REASON_SELECTION_REPLACED);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if flow.phase != Phase::Ack {
            return result_for(flow, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST, now_ms);
        }
        if flow.expired(now_ms) || flow.release.reason().is_some() {
            // The reservation token can still be released; do not advance to a
            // policy write or removal after cancellation.
            flow.revoke(
                flow.release
                    .reason()
                    .unwrap_or(VAULT_SETTINGS_REASON_EXPIRED),
            );
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        let Some(token) = flow.release.token_cloned() else {
            flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms);
        };
        flow.generation = flow.generation.wrapping_add(1);
        flow.ack_in_flight = true;
        (token, flow.generation)
    };
    let reply = steps::acknowledge(token.as_slice());
    #[cfg(test)]
    crate::wallet_api::flow_test_hooks::pause(crate::wallet_api::flow_test_hooks::Point::Ack);
    if reply.code == steps::STEP_OK {
        // The ACK reply carries a live one-use continuation grant. Release it
        // off the Viewing lock, then recheck the exact flow generation.
        let continuation_valid = reply.token.len() == 32 && !reply.token_is_empty();
        let late_grant = continuation_valid.then(|| Arc::new(Zeroizing::new(reply.token.to_vec())));
        let early = match healthy_lock() {
            Ok(mut owner) => {
                let now_ms = owner.observe_clock(now_ms);
                let value =
                    if let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) {
                        if !flow.active() {
                            Some(result_for(flow, flow.outcome, now_ms))
                        } else if flow.phase != Phase::Ack || flow.generation != generation {
                            Some(result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms))
                        } else {
                            if continuation_valid {
                                flow.release.start(None);
                            }
                            None
                        }
                    } else {
                        Some(refused(
                            VAULT_SETTINGS_OUTCOME_STALE_OPERATION,
                            VaultNativeStatus::Ok,
                        ))
                    };
                drop(owner);
                value
            }
            Err(_) => Some(refused(
                VAULT_SETTINGS_OUTCOME_STORAGE,
                VaultNativeStatus::Internal,
            )),
        };
        if let Some(result) = early {
            let cancel = cancel_wallet(late_grant);
            if let Some(updated) = settle_ended_cancel_result(ticket, cancel, true, now_ms) {
                return updated;
            }
            return result;
        }
        let cancel = if continuation_valid {
            cancel_wallet(late_grant)
        } else {
            CancelOutcome::NoToken
        };
        let released = continuation_valid
            && matches!(
                cancel,
                CancelOutcome::NoToken | CancelOutcome::Unchanged | CancelOutcome::Unknown
            );
        let Ok(mut owner) = healthy_lock() else {
            return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let foreground = crate::viewing_api::wallet_settings_foreground(&owner);
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
            return refused(
                VAULT_SETTINGS_OUTCOME_STALE_OPERATION,
                VaultNativeStatus::Ok,
            );
        };
        if !flow.active() {
            if flow.release.running() {
                let truth = settings_truth(cancel, true, flow.commit_sent);
                flow.release.finish_truth(truth);
                let base = ended_reason_outcome(flow.release.reason());
                let outcome = settings_final_outcome(flow, truth, base);
                flow.complete(outcome);
                return result_for(flow, outcome, now_ms);
            }
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if flow.phase != Phase::Ack || flow.generation != generation {
            flow.ack_in_flight = false;
            if flow.release.running() {
                let truth = settings_truth(cancel, true, flow.commit_sent);
                flow.release.finish_truth(truth);
                flow.bump();
            }
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        flow.ack_in_flight = false;
        if flow.release.running() {
            let truth = settings_truth(cancel, true, flow.commit_sent);
            flow.release.finish_truth(truth);
        }
        if !released {
            let outcome = if continuation_valid {
                VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN
            } else if flow.release.reason().is_some() {
                if flow.release.reason() == Some(VAULT_SETTINGS_REASON_EXPIRED) {
                    VAULT_SETTINGS_OUTCOME_EXPIRED
                } else {
                    VAULT_SETTINGS_OUTCOME_CANCELLED
                }
            } else {
                VAULT_SETTINGS_OUTCOME_STORAGE
            };
            flow.complete(outcome);
            return result_for(flow, outcome, now_ms);
        }
        flow.release.clear_token();
        if !live && flow.release.reason().is_none() {
            flow.revoke(VAULT_SETTINGS_REASON_LOCK);
        }
        if !flow.credential_identity_matched {
            flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
            return result_for(flow, VAULT_SETTINGS_OUTCOME_STORAGE, now_ms);
        }
        if flow.release.reason().is_some() || flow.expired(now_ms) {
            let reason = flow
                .release
                .reason()
                .unwrap_or(VAULT_SETTINGS_REASON_EXPIRED);
            let outcome = if reason == VAULT_SETTINGS_REASON_EXPIRED {
                VAULT_SETTINGS_OUTCOME_EXPIRED
            } else {
                VAULT_SETTINGS_OUTCOME_CANCELLED
            };
            flow.complete(outcome);
            return result_for(flow, outcome, now_ms);
        }
        match flow.operation {
            VAULT_SETTINGS_OPERATION_DISABLE => {
                if flow.policy.is_some_and(|record| record.enrolled) {
                    flow.advance(
                        Phase::RetireEnrollment,
                        VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT,
                    );
                } else {
                    flow.complete(VAULT_SETTINGS_OUTCOME_STORAGE);
                }
            }
            VAULT_SETTINGS_OPERATION_POLICY => {
                if flow.expected_enrolled {
                    flow.advance(
                        Phase::BiometricCheck,
                        VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT,
                    );
                } else {
                    flow.request_policy_write(foreground);
                }
            }
            _ => {
                flow.complete(VAULT_SETTINGS_OUTCOME_INVALID_REQUEST);
            }
        }
        return result_for(flow, flow.exit_reply(), now_ms);
    }
    let Ok(mut owner) = healthy_lock() else {
        return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
        return refused(
            VAULT_SETTINGS_OUTCOME_STALE_OPERATION,
            VaultNativeStatus::Ok,
        );
    };
    if !flow.active() {
        let outcome = flow.outcome;
        let pending = flow.release.running();
        let result = result_for(flow, outcome, now_ms);
        drop(owner);
        if pending {
            let cancel = cancel_wallet(Some(token));
            if let Some(updated) = settle_ended_cancel_result(ticket, cancel, false, now_ms) {
                return updated;
            }
        }
        return result;
    }
    if flow.phase != Phase::Ack || flow.generation != generation {
        flow.ack_in_flight = false;
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    flow.ack_in_flight = false;
    enum AckPlan {
        ContinueOnClean,
        Complete(u32),
    }
    let plan = if flow.expired(now_ms) {
        AckPlan::Complete(VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN)
    } else {
        match reply.code {
            steps::STEP_MISMATCH | steps::STEP_DUPLICATE | steps::STEP_DELAYED => {
                flow.credential_identity_matched = false;
                let feedback = if reply.code == steps::STEP_DUPLICATE {
                    VAULT_SETTINGS_FEEDBACK_DUPLICATE
                } else if reply.code == steps::STEP_DELAYED {
                    VAULT_SETTINGS_FEEDBACK_DELAYED
                } else {
                    VAULT_SETTINGS_FEEDBACK_MISMATCH
                };
                let delay = reply.wait.min(3_600_000);
                flow.delay_ms = delay;
                flow.delay_until = now_ms.saturating_add(delay);
                flow.feedback = feedback;
                flow.advance(
                    Phase::CredentialPrompt,
                    VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT,
                );
                AckPlan::ContinueOnClean
            }
            steps::STEP_PENDING => {
                flow.repeat(Phase::Ack, VAULT_SETTINGS_ACTION_STEP, now_ms);
                return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
            }
            steps::STEP_STALE => {
                let outcome = if flow.release.reason().is_some() {
                    VAULT_SETTINGS_OUTCOME_CANCELLED
                } else {
                    VAULT_SETTINGS_OUTCOME_STALE
                };
                AckPlan::Complete(outcome)
            }
            _ => AckPlan::Complete(VAULT_SETTINGS_OUTCOME_STORAGE),
        }
    };
    flow.release.start(None);
    let pending = flow.release.take_token().or(Some(token));
    let commit_sent = flow.commit_sent;
    drop(owner);
    let canceled = cancel_wallet(pending);
    let Ok(mut owner) = healthy_lock() else {
        return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
        return refused(
            VAULT_SETTINGS_OUTCOME_STALE_OPERATION,
            VaultNativeStatus::Ok,
        );
    };
    let truth = settings_truth(canceled, false, commit_sent);
    flow.release.finish_truth(truth);
    if !flow.active() {
        let base = ended_reason_outcome(flow.release.reason());
        let outcome = settings_final_outcome(flow, truth, base);
        flow.complete(outcome);
        return result_for(flow, outcome, now_ms);
    }
    match plan {
        AckPlan::ContinueOnClean => {
            if truth != ReleaseTruth::Clean {
                flow.complete(VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN);
                result_for(flow, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN, now_ms)
            } else if flow.release.reason().is_some() {
                let base = ended_reason_outcome(flow.release.reason());
                let outcome = settings_final_outcome(flow, truth, base);
                flow.complete(outcome);
                result_for(flow, outcome, now_ms)
            } else {
                // The release ended while the prompt continues; raise a fresh
                // revision/effect so clearing RELEASE_PENDING is observable.
                flow.bump();
                result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms)
            }
        }
        AckPlan::Complete(base) => {
            let outcome = if truth != ReleaseTruth::Clean {
                VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN
            } else {
                base
            };
            flow.complete(outcome);
            result_for(flow, outcome, now_ms)
        }
    }
}

impl SettingsFlow {
    fn exit_reply(&self) -> u32 {
        if self.outcome != VAULT_SETTINGS_OUTCOME_NONE {
            self.outcome
        } else if self.action == 0 {
            VAULT_SETTINGS_OUTCOME_STORAGE
        } else {
            VAULT_SETTINGS_OUTCOME_NONE
        }
    }
}

/// Performs the next real wallet step for the fresh proof: commit command 33,
/// then ACK command 4 and release of its one-use continuation with command 10.
#[unsafe(no_mangle)]
pub extern "C" fn vault_settings_step(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let acknowledge = healthy_lock().ok().is_some_and(|owner| {
            owner
                .settings
                .biometric_settings
                .current(ticket)
                .is_some_and(|flow| flow.active() && flow.phase == Phase::Ack)
        });
        if acknowledge {
            step_ack(ticket, now_ms)
        } else {
            step_commit(ticket, now_ms)
        }
    })
}

fn cancel_inner(ticket: u64, reason: u32, now_ms: u64) -> VaultLifecycleResult {
    let start = {
        let Ok(mut owner) = healthy_lock() else {
            return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
            return refused(VAULT_SETTINGS_OUTCOME_ABSENT, VaultNativeStatus::Ok);
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        let stored_reason = flow.release.remember_reason(reason);
        flow.root = None;
        if let Some(previous) = flow.challenge_token.as_mut() {
            previous.zeroize();
        }
        flow.challenge_token = None;
        if flow.release.running() {
            // The running release decides; a second cancel only remembers the
            // first reason and never completes the flow early.
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if flow.durable_wait() {
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if flow.commit_in_flight || flow.ack_in_flight {
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if flow.bind_action_revision.is_some() {
            // Remember the in-flight revision for work_done_late_bind. A
            // second cancellation must not dispatch another CANCEL worker.
            if flow.phase == Phase::Cancel {
                flow.action = 0;
                flow.unacked = false;
            } else {
                flow.revoke(stored_reason);
            }
            return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
        }
        if flow.release.token().is_none() {
            let base = ended_reason_outcome(Some(stored_reason));
            if flow.phase == Phase::RetireEnrollment && flow.prepared_outcome.is_some() {
                return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
            }
            if flow.owns_new_enrollment {
                flow.prepare_retirement(base, false);
                return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
            }
            flow.complete(base);
            return result_for(flow, base, now_ms);
        }
        flow.generation = flow.generation.wrapping_add(1);
        flow.release.start(Some(stored_reason));
        let commit_sent = flow.commit_sent;
        (flow.release.take_token(), commit_sent, stored_reason)
    };
    let (token, commit_sent, stored_reason) = start;
    let canceled = cancel_wallet(token);
    let Ok(mut owner) = healthy_lock() else {
        return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
        return refused(VAULT_SETTINGS_OUTCOME_ABSENT, VaultNativeStatus::Ok);
    };
    let truth = settings_truth(canceled, false, commit_sent);
    flow.release.finish_truth(truth);
    let reason = flow.release.reason().unwrap_or(stored_reason);
    let base = ended_reason_outcome(Some(reason));
    if !flow.active() {
        let outcome = settings_final_outcome(flow, truth, base);
        flow.complete(outcome);
        return result_for(flow, outcome, now_ms);
    }
    if truth != ReleaseTruth::Clean {
        flow.complete(VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN);
        return result_for(flow, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN, now_ms);
    }
    if flow.phase == Phase::RetireEnrollment && flow.prepared_outcome.is_some() {
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    if flow.owns_new_enrollment {
        flow.prepare_retirement(base, false);
        return result_for(flow, VAULT_SETTINGS_OUTCOME_NONE, now_ms);
    }
    flow.complete(base);
    result_for(flow, base, now_ms)
}

/// Cancels and cleans the exact flow. A newly owned enrollment is retired
/// before the cancelled or expired outcome is reported.
#[unsafe(no_mangle)]
pub extern "C" fn vault_settings_cancel(
    ticket: u64,
    reason: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if crate::round_api::validate_now_ms(now_ms).is_err() || !cancel_reason_valid(reason) {
            return invalid_result();
        }
        cancel_inner(ticket, reason, now_ms)
    })
}

/// Clears the pending effect for an exact action revision without changing the
/// state machine. Old acknowledgements are ignored.
#[unsafe(no_mangle)]
pub extern "C" fn vault_settings_ack_action(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let Ok(mut owner) = healthy_lock() else {
            return refused(VAULT_SETTINGS_OUTCOME_STORAGE, VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.settings.biometric_settings.current_mut(ticket) else {
            return refused(VAULT_SETTINGS_OUTCOME_ABSENT, VaultNativeStatus::Ok);
        };
        if revision != 0 && flow.revision == revision {
            flow.action = 0;
            flow.unacked = false;
        }
        let reply = if flow.active() {
            VAULT_SETTINGS_OUTCOME_NONE
        } else {
            flow.outcome
        };
        result_for(flow, reply, now_ms.max(flow.now_ms))
    })
}

/// Follows the settings deadline after an ordinary lifecycle event.
pub(crate) fn settings_follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    let foreground = crate::viewing_api::wallet_settings_foreground(owner);
    if owner.settings.biometric_settings.follow(now_ms, foreground) {
        result.dirty_owners |= crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS;
    }
    if let Some(wake) = owner.settings.biometric_settings.wake(now_ms) {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn publication_state_constants_are_distinct() {
        let actions = [
            VAULT_SETTINGS_ACTION_POLICY_READ,
            VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT,
            VAULT_SETTINGS_ACTION_BIOMETRIC_BIND,
            VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT,
            VAULT_SETTINGS_ACTION_ROOT_READ,
            VAULT_SETTINGS_ACTION_PROBE,
            VAULT_SETTINGS_ACTION_STEP,
            VAULT_SETTINGS_ACTION_POLICY_WRITE,
            VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT,
            VAULT_SETTINGS_ACTION_CANCEL,
        ];
        let mut seen = 0u32;
        for action in actions {
            assert_eq!(seen & action, 0);
            seen |= action;
        }
    }
}

#[cfg(test)]
mod exhaustive_tests;
