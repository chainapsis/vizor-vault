//! Credential operation owner.
//!
//! Rust owns the one credential state machine: admission, the one-use token,
//! prompt/retry/rewind state, the original 120-second deadline on the
//! sleep-inclusive clock, the durable reservation order (probe, policy read,
//! optional biometric, commit, wallet ACK, and enrollment cleanup),
//! explicit outcomes and the terminal receipt. Native keeps only input buffers,
//! the OS biometric prompt, the Keychain/Keystore policy read, and the file
//! work it reports back. A secret never enters a snapshot, effect, reply or
//! debug output; it is borrowed by the one secret-bearing call, copied into a
//! zeroizing local, and consumed there.
//!
//! The additive ABI uses one effect bit, `CREDENTIAL_CHANGED` (bit 30), and a
//! `VaultCredentialSnapshot` whose ordered action bits and revision are
//! acknowledged by `vault_credential_ack_action`. Until that acknowledgement
//! Rust repeats the effect. One worker call, `vault_credential_step`, performs
//! the commit and wallet ACK steps for the current STEP action. Events 15 and
//! 35..=40 keep their existing meanings.

use super::{
    admission::{
        KNOWN_FACTS, VAULT_ADMISSION_INACTIVE, VAULT_ADMISSION_OK, VAULT_ADMISSION_STORAGE,
        VAULT_FACT_FOREGROUND,
    },
    auto_lock::AutoLockEvent,
    lifecycle::*,
    private_work::{VAULT_WORK_CREDENTIAL, VAULT_WORK_SETUP, VAULT_WORK_SIGNING_ROUND},
    *,
};
use crate::wallet_api::release::{ReleaseState, ReleaseTruth};
use crate::wallet_api::{CancelOutcome, steps};
use crate::{VaultMobileBuffer, VaultNativeStatus, into_buffer};
use std::sync::Arc;
use vault_store::multi_wallet::RootRecord;
use zeroize::{Zeroize, Zeroizing};
pub(crate) mod post_grant;

/// Native reads the snapshot and executes the ordered action bits.
pub const LIFECYCLE_EFFECT_CREDENTIAL_CHANGED: u32 = 1 << 30;

/// Credential flow kind. The native work ticket names one flow; `parent`
/// names a setup or signing-approval parent when nonzero.
pub const VAULT_CREDENTIAL_KIND_UNLOCK: u32 = 1;
pub const VAULT_CREDENTIAL_KIND_DELETE: u32 = 2;
pub const VAULT_CREDENTIAL_KIND_SETUP: u32 = 3;
pub const VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL: u32 = 4;
pub const VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL: u32 = 5;
pub const VAULT_CREDENTIAL_KIND_PHRASE_VIEW: u32 = 6;
pub const VAULT_CREDENTIAL_KIND_NETWORK_SWITCH: u32 = 7;
pub const VAULT_CREDENTIAL_KIND_CHANGE: u32 = 8;

/// Operation wire purpose values.
pub const VAULT_CREDENTIAL_PURPOSE_UNLOCK: u32 = 1;
pub const VAULT_CREDENTIAL_PURPOSE_CURRENT: u32 = 2;
pub const VAULT_CREDENTIAL_PURPOSE_SET: u32 = 3;
pub const VAULT_CREDENTIAL_PURPOSE_CONFIRM: u32 = 4;
pub const VAULT_CREDENTIAL_PURPOSE_DELETE: u32 = 5;
pub const VAULT_CREDENTIAL_PURPOSE_AUTHORIZE: u32 = 6;

pub const VAULT_CREDENTIAL_METHOD_PIN: u32 = 1;
pub const VAULT_CREDENTIAL_METHOD_PASSWORD: u32 = 2;

pub const VAULT_CREDENTIAL_FEEDBACK_NONE: u32 = 0;
pub const VAULT_CREDENTIAL_FEEDBACK_MISMATCH: u32 = 1;
pub const VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH: u32 = 2;
pub const VAULT_CREDENTIAL_FEEDBACK_DUPLICATE: u32 = 3;
pub const VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED: u32 = 4;
#[cfg_attr(
    not(test),
    expect(
        dead_code,
        reason = "native credential ABI constant generated into the C header and Kotlin constants table"
    )
)]
pub const VAULT_CREDENTIAL_FEEDBACK_FACE_ID_UNAVAILABLE: u32 = 5;
#[cfg_attr(
    not(test),
    expect(
        dead_code,
        reason = "native credential ABI constant generated into the C header and Kotlin constants table"
    )
)]
pub const VAULT_CREDENTIAL_FEEDBACK_TOUCH_ID_UNAVAILABLE: u32 = 6;
pub const VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE: u32 = 7;
pub const VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT: u32 = 8;
pub const VAULT_CREDENTIAL_FEEDBACK_DELAYED: u32 = 9;

/// Ordered native actions in one snapshot revision. A snapshot names at most
/// one active action; native executes it, reports its result, then reads the
/// next revision. Acknowledgement clears the current action.
pub const VAULT_CREDENTIAL_ACTION_PROMPT: u32 = 1;
pub const VAULT_CREDENTIAL_ACTION_ROOT_READ: u32 = 1 << 1;
pub const VAULT_CREDENTIAL_ACTION_POLICY_READ: u32 = 1 << 2;
pub const VAULT_CREDENTIAL_ACTION_PROBE: u32 = 1 << 4;
pub const VAULT_CREDENTIAL_ACTION_BIOMETRIC: u32 = 1 << 6;
pub const VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC: u32 = 1 << 7;
pub const VAULT_CREDENTIAL_ACTION_STEP: u32 = 1 << 8;
pub const VAULT_CREDENTIAL_ACTION_CANCEL: u32 = 1 << 10;
pub const VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT: u32 = 1 << 12;

pub const VAULT_CREDENTIAL_WORK_NONE: u32 = 0;
pub const VAULT_CREDENTIAL_WORK_ROOT_READ: u32 = 1;
pub const VAULT_CREDENTIAL_WORK_POLICY_READ: u32 = 2;
pub const VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE: u32 = 5;
pub const VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE: u32 = 7;

pub const VAULT_CREDENTIAL_WORK_RESULT_OK: u32 = 0;
pub const VAULT_CREDENTIAL_WORK_RESULT_FAILED: u32 = 1;
pub const VAULT_CREDENTIAL_WORK_RESULT_UNREADABLE: u32 = 2;
pub const VAULT_CREDENTIAL_WORK_RESULT_UNCERTAIN: u32 = 3;
pub const VAULT_CREDENTIAL_WORK_RESULT_LOST: u32 = 4;
pub const VAULT_CREDENTIAL_WORK_RESULT_MISMATCH: u32 = 5;

pub const VAULT_CREDENTIAL_BIOMETRIC_SUCCESS: u32 = 1;
pub const VAULT_CREDENTIAL_BIOMETRIC_CANCELLED: u32 = 2;
pub const VAULT_CREDENTIAL_BIOMETRIC_UNAVAILABLE: u32 = 3;
pub const VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT: u32 = 4;
pub const VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED: u32 = 5;
pub const VAULT_CREDENTIAL_BIOMETRIC_STORAGE: u32 = 6;
pub const VAULT_CREDENTIAL_BIOMETRIC_NOT_CONFIGURED: u32 = 7;

pub const VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL: u32 = 1;
pub const VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS: u32 = 2;

pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_NONE: u32 = 0;
pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING: u32 = 1;
pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT: u32 = 2;
pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE: u32 = 3;
pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK: u32 = 4;
pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE: u32 = 5;

/// Explicit terminal outcome and immediate reply code. Native reads the code;
/// it never derives an answer from effect bits or a later phase read.
pub const VAULT_CREDENTIAL_OUTCOME_NONE: u32 = 0;
pub const VAULT_CREDENTIAL_OUTCOME_COMPLETED: u32 = 1;
pub const VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED: u32 = 2;
pub const VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED: u32 = 3;
pub const VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED: u32 = 4;
pub const VAULT_CREDENTIAL_OUTCOME_CANCELLED: u32 = 5;
pub const VAULT_CREDENTIAL_OUTCOME_ABSENT: u32 = 6;
pub const VAULT_CREDENTIAL_OUTCOME_STORAGE: u32 = 7;
pub const VAULT_CREDENTIAL_OUTCOME_STALE: u32 = 8;
pub const VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION: u32 = 9;
pub const VAULT_CREDENTIAL_OUTCOME_BUSY: u32 = 10;
pub const VAULT_CREDENTIAL_OUTCOME_INACTIVE: u32 = 11;
pub const VAULT_CREDENTIAL_OUTCOME_EXPIRED: u32 = 12;
pub const VAULT_CREDENTIAL_OUTCOME_DENIED: u32 = 13;
pub const VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE: u32 = 14;
pub const VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED: u32 = 15;
pub const VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN: u32 = 16;
pub const VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST: u32 = 17;
#[cfg_attr(
    not(test),
    expect(
        dead_code,
        reason = "native credential ABI constant generated into the C header and Kotlin constants table"
    )
)]
pub const VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING: u32 = 18;
#[cfg_attr(
    not(test),
    expect(
        dead_code,
        reason = "native credential ABI constant generated into the C header and Kotlin constants table"
    )
)]
pub const VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT: u32 = 19;
#[cfg_attr(
    not(test),
    expect(
        dead_code,
        reason = "native credential ABI constant generated into the C header and Kotlin constants table"
    )
)]
pub const VAULT_CREDENTIAL_OUTCOME_INVALID_LEASE: u32 = 20;
pub const VAULT_CREDENTIAL_OUTCOME_CONSUMED: u32 = 21;

/// Set while an off-main cleanup worker still owns a release and `outcome` is
/// not final. Native latches a cleanup fault only when this bit is clear.
pub const VAULT_CREDENTIAL_FLAG_RELEASE_PENDING: u32 = 1;

/// Cancellation reasons. They are explicit so an expiry is never inferred
/// from a later phase read.
pub const VAULT_CREDENTIAL_REASON_USER: u32 = 1;
pub const VAULT_CREDENTIAL_REASON_BACKGROUND: u32 = 2;
pub const VAULT_CREDENTIAL_REASON_LOCK: u32 = 3;
pub const VAULT_CREDENTIAL_REASON_EXPIRED: u32 = 4;
pub const VAULT_CREDENTIAL_REASON_SELECTION_REPLACED: u32 = 5;
pub const VAULT_CREDENTIAL_REASON_DETACHED: u32 = 6;
pub const VAULT_CREDENTIAL_REASON_CAPTURE: u32 = 7;

pub const VAULT_CREDENTIAL_PROMPT_DONE_BACK: u32 = 1;
pub const VAULT_CREDENTIAL_PROMPT_DONE_CANCEL: u32 = 2;

const FLOW_TIMEOUT_MS: u64 = SESSION_TIMEOUT.as_millis() as u64;
const MAX_SECRET_BYTES: usize = 64;

#[cfg(test)]
pub(crate) mod test_hooks {
    use std::sync::{Condvar, Mutex, OnceLock};

    #[derive(Default)]
    struct Pause {
        armed: bool,
        reached: bool,
        released: bool,
    }

    type PauseCell = (Mutex<Pause>, Condvar);

    static RESERVE_PAUSE: OnceLock<PauseCell> = OnceLock::new();
    static PROBE_PAUSE: OnceLock<PauseCell> = OnceLock::new();
    static COMMIT_PAUSE: OnceLock<PauseCell> = OnceLock::new();
    static ACK_PAUSE: OnceLock<PauseCell> = OnceLock::new();
    static CANCEL_WALLET_PAUSE: OnceLock<PauseCell> = OnceLock::new();

    fn reserve_pause() -> &'static PauseCell {
        RESERVE_PAUSE.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new()))
    }

    fn probe_pause() -> &'static PauseCell {
        PROBE_PAUSE.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new()))
    }

    fn commit_pause() -> &'static PauseCell {
        COMMIT_PAUSE.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new()))
    }

    fn ack_pause() -> &'static PauseCell {
        ACK_PAUSE.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new()))
    }

    fn cancel_wallet_pause() -> &'static PauseCell {
        CANCEL_WALLET_PAUSE.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new()))
    }

    fn arm(cell: &'static PauseCell) {
        let (lock, _) = cell;
        *lock.lock().unwrap() = Pause {
            armed: true,
            reached: false,
            released: false,
        };
    }

    fn wait(cell: &'static PauseCell) {
        let (lock, ready) = cell;
        let mut guard = lock.lock().unwrap();
        while !guard.reached {
            guard = ready.wait(guard).unwrap();
        }
    }

    fn release(cell: &'static PauseCell) {
        let (lock, ready) = cell;
        let mut guard = lock.lock().unwrap();
        guard.released = true;
        ready.notify_all();
    }

    fn pause(cell: &'static PauseCell) {
        let (lock, ready) = cell;
        let mut guard = lock.lock().unwrap();
        if !guard.armed {
            return;
        }
        guard.reached = true;
        ready.notify_all();
        while !guard.released {
            guard = ready.wait(guard).unwrap();
        }
        *guard = Pause::default();
    }

    pub(crate) fn arm_after_reserve() {
        arm(reserve_pause());
    }

    pub(crate) fn wait_reserve_reached() {
        wait(reserve_pause());
    }

    pub(crate) fn release_after_reserve() {
        release(reserve_pause());
    }

    pub(super) fn pause_after_reserve() {
        pause(reserve_pause());
    }

    pub(crate) fn arm_after_probe() {
        arm(probe_pause());
    }

    pub(crate) fn wait_probe_reached() {
        wait(probe_pause());
    }

    pub(crate) fn release_after_probe() {
        release(probe_pause());
    }

    pub(super) fn pause_after_probe() {
        pause(probe_pause());
    }

    pub(crate) fn arm_after_commit() {
        arm(commit_pause());
    }

    pub(crate) fn wait_commit_reached() {
        wait(commit_pause());
    }

    pub(crate) fn release_after_commit() {
        release(commit_pause());
    }

    pub(super) fn pause_after_commit() {
        pause(commit_pause());
    }

    pub(crate) fn arm_after_ack() {
        arm(ack_pause());
    }

    pub(crate) fn wait_ack_reached() {
        wait(ack_pause());
    }

    pub(crate) fn release_after_ack() {
        release(ack_pause());
    }

    pub(super) fn pause_after_ack() {
        pause(ack_pause());
    }

    pub(crate) fn arm_before_cancel_wallet() {
        arm(cancel_wallet_pause());
    }

    pub(crate) fn wait_before_cancel_wallet_reached() {
        wait(cancel_wallet_pause());
    }

    pub(crate) fn release_before_cancel_wallet() {
        release(cancel_wallet_pause());
    }

    pub(super) fn pause_before_cancel_wallet() {
        pause(cancel_wallet_pause());
    }
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultCredentialSnapshot {
    /// Credential flow ticket (native work ticket); zero for an unknown ticket.
    pub ticket: u64,
    /// Ordered `VAULT_CREDENTIAL_ACTION_*` bits. Zero after acknowledgement or
    /// while waiting for the user or a worker result.
    pub action: u32,
    /// Action revision acknowledged by `vault_credential_ack_action`. Older
    /// acknowledgements are ignored.
    pub revision: u32,
    /// `VAULT_CREDENTIAL_OUTCOME_*`: zero while active, then one explicit code.
    pub outcome: u32,
    /// `VAULT_CREDENTIAL_FLAG_*`; RELEASE_PENDING means outcome is not final.
    pub flags: u32,
    /// 0 = run the action now; above 0 = wait this many ms, then send WAKE.
    pub retry_delay_ms: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultCredentialPrompt {
    pub purpose: u32,
    pub method: u32,
    pub feedback: u32,
    pub reserved: u32,
    pub delay_ms: u64,
}

#[repr(C)]
pub struct VaultCredentialWork {
    pub status: VaultNativeStatus,
    pub work: u32,
    pub revision: u32,
    pub reserved: u32,
    pub bytes: VaultMobileBuffer,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Phase {
    Policy,
    Root,
    Prompt,
    Probe,
    Biometric,
    RetireBiometric,
    Commit,
    RemoveEnrollment,
    Ack,
    Terminal,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct PolicyState {
    enrolled: bool,
    signing_policy: u32,
}

impl PolicyState {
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
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL
                | VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS
        ) {
            return None;
        }
        // An enrolled second factor cannot be enabled without an enrollment.
        if !enrolled && policy != VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL {
            return None;
        }
        Some(Self {
            enrolled,
            signing_policy: policy,
        })
    }
}

fn reauthorize_kind(kind: u32) -> bool {
    matches!(
        kind,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
            | VAULT_CREDENTIAL_KIND_PHRASE_VIEW
            | VAULT_CREDENTIAL_KIND_NETWORK_SWITCH
    )
}

fn verification_intent_nonempty(intent: &[u8]) -> bool {
    intent.len() == 32 && intent.iter().any(|byte| *byte != 0)
}

/// The factor rule belongs to the protected intent, not to a caller-chosen
/// kind. A phrase intent can never be reduced to the signing policy. The
/// 32-byte verification intents have no tag, so their kind selects the same
/// account/signing policy rule.
fn intent_biometric_purpose(kind: u32, intent: &[u8]) -> Option<u32> {
    match kind {
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            if intent.len() == 33 && matches!(intent[0], 1..=3) =>
        {
            Some(VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING)
        }
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
            if (intent.len() == 33 && intent[0] == 6) || verification_intent_nonempty(intent) =>
        {
            Some(VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT)
        }
        VAULT_CREDENTIAL_KIND_PHRASE_VIEW if intent.len() == 33 && intent[0] == 4 => {
            Some(VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE)
        }
        VAULT_CREDENTIAL_KIND_NETWORK_SWITCH if verification_intent_nonempty(intent) => {
            Some(VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT)
        }
        _ => None,
    }
}

fn simple_biometric_purpose(kind: u32) -> u32 {
    match kind {
        VAULT_CREDENTIAL_KIND_UNLOCK | VAULT_CREDENTIAL_KIND_CHANGE => {
            VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK
        }
        VAULT_CREDENTIAL_KIND_DELETE => VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE,
        _ => VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_NONE,
    }
}

/// The one biometric decision table, matching SECURITY.md.
///
/// - Signing and account reveal follow the per-vault signing policy.
/// - Phrase viewing, deletion and unlock require the enrolled factor whenever
///   one is enrolled, regardless of the signing policy.
/// - Setup has no second factor here; its optional enrollment is a setup step.
pub(super) fn requires_biometric(purpose: u32, policy: PolicyState) -> bool {
    if !policy.enrolled {
        return false;
    }
    match purpose {
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING | VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT => {
            policy.signing_policy == VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS
        }
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE
        | VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK
        | VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE => true,
        _ => false,
    }
}

fn initial_prompt_purpose(kind: u32, purpose: u32) -> Option<u32> {
    match (kind, purpose) {
        (VAULT_CREDENTIAL_KIND_UNLOCK, VAULT_CREDENTIAL_PURPOSE_UNLOCK) => {
            Some(VAULT_CREDENTIAL_PURPOSE_UNLOCK)
        }
        (VAULT_CREDENTIAL_KIND_DELETE, VAULT_CREDENTIAL_PURPOSE_DELETE) => {
            Some(VAULT_CREDENTIAL_PURPOSE_DELETE)
        }
        (VAULT_CREDENTIAL_KIND_SETUP, VAULT_CREDENTIAL_PURPOSE_SET)
        | (VAULT_CREDENTIAL_KIND_SETUP, VAULT_CREDENTIAL_PURPOSE_CONFIRM) => {
            Some(VAULT_CREDENTIAL_PURPOSE_SET)
        }
        (VAULT_CREDENTIAL_KIND_CHANGE, VAULT_CREDENTIAL_PURPOSE_CURRENT)
        | (VAULT_CREDENTIAL_KIND_CHANGE, VAULT_CREDENTIAL_PURPOSE_SET)
        | (VAULT_CREDENTIAL_KIND_CHANGE, VAULT_CREDENTIAL_PURPOSE_CONFIRM) => {
            Some(VAULT_CREDENTIAL_PURPOSE_CURRENT)
        }
        (
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
            | VAULT_CREDENTIAL_KIND_PHRASE_VIEW
            | VAULT_CREDENTIAL_KIND_NETWORK_SWITCH,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        ) => Some(VAULT_CREDENTIAL_PURPOSE_AUTHORIZE),
        _ => None,
    }
}

fn valid_work_result(status: u32) -> bool {
    matches!(
        status,
        VAULT_CREDENTIAL_WORK_RESULT_OK
            | VAULT_CREDENTIAL_WORK_RESULT_FAILED
            | VAULT_CREDENTIAL_WORK_RESULT_UNREADABLE
            | VAULT_CREDENTIAL_WORK_RESULT_UNCERTAIN
            | VAULT_CREDENTIAL_WORK_RESULT_LOST
            | VAULT_CREDENTIAL_WORK_RESULT_MISMATCH
    )
}

fn valid_method(method: u32) -> bool {
    matches!(
        method,
        VAULT_CREDENTIAL_METHOD_PIN | VAULT_CREDENTIAL_METHOD_PASSWORD
    )
}

fn valid_kind(kind: u32) -> bool {
    matches!(
        kind,
        VAULT_CREDENTIAL_KIND_UNLOCK
            | VAULT_CREDENTIAL_KIND_DELETE
            | VAULT_CREDENTIAL_KIND_SETUP
            | VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
            | VAULT_CREDENTIAL_KIND_PHRASE_VIEW
            | VAULT_CREDENTIAL_KIND_NETWORK_SWITCH
            | VAULT_CREDENTIAL_KIND_CHANGE
    )
}

fn kind_needs_policy(kind: u32) -> bool {
    matches!(
        kind,
        VAULT_CREDENTIAL_KIND_UNLOCK
            | VAULT_CREDENTIAL_KIND_DELETE
            | VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
            | VAULT_CREDENTIAL_KIND_PHRASE_VIEW
            | VAULT_CREDENTIAL_KIND_NETWORK_SWITCH
            | VAULT_CREDENTIAL_KIND_CHANGE
    )
}

fn wallet_kind_field(flow: &CredentialFlow) -> Vec<u8> {
    match flow.kind {
        VAULT_CREDENTIAL_KIND_UNLOCK => vec![1],
        VAULT_CREDENTIAL_KIND_DELETE => vec![5],
        VAULT_CREDENTIAL_KIND_SETUP => vec![6, 1],
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL if flow.verification_only => vec![8],
        VAULT_CREDENTIAL_KIND_NETWORK_SWITCH => vec![9],
        VAULT_CREDENTIAL_KIND_CHANGE if flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CURRENT => {
            vec![crate::wallet_api::ENTRY_OLD_PASSCODE]
        }
        VAULT_CREDENTIAL_KIND_CHANGE => vec![crate::wallet_api::ENTRY_NEW_PASSCODE],
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
        | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
        | VAULT_CREDENTIAL_KIND_PHRASE_VIEW => vec![7],
        _ => Vec::new(),
    }
}

struct CredentialFlow {
    ticket: u64,
    kind: u32,
    purpose: u32,
    parent: u64,
    method: u32,
    phase: Phase,
    action: u32,
    revision: u32,
    outcome: u32,
    unacked: bool,
    prompt_purpose: u32,
    feedback: u32,
    delay_ms: u64,
    delay_until: u64,
    deadline_ms: u64,
    deadline_started: bool,
    now_ms: u64,
    policy: Option<PolicyState>,
    expected_policy: Option<u32>,
    admission_identity: Option<[u8; 17]>,
    identity: Option<[u8; 17]>,
    clock_boot: [u8; 16],
    verification_only: bool,
    biometric_purpose: u32,
    biometric_required: bool,
    biometric_retired: bool,
    retire_continue: bool,
    prepared_outcome: Option<u32>,
    settlement_changed: bool,
    commit_sent: bool,
    commit_in_flight: bool,
    retry_at_ms: u64,
    retry_delay_ms: u64,
    ack_timeout_dispatched: bool,
    root: Option<Arc<Zeroizing<Vec<u8>>>>,
    challenge_token: Option<Zeroizing<Vec<u8>>>,
    grant: Option<Zeroizing<Vec<u8>>>,
    post_grant_read: bool,
    consumed_approval: Option<[u8; 33]>,
    intent: Zeroizing<Vec<u8>>,
    session: Zeroizing<Vec<u8>>,
    release: ReleaseState,
    generation: u64,
}

impl CredentialFlow {
    #[allow(clippy::too_many_arguments)]
    fn new(
        ticket: u64,
        kind: u32,
        purpose: u32,
        parent: u64,
        method: u32,
        intent: &[u8],
        session: &[u8],
        now_ms: u64,
        expected_policy: Option<u32>,
        admission_identity: Option<[u8; 17]>,
        biometric_purpose: u32,
        clock_boot: [u8; 16],
        verification_only: bool,
    ) -> Self {
        let deadline_started = kind != VAULT_CREDENTIAL_KIND_CHANGE;
        let mut flow = Self {
            ticket,
            kind,
            purpose,
            parent,
            method,
            phase: Phase::Terminal,
            action: 0,
            revision: 0,
            outcome: VAULT_CREDENTIAL_OUTCOME_NONE,
            unacked: false,
            prompt_purpose: initial_prompt_purpose(kind, purpose)
                .unwrap_or(VAULT_CREDENTIAL_PURPOSE_UNLOCK),
            feedback: VAULT_CREDENTIAL_FEEDBACK_NONE,
            delay_ms: 0,
            delay_until: 0,
            deadline_ms: now_ms.saturating_add(FLOW_TIMEOUT_MS),
            deadline_started,
            now_ms,
            policy: None,
            expected_policy,
            admission_identity,
            identity: None,
            clock_boot,
            verification_only,
            biometric_purpose,
            biometric_required: false,
            biometric_retired: false,
            retire_continue: false,
            prepared_outcome: None,
            settlement_changed: false,
            commit_sent: false,
            commit_in_flight: false,
            retry_at_ms: 0,
            retry_delay_ms: 0,
            ack_timeout_dispatched: false,
            root: None,
            challenge_token: None,
            grant: None,
            post_grant_read: false,
            consumed_approval: None,
            intent: Zeroizing::new(intent.to_vec()),
            session: Zeroizing::new(session.to_vec()),
            release: ReleaseState::new(),
            generation: 0,
        };
        let purpose =
            initial_prompt_purpose(kind, purpose).unwrap_or(VAULT_CREDENTIAL_PURPOSE_UNLOCK);
        flow.set_prompt(purpose, VAULT_CREDENTIAL_FEEDBACK_NONE);
        flow
    }

    fn revoke(&mut self, reason: u32) {
        self.release.remember_reason(reason);
        self.root = None;
        if let Some(previous) = self.challenge_token.as_mut() {
            previous.zeroize();
        }
        self.challenge_token = None;
        self.drop_grant();
        self.intent.zeroize();
        self.session.zeroize();
        // A running release decides the outcome and keeps the flow live; the
        // first reason is remembered and applied when the release ends.
        if self.release.running()
            || !self.active()
            || matches!(self.phase, Phase::RemoveEnrollment | Phase::Ack)
            || (self.phase == Phase::Commit && self.commit_in_flight)
        {
            return;
        }
        if self.action != VAULT_CREDENTIAL_ACTION_CANCEL {
            self.action = VAULT_CREDENTIAL_ACTION_CANCEL;
            self.retry_at_ms = 0;
            self.retry_delay_ms = 0;
            self.bump();
        }
    }

    fn drop_grant(&mut self) {
        if let Some(token) = self.grant.take()
            && token.len() == 32
            && token.iter().any(|byte| *byte != 0)
        {
            self.release.push_grant(token);
        }
    }

    fn note_dropped_grant(&mut self, token: &[u8]) {
        if token.len() == 32 && token.iter().any(|byte| *byte != 0) {
            self.release.push_grant(Zeroizing::new(token.to_vec()));
        }
    }

    fn active(&self) -> bool {
        self.phase != Phase::Terminal
    }

    fn kind_needs_identity(&self) -> bool {
        kind_needs_policy(self.kind)
    }

    fn identity_or_expected_mismatch(&self, identity: Option<[u8; 17]>) -> bool {
        let Some(identity) = identity else {
            return false;
        };
        self.admission_identity
            .is_some_and(|expected| identity != expected)
    }

    fn snapshot(&self) -> VaultCredentialSnapshot {
        VaultCredentialSnapshot {
            ticket: self.ticket,
            action: self.action,
            revision: self.revision,
            outcome: self.outcome,
            flags: if self.release.running() {
                VAULT_CREDENTIAL_FLAG_RELEASE_PENDING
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

    fn prompt(&self) -> VaultCredentialPrompt {
        VaultCredentialPrompt {
            purpose: self.prompt_purpose,
            method: self.method,
            feedback: self.feedback,
            reserved: 0,
            delay_ms: self.delay_ms,
        }
    }

    pub(super) fn pending_effect(&self) -> bool {
        self.action != 0 || self.unacked
    }

    fn bump(&mut self) {
        self.revision = self.revision.saturating_add(1).max(1);
        self.unacked = true;
        self.generation = self.generation.wrapping_add(1);
    }

    fn advance(&mut self, phase: Phase, action: u32) {
        self.phase = phase;
        self.action = action;
        self.retry_at_ms = 0;
        self.retry_delay_ms = 0;
        self.bump();
    }

    fn repeat_action(&mut self, phase: Phase, action: u32, now_ms: u64) {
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
        if !self.active() {
            return None;
        }
        let deadline =
            (self.deadline_started && now_ms < self.deadline_ms).then(|| self.deadline_ms - now_ms);
        let retry = (self.retry_at_ms > now_ms).then(|| self.retry_at_ms - now_ms);
        match (deadline, retry) {
            (Some(left), Some(retry)) => Some(left.min(retry)),
            (Some(left), None) => Some(left),
            (None, Some(retry)) => Some(retry),
            (None, None) => None,
        }
    }

    fn after_pin_proof(&mut self) {
        if self.kind == VAULT_CREDENTIAL_KIND_DELETE && self.identity.is_none() {
            self.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        } else {
            self.advance(Phase::Commit, VAULT_CREDENTIAL_ACTION_STEP);
        }
    }

    fn set_prompt(&mut self, purpose: u32, feedback: u32) {
        self.prompt_purpose = purpose;
        self.feedback = feedback;
        self.advance(Phase::Prompt, VAULT_CREDENTIAL_ACTION_PROMPT);
    }

    fn clear_secrets(&mut self) {
        self.root = None;
        self.release.clear_if_idle();
        self.challenge_token = None;
        self.intent.zeroize();
        self.session.zeroize();
    }

    fn complete(&mut self, outcome: u32) -> u32 {
        if self.kind == VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            && matches!(
                outcome,
                VAULT_CREDENTIAL_OUTCOME_COMPLETED
                    | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
                    | VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED
                    | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED
            )
            && self.intent.len() == 33
        {
            let mut approval = [0u8; 33];
            approval.copy_from_slice(&self.intent);
            self.consumed_approval = Some(approval);
        }
        self.outcome = outcome;
        self.phase = Phase::Terminal;
        self.action = 0;
        self.retry_at_ms = 0;
        self.retry_delay_ms = 0;
        self.ack_timeout_dispatched = false;
        self.bump();
        self.clear_secrets();
        outcome
    }

    fn expired(&self, now_ms: u64) -> bool {
        self.deadline_started && now_ms >= self.deadline_ms
    }
}

#[derive(Default)]
pub(crate) struct CredentialOperations {
    flow: Option<CredentialFlow>,
    resend: bool,
    consumed_approvals: Vec<([u8; 33], u64)>,
}

impl CredentialOperations {
    pub(crate) fn active(&self) -> bool {
        self.flow.as_ref().is_some_and(CredentialFlow::active)
    }

    pub(crate) fn busy(&self) -> bool {
        self.flow
            .as_ref()
            .is_some_and(|flow| flow.active() || flow.release.running())
    }

    fn current(&self, ticket: u64) -> Option<&CredentialFlow> {
        self.flow.as_ref().filter(|flow| flow.ticket == ticket)
    }

    fn current_mut(&mut self, ticket: u64) -> Option<&mut CredentialFlow> {
        self.flow.as_mut().filter(|flow| flow.ticket == ticket)
    }

    pub(super) fn pending_effect(&self) -> bool {
        self.resend
            || self
                .flow
                .as_ref()
                .is_some_and(CredentialFlow::pending_effect)
    }

    pub(super) fn snapshot(&self, ticket: u64) -> VaultCredentialSnapshot {
        self.current(ticket)
            .map_or(VaultCredentialSnapshot::default(), CredentialFlow::snapshot)
    }

    pub(super) fn prompt(&self, ticket: u64) -> VaultCredentialPrompt {
        self.current(ticket)
            .map_or(VaultCredentialPrompt::default(), CredentialFlow::prompt)
    }

    pub(super) fn wake(&self, now_ms: u64) -> Option<u64> {
        self.flow.as_ref()?.next_wake(now_ms)
    }

    pub(super) fn revoke(&mut self, reason: u32) {
        if let Some(flow) = self.flow.as_mut() {
            flow.revoke(reason);
        }
    }

    fn remember_approval(&mut self, approval: [u8; 33], parent: u64) {
        const MAX_CONSUMED_APPROVALS: usize = 64;
        if !self
            .consumed_approvals
            .iter()
            .any(|(existing, _)| existing == &approval)
        {
            if self.consumed_approvals.len() >= MAX_CONSUMED_APPROVALS {
                self.consumed_approvals.remove(0);
            }
            self.consumed_approvals.push((approval, parent));
        }
    }

    fn approval_consumed(&self, intent: &[u8]) -> bool {
        let Ok(intent) = <[u8; 33]>::try_from(intent) else {
            return false;
        };
        self.consumed_approvals
            .iter()
            .any(|(existing, _)| existing == &intent)
            || self
                .flow
                .as_ref()
                .and_then(|flow| flow.consumed_approval)
                .is_some_and(|existing| existing == intent)
    }

    pub(super) fn observe(&mut self, event: AutoLockEvent, now_ms: u64, lock: bool) {
        let Some(flow) = self.flow.as_mut() else {
            return;
        };
        flow.clear_due_retry(now_ms);
        if event == AutoLockEvent::Wake && !lock && flow.release.on_wake(now_ms) {
            flow.unacked = true;
        }
        let revoke = match event {
            AutoLockEvent::Background => Some(if lock {
                VAULT_CREDENTIAL_REASON_LOCK
            } else {
                VAULT_CREDENTIAL_REASON_BACKGROUND
            }),
            AutoLockEvent::Inactive | AutoLockEvent::LockNow => {
                lock.then_some(VAULT_CREDENTIAL_REASON_LOCK)
            }
            AutoLockEvent::Active | AutoLockEvent::Admission | AutoLockEvent::Wake => {
                lock.then_some(VAULT_CREDENTIAL_REASON_LOCK)
            }
        };
        if let Some(reason) = revoke {
            flow.revoke(reason);
        } else if flow.active() && flow.expired(now_ms) {
            if flow.release.running() {
                flow.release
                    .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
            } else if flow.phase == Phase::Ack {
                if !flow.ack_timeout_dispatched {
                    flow.ack_timeout_dispatched = true;
                    flow.release
                        .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
                    flow.advance(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP);
                }
            } else {
                flow.revoke(VAULT_CREDENTIAL_REASON_EXPIRED);
            }
        } else if flow.expired(now_ms) {
            if flow.post_grant_read {
                flow.release
                    .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
            }
            flow.drop_grant();
        }
    }

    pub(super) fn follow(&mut self, now_ms: u64) -> bool {
        let resend = std::mem::take(&mut self.resend);
        let Some(flow) = self.flow.as_mut() else {
            return false;
        };
        if flow.expired(now_ms) {
            if flow.post_grant_read {
                flow.release
                    .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
            }
            flow.drop_grant();
        }
        flow.clear_due_retry(now_ms);
        if flow.active() && flow.expired(now_ms) {
            if flow.release.running() {
                flow.release
                    .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
            } else if flow.phase == Phase::Ack {
                if !flow.ack_timeout_dispatched {
                    flow.ack_timeout_dispatched = true;
                    flow.release
                        .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
                    flow.advance(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP);
                }
            } else {
                flow.revoke(VAULT_CREDENTIAL_REASON_EXPIRED);
            }
        }
        resend || flow.pending_effect()
    }

    #[cfg(any(test, target_os = "android"))]
    pub(super) fn undelivered(&mut self) {
        if self.flow.is_some() {
            self.resend = true;
        }
    }
}

/// What a credential call returns. The fields are the existing lifecycle
/// result so native keeps one effect/reply contract; `ticket` is the exact
/// credential ticket and `reply` is an explicit `VAULT_CREDENTIAL_OUTCOME_*`.
fn result_for(flow: &CredentialFlow, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(
        if flow.pending_effect() {
            LIFECYCLE_EFFECT_CREDENTIAL_CHANGED
        } else {
            0
        },
        0,
    );
    result.ticket = flow.ticket;
    result.reply = reply;
    result.wake_ms = flow.next_wake(now_ms).unwrap_or(0);
    result
}

fn refused_result(reply: u32) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    result.reply = reply;
    result
}

fn invalid_result() -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    result.status = VaultNativeStatus::InvalidInput;
    result.reply = VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST;
    result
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
    // SAFETY: the caller keeps `len` readable bytes alive for this call and
    // `len` is bounded before any slice is formed.
    let source = unsafe { std::slice::from_raw_parts(bytes, len) };
    Ok(Zeroizing::new(source.to_vec()))
}

fn valid_session(session: &[u8]) -> bool {
    session.len() == 8 && session.iter().any(|b| *b != 0)
}

fn selected_credential_identity(owner: &ViewingOwner) -> Option<[u8; 17]> {
    if super::selection_mutation_pending(owner) {
        return None;
    }
    let wallet = owner.wallet.as_ref()?;
    let mut identity = [0u8; 17];
    identity[0] = wallet.credential_method() as u8;
    identity[1..].copy_from_slice(&wallet.selection().wallet_id());
    Some(identity)
}

#[allow(clippy::too_many_arguments)]
fn begin_inner(
    ticket: u64,
    kind: u32,
    purpose: u32,
    parent: u64,
    method: u32,
    intent: &[u8],
    session: &[u8],
    now_ms: u64,
    facts: u32,
    expected_signing_policy: u32,
    clock_boot: [u8; 16],
) -> VaultLifecycleResult {
    if ticket == 0
        || !valid_kind(kind)
        || initial_prompt_purpose(kind, purpose).is_none()
        || !valid_method(method)
        || facts & !KNOWN_FACTS != 0
        || facts & VAULT_FACT_FOREGROUND == 0
        || crate::round_api::validate_now_ms(now_ms).is_err()
    {
        return invalid_result();
    }
    let reauthorize = reauthorize_kind(kind);
    let (biometric_purpose, expected_policy, verification_only) = if reauthorize {
        if !valid_session(session) {
            return invalid_result();
        }
        let Some(biometric_purpose) = intent_biometric_purpose(kind, intent) else {
            return invalid_result();
        };
        let verification_only = match kind {
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL => intent.len() == 32,
            VAULT_CREDENTIAL_KIND_NETWORK_SWITCH => true,
            _ => false,
        };
        if !matches!(
            expected_signing_policy,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL
                | VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS
        ) {
            return invalid_input();
        }
        (
            biometric_purpose,
            Some(expected_signing_policy),
            verification_only,
        )
    } else {
        if expected_signing_policy != 0 {
            return invalid_input();
        }
        if !intent.is_empty() || !session.is_empty() {
            return invalid_input();
        }
        (simple_biometric_purpose(kind), None, false)
    };
    if parent == ticket {
        return invalid_input();
    }
    let expected_parent = match kind {
        VAULT_CREDENTIAL_KIND_SETUP => Some(VAULT_WORK_SETUP),
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL => Some(VAULT_WORK_SIGNING_ROUND),
        _ => None,
    };
    match expected_parent {
        Some(_) => {
            if parent == 0 {
                return invalid_input();
            }
        }
        None if parent != 0 => return invalid_input(),
        None => {}
    }
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    if let Some(parent_kind) = expected_parent {
        let live = owner.private_work.live(parent);
        let kinds = owner.private_work.kinds_of(&[parent]);
        let exact = live && kinds == 1 << parent_kind;
        let adopted_round = kind == VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            && parent_kind == VAULT_WORK_SIGNING_ROUND
            && live
            && kinds == 1 << super::private_work::VAULT_WORK_UNIFIED_SCAN
            && super::unified_flow::owns_adopted_request_round(&owner, parent);
        if !exact && !adopted_round {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        }
    }
    let admission = if parent == 0 {
        crate::viewing_api::admission::decide_start(&owner, facts)
    } else {
        crate::viewing_api::admission::decide_child(&owner, facts)
    };
    if admission != VAULT_ADMISSION_OK {
        let reply = match admission {
            VAULT_ADMISSION_STORAGE => VAULT_CREDENTIAL_OUTCOME_STORAGE,
            VAULT_ADMISSION_INACTIVE => VAULT_CREDENTIAL_OUTCOME_INACTIVE,
            _ => VAULT_CREDENTIAL_OUTCOME_BUSY,
        };
        return refused_result(reply);
    }
    if !owner.private_work.live(ticket)
        || owner.private_work.kinds_of(&[ticket]) != 1 << VAULT_WORK_CREDENTIAL
    {
        return invalid_input();
    }
    if owner.extra_word.active() || owner.addition.active() {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_BUSY);
    }
    if kind == VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL && owner.operation.approval_consumed(intent) {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_CONSUMED);
    }
    // A credential that belongs to the active protected slot's own ticket is
    // allowed; every other credential start is refused while the slot is busy.
    if owner.protected.slot_busy_except(ticket)
        || owner.operation.active()
        || owner.biometric_settings.active()
        || owner.presentation_write.active()
    {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_BUSY);
    }
    let admission_identity = if reauthorize {
        let Some(identity) = selected_credential_identity(&owner) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE);
        };
        Some(identity)
    } else {
        None
    };
    let mut dropped_grants = Vec::new();
    let mut dropped_ticket = 0u64;
    if let Some(mut old) = owner.operation.flow.take() {
        dropped_ticket = old.ticket;
        dropped_grants.append(&mut old.release.take_grants());
        if let Some(grant) = old.grant.take()
            && grant.len() == 32
            && grant.iter().any(|byte| *byte != 0)
        {
            dropped_grants.push(grant);
        }
        if let Some(approval) = old.consumed_approval {
            owner.operation.remember_approval(approval, old.parent);
        }
    }
    let flow = CredentialFlow::new(
        ticket,
        kind,
        purpose,
        parent,
        method,
        intent,
        session,
        now_ms,
        expected_policy,
        admission_identity,
        biometric_purpose,
        clock_boot,
        verification_only,
    );
    let result = result_for(&flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    owner.operation.flow = Some(flow);
    drop(owner);
    release_credential_grants_off_main(dropped_ticket, dropped_grants);
    result
}

fn invalid_input() -> VaultLifecycleResult {
    let mut result = invalid_result();
    result.status = VaultNativeStatus::InvalidInput;
    result
}

fn invalid_input_result() -> VaultLifecycleResult {
    invalid_input()
}

/// Starts a credential flow on a live `VAULT_WORK_CREDENTIAL` ticket.
/// # Safety
/// `intent` and `session` must be null or readable for their stated lengths
/// during this call; the lengths are bounded before any slice is formed.
#[allow(clippy::too_many_arguments)]
unsafe fn credential_begin_impl(
    ticket: u64,
    kind: u32,
    purpose: u32,
    parent: u64,
    method: u32,
    intent: *const u8,
    intent_len: usize,
    session: *const u8,
    session_len: usize,
    now_ms: u64,
    facts: u32,
    expected_signing_policy: u32,
    clock: *const u8,
    clock_len: usize,
) -> VaultLifecycleResult {
    if clock_len != 24 {
        return invalid_input_result();
    }
    let clock = match copy_bounded(clock, clock_len, 24) {
        Ok(value) if value.len() == 24 => value,
        _ => return invalid_input_result(),
    };
    let mut clock_boot = [0u8; 16];
    clock_boot.copy_from_slice(&clock[..16]);
    if clock_boot.iter().all(|byte| *byte == 0) {
        return invalid_input_result();
    }
    let intent = match copy_bounded(intent, intent_len, 64) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    let session = match copy_bounded(session, session_len, 16) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    begin_inner(
        ticket,
        kind,
        purpose,
        parent,
        method,
        &intent,
        &session,
        now_ms,
        facts,
        expected_signing_policy,
        clock_boot,
    )
}

/// Writes one fresh one-use challenge token for the current prompt. The token
/// exists only in Rust's zeroizing storage and the caller's out buffer; it is
/// never stored in the snapshot, effects, logs or debug output.
/// # Safety
/// `out` must be writable for 32 bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_token(ticket: u64, out: *mut u8) -> VaultNativeStatus {
    let status = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if out.is_null() {
            return VaultNativeStatus::InvalidInput;
        }
        if crate::ensure_custody_healthy().is_err() {
            return VaultNativeStatus::Internal;
        }
        let Ok(mut owner) = healthy_lock() else {
            return VaultNativeStatus::Internal;
        };
        let live = owner.private_work.live(ticket);
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return VaultNativeStatus::InvalidHandle;
        };
        if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return VaultNativeStatus::InvalidHandle;
        }
        if flow.phase != Phase::Prompt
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
        let mut stored = Zeroizing::new(token.to_vec());
        if let Some(previous) = flow.challenge_token.as_mut() {
            previous.zeroize();
        }
        flow.challenge_token = Some(stored.clone());
        let out = unsafe { std::slice::from_raw_parts_mut(out, 32) };
        out.copy_from_slice(&token);
        token.zeroize();
        stored.zeroize();
        VaultNativeStatus::Ok
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        VaultNativeStatus::Internal
    });
    release_pending_grants();
    status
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

fn cancel_wallet(token: Option<Arc<Zeroizing<Vec<u8>>>>) -> CancelOutcome {
    #[cfg(test)]
    test_hooks::pause_before_cancel_wallet();
    crate::wallet_api::cancel_wallet_with_retry(token)
}

fn reply_grant_token(token: &[u8]) -> Option<Arc<Zeroizing<Vec<u8>>>> {
    (token.len() == 32 && token.iter().any(|byte| *byte != 0))
        .then(|| Arc::new(Zeroizing::new(token.to_vec())))
}

/// Starts one shared cleanup worker for held wallet tokens. The worker owns
/// the 120 s command-10 retry loop off the caller's thread; a failed start or
/// a worker panic runs `on_failure` instead of blocking or aborting.
pub(crate) fn release_tokens_off_main<F>(
    name: &'static str,
    grants: Vec<Zeroizing<Vec<u8>>>,
    on_failure: F,
) where
    F: Fn() + Send + Sync + 'static,
{
    if grants.is_empty() {
        return;
    }
    let failure = Arc::new(on_failure);
    let panic_failure = Arc::clone(&failure);
    let started = crate::wallet_api::spawn_cleanup_worker(
        name,
        move || {
            for grant in grants {
                let _ = cancel_wallet(Some(Arc::new(grant)));
            }
        },
        move || panic_failure(),
    );
    if started.is_err() {
        failure();
    }
}

fn report_credential_cleanup_uncertain(ticket: u64) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    if let Some(flow) = owner
        .operation
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket)
    {
        flow.release.remember_reason(VAULT_CREDENTIAL_REASON_USER);
        flow.release.fail();
        flow.release.clear_token();
        // Always complete: even an outcome that was already uncertain gains a
        // new revision and effect as the release flag clears.
        flow.complete(VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    } else {
        owner.session_control.report_cleanup_fault();
    }
}

fn release_credential_grants_off_main(ticket: u64, grants: Vec<Zeroizing<Vec<u8>>>) {
    release_tokens_off_main("vault-credential-grants", grants, move || {
        report_credential_cleanup_uncertain(ticket)
    });
}

/// Cancels grants Rust dropped before native could take them. The Viewing
/// owner is held only long enough to take the tokens; a cleanup worker runs
/// wallet command 10 off the caller's thread after that lock is released.
pub(super) fn release_pending_grants() {
    let (ticket, dropped) = {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        let Some(flow) = owner.operation.flow.as_mut() else {
            return;
        };
        (flow.ticket, flow.release.take_grants())
    };
    release_credential_grants_off_main(ticket, dropped);
}

#[cfg(test)]
fn clean_before_commit(cancel: CancelOutcome, commit_sent: bool) -> bool {
    ReleaseTruth::from_cancel(cancel, commit_sent) == ReleaseTruth::Clean
}

fn base_cancel_outcome(reason: u32) -> u32 {
    if reason == VAULT_CREDENTIAL_REASON_EXPIRED {
        VAULT_CREDENTIAL_OUTCOME_EXPIRED
    } else {
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    }
}

fn outcome_for_truth(truth: ReleaseTruth, base: u32) -> u32 {
    match truth {
        ReleaseTruth::Clean => base,
        ReleaseTruth::Changed => VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED,
        ReleaseTruth::Uncertain => VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
    }
}

fn outcome_for_cancel(cancel: CancelOutcome, reason: u32, commit_sent: bool) -> u32 {
    outcome_for_truth(
        ReleaseTruth::from_cancel(cancel, commit_sent),
        base_cancel_outcome(reason),
    )
}

/// Applies a settled truth to an already ended flow.  Completing always bumps
/// the revision and raises the pending effect, even when the outcome is the
/// same; NONE never replaces an existing terminal outcome.
fn set_ended_outcome(flow: &mut CredentialFlow, base: u32, truth: ReleaseTruth) {
    let candidate = outcome_for_truth(truth, base);
    let final_outcome = if candidate == VAULT_CREDENTIAL_OUTCOME_NONE && flow.outcome != 0 {
        flow.outcome
    } else {
        candidate
    };
    flow.complete(final_outcome);
}

fn completed_outcome(settlement_changed: bool, biometric_retired: bool) -> u32 {
    match (settlement_changed, biometric_retired) {
        (true, true) => VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED,
        (true, false) => VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED,
        (false, true) => VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED,
        (false, false) => VAULT_CREDENTIAL_OUTCOME_COMPLETED,
    }
}

fn cancel_flow_inner(ticket: u64, reason: u32, now_ms: u64) -> VaultLifecycleResult {
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    let (token, commit_sent, stored_reason) = {
        let Ok(mut owner) = healthy_lock() else {
            let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            if flow.post_grant_read {
                flow.release.remember_reason(reason);
            }
            let outcome = flow.outcome;
            flow.drop_grant();
            return result_for(flow, outcome, now_ms);
        }
        if flow.release.running() {
            // The running release decides the outcome; a second cancel must
            // not complete the flow early and drop that result.
            flow.release.remember_reason(reason);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        if flow.phase == Phase::Ack
            || flow.phase == Phase::RemoveEnrollment
            || (flow.phase == Phase::Commit && flow.commit_in_flight)
        {
            // A durable commit with ACK or cleanup in flight cannot be undone
            // here. Remember the reason and let the result win.
            flow.release.remember_reason(reason);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        let commit_sent = flow.commit_sent;
        if flow.release.token().is_none() {
            let stored = flow.release.remember_reason(reason);
            let outcome = outcome_for_cancel(CancelOutcome::NoToken, stored, commit_sent);
            flow.drop_grant();
            flow.complete(outcome);
            return result_for(flow, outcome, now_ms);
        }
        let stored = flow.release.remember_reason(reason);
        flow.generation = flow.generation.wrapping_add(1);
        flow.action = VAULT_CREDENTIAL_ACTION_CANCEL;
        flow.release.start(Some(stored));
        flow.bump();
        let token = flow.release.take_token();
        (token, commit_sent, stored)
    };
    let canceled = cancel_wallet(token);
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let Some(flow) = owner.operation.current_mut(ticket) else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_ABSENT);
    };
    let truth = flow.release.complete_cancel(canceled, commit_sent);
    let stored = flow.release.reason().unwrap_or(stored_reason);
    let base = base_cancel_outcome(stored);
    if !flow.active() {
        set_ended_outcome(flow, base, truth);
        flow.drop_grant();
        return result_for(flow, flow.outcome, now_ms);
    }
    let outcome = outcome_for_truth(truth, base);
    flow.complete(outcome);
    result_for(flow, outcome, now_ms)
}

fn finish_storage_with_cleanup(
    ticket: u64,
    now_ms: u64,
    base_outcome: u32,
) -> VaultLifecycleResult {
    let (token, commit_sent) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        flow.generation = flow.generation.wrapping_add(1);
        flow.release.start(None);
        (flow.release.take_token(), flow.commit_sent)
    };
    let cancel = cancel_wallet(token);
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let Some(flow) = owner.operation.current_mut(ticket) else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    };
    let truth = flow.release.complete_cancel(cancel, commit_sent);
    let outcome = outcome_for_truth(truth, base_outcome);
    if !flow.active() {
        set_ended_outcome(flow, base_outcome, truth);
        return result_for(flow, flow.outcome, now_ms);
    }
    flow.complete(outcome);
    result_for(flow, outcome, now_ms)
}

/// Submits the one-use prompt token. No credential bytes cross this call.
/// # Safety
/// `token` must be null or readable for `token_len` bytes during this call.
unsafe fn credential_submit_impl(
    ticket: u64,
    token: *const u8,
    token_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let supplied = match copy_bounded(token, token_len, 32) {
        Ok(value) if value.len() == 32 => value,
        _ => return invalid_input_result(),
    };
    {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let live = owner.private_work.live(ticket);
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        flow.now_ms = now_ms;
        if !flow.active() || flow.phase != Phase::Prompt {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        if flow.release.reason().is_some() {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CANCELLED, now_ms);
        }
        if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        if flow.expired(now_ms) {
            drop(owner);
            return cancel_flow_inner(ticket, VAULT_CREDENTIAL_REASON_EXPIRED, now_ms);
        }
        let valid = flow
            .challenge_token
            .as_ref()
            .is_some_and(|stored| constant_time_equal(stored.as_slice(), supplied.as_slice()));
        if !valid {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        if let Some(previous) = flow.challenge_token.as_mut() {
            previous.zeroize();
        }
        flow.challenge_token = None;
        if flow.delay_until > now_ms {
            flow.delay_ms = flow.delay_until.saturating_sub(now_ms);
            let purpose = flow.prompt_purpose;
            let feedback = flow.feedback;
            flow.set_prompt(purpose, feedback);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        flow.delay_ms = 0;
        flow.delay_until = 0;
        if flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
            && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CURRENT
            && !flow.deadline_started
        {
            // The current credential submission opens the one 120-second
            // change window. A wrong credential returns to Current and clears
            // this candidate again; later phases never renew it.
            flow.deadline_ms = now_ms.saturating_add(FLOW_TIMEOUT_MS);
            flow.deadline_started = true;
        }
        // A first new PIN entry only advances to Confirm. The candidate stays
        // in native's zeroizing buffer; Rust compares both in probe.
        let confirms_pin = flow.method == VAULT_CREDENTIAL_METHOD_PIN
            && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_SET
            && ((flow.kind == VAULT_CREDENTIAL_KIND_SETUP
                && flow.purpose == VAULT_CREDENTIAL_PURPOSE_SET)
                || flow.kind == VAULT_CREDENTIAL_KIND_CHANGE);
        if confirms_pin {
            flow.set_prompt(
                VAULT_CREDENTIAL_PURPOSE_CONFIRM,
                VAULT_CREDENTIAL_FEEDBACK_NONE,
            );
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        // The root is read only after the user submitted the credential. No
        // unwrapped root outlives the prompt or a Lock.
        flow.generation = flow.generation.wrapping_add(1);
        flow.advance(Phase::Root, VAULT_CREDENTIAL_ACTION_ROOT_READ);
        result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
    }
}

fn work_done_root(
    ticket: u64,
    status: u32,
    revision: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let live = owner.private_work.live(ticket);
    let Some(flow) = owner.operation.current_mut(ticket) else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    };
    flow.now_ms = now_ms;
    if flow.revision != revision {
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
    }
    if !flow.active() {
        let outcome = flow.outcome;
        return result_for(flow, outcome, now_ms);
    }
    if flow.phase != Phase::Root {
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
    }
    if flow.release.reason().is_some() {
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CANCELLED, now_ms);
    }
    if !live {
        flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    }
    if flow.expired(now_ms) {
        flow.complete(VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_EXPIRED, now_ms);
    }
    if status != VAULT_CREDENTIAL_WORK_RESULT_OK
        || bytes.len() != vault_store::multi_wallet::ROOT_RECORD_BYTES
        || RootRecord::from_protected_record(bytes).is_err()
    {
        flow.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STORAGE, now_ms);
    }
    flow.root = Some(Arc::new(Zeroizing::new(bytes.to_vec())));
    flow.feedback = VAULT_CREDENTIAL_FEEDBACK_NONE;
    flow.delay_ms = 0;
    flow.delay_until = 0;
    flow.advance(Phase::Probe, VAULT_CREDENTIAL_ACTION_PROBE);
    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
}

/// Borrows the credential and optional setup candidate exactly once. A setup
/// confirmation mismatch is decided before reserve; the matching call reserves,
/// probes, and reports the identity from command 3.
/// # Safety
/// Both pointers must be null or readable for their stated bounded lengths
/// during this call.
unsafe fn credential_probe_impl(
    ticket: u64,
    credential: *const u8,
    credential_len: usize,
    candidate: *const u8,
    candidate_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err()
        || credential_len == 0
        || credential_len > MAX_SECRET_BYTES
        || candidate_len > MAX_SECRET_BYTES
    {
        return invalid_input_result();
    }
    let credential = match copy_bounded(credential, credential_len, MAX_SECRET_BYTES) {
        Ok(value) if !value.is_empty() => value,
        _ => return invalid_input_result(),
    };
    let candidate = match copy_bounded(candidate, candidate_len, MAX_SECRET_BYTES) {
        Ok(value) => value,
        _ => return invalid_input_result(),
    };
    let (root, intent, token_for_probe, generation, clock_boot) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let live = owner.private_work.live(ticket);
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        flow.now_ms = now_ms;
        if !flow.active() || flow.phase != Phase::Probe {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        if flow.release.reason().is_some() {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CANCELLED, now_ms);
        }
        if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        if flow.expired(now_ms) {
            drop(owner);
            return cancel_flow_inner(ticket, VAULT_CREDENTIAL_REASON_EXPIRED, now_ms);
        }
        let Some(root) = flow.root.clone() else {
            drop(owner);
            return finish_storage_with_cleanup(ticket, now_ms, VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let confirm = if flow.kind == VAULT_CREDENTIAL_KIND_CHANGE {
            flow.method == VAULT_CREDENTIAL_METHOD_PIN
                && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CONFIRM
        } else {
            flow.kind == VAULT_CREDENTIAL_KIND_SETUP
                && matches!(
                    flow.prompt_purpose,
                    VAULT_CREDENTIAL_PURPOSE_CONFIRM | VAULT_CREDENTIAL_PURPOSE_SET
                )
        };
        let candidate_invalid = if confirm {
            candidate.is_empty()
        } else {
            !candidate.is_empty()
        };
        if candidate_invalid {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        }
        if confirm && !constant_time_equal(credential.as_slice(), candidate.as_slice()) {
            // A typo at Confirm returns to Set without reserving an attempt.
            flow.root = None;
            flow.delay_ms = 0;
            flow.delay_until = 0;
            flow.feedback = VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH;
            flow.prompt_purpose = VAULT_CREDENTIAL_PURPOSE_SET;
            flow.advance(Phase::Prompt, VAULT_CREDENTIAL_ACTION_PROMPT);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        let kind_field = wallet_kind_field(flow);
        if kind_field.is_empty() {
            flow.complete(VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        }
        flow.generation = flow.generation.wrapping_add(1);
        let generation = flow.generation;
        let change_new = flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
            && flow.prompt_purpose != VAULT_CREDENTIAL_PURPOSE_CURRENT;
        let session = if change_new {
            Zeroizing::new(
                flow.grant
                    .as_ref()
                    .map(|grant| grant.to_vec())
                    .unwrap_or_default(),
            )
        } else {
            Zeroizing::new(flow.session.to_vec())
        };
        (
            root,
            Zeroizing::new(flow.intent.to_vec()),
            (kind_field, session, change_new),
            generation,
            flow.clock_boot,
        )
    };
    let (kind_field, session, change_new) = token_for_probe;
    let reserved = steps::reserve(
        root.as_slice(),
        intent.as_slice(),
        session.as_slice(),
        &kind_field,
        now_ms,
        &clock_boot,
    );
    #[cfg(test)]
    test_hooks::pause_after_reserve();
    let reserved_token = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let Some(flow) = owner.operation.current_mut(ticket) else {
            drop(owner);
            if reserved.code == steps::STEP_OK
                && reserved.token.len() == 32
                && !reserved.token_is_empty()
            {
                let token = Some(Arc::new(Zeroizing::new(reserved.token.to_vec())));
                let _ = cancel_wallet(token);
            }
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        if !flow.active() || flow.generation != generation || flow.phase != Phase::Probe {
            let late = (reserved.code == steps::STEP_OK
                && reserved.token.len() == 32
                && !reserved.token_is_empty())
            .then(|| Arc::new(Zeroizing::new(reserved.token.to_vec())));
            let outcome = flow.outcome;
            let active = flow.active();
            let result = result_for(
                flow,
                if active {
                    VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION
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
                    && reserved.counter.len() == 128 =>
            {
                let token = Arc::new(Zeroizing::new(reserved.token.to_vec()));
                flow.release.set_token(Some(Arc::clone(&token)));
                flow.root = None;
                if change_new {
                    // The new-passcode reservation consumed the continuation.
                    flow.grant = None;
                }
                let generation = flow.generation;
                (token, generation)
            }
            steps::STEP_OK => {
                flow.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STORAGE, now_ms);
            }
            steps::STEP_DELAYED => {
                flow.root = None;
                if flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
                    && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CURRENT
                {
                    flow.deadline_started = false;
                }
                flow.feedback = VAULT_CREDENTIAL_FEEDBACK_MISMATCH;
                flow.delay_ms = reserved.wait.min(3_600_000);
                flow.delay_until = now_ms.saturating_add(flow.delay_ms);
                let purpose = flow.prompt_purpose;
                flow.set_prompt(purpose, VAULT_CREDENTIAL_FEEDBACK_MISMATCH);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
            }
            steps::STEP_PENDING => {
                flow.repeat_action(Phase::Probe, VAULT_CREDENTIAL_ACTION_PROBE, now_ms);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
            }
            steps::STEP_STALE => {
                flow.complete(VAULT_CREDENTIAL_OUTCOME_STALE);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE, now_ms);
            }
            steps::STEP_INVALID => {
                flow.complete(VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
            }
            _ => {
                flow.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STORAGE, now_ms);
            }
        }
    };
    let (reserved_handle, generation) = reserved_token;
    let reply = steps::probe(
        root.as_slice(),
        credential.as_slice(),
        intent.as_slice(),
        reserved_handle.as_slice(),
        now_ms,
        &clock_boot,
    );
    drop(root);
    #[cfg(test)]
    test_hooks::pause_after_probe();
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let Some(flow) = owner.operation.current_mut(ticket) else {
        drop(owner);
        if reply.code == steps::STEP_PENDING && reply.token.len() == 32 {
            let token = Some(Arc::new(Zeroizing::new(reply.token.to_vec())));
            let _ = cancel_wallet(token);
        }
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    };
    if !flow.active() {
        let outcome = flow.outcome;
        let cleanup = (reply.code == steps::STEP_PENDING && reply.token.len() == 32)
            .then(|| Arc::new(Zeroizing::new(reply.token.to_vec())));
        let result = result_for(flow, outcome, now_ms);
        drop(owner);
        if cleanup.is_some() {
            let _ = cancel_wallet(cleanup);
        }
        return result;
    }
    if flow.generation != generation {
        let cleanup = (reply.code == steps::STEP_PENDING && reply.token.len() == 32)
            .then(|| Arc::new(Zeroizing::new(reply.token.to_vec())));
        let result = result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        drop(owner);
        if cleanup.is_some() {
            let _ = cancel_wallet(cleanup);
        }
        return result;
    }
    if reply.code == steps::STEP_PENDING {
        if reply.token.len() != 32
            || reply.token_is_empty()
            || reply.counter.len() != 128
            || reply.document.len() != 1652
            || !matches!(reply.extra.len(), 0 | 17)
        {
            // A malformed probe must not replace the reservation. A distinct
            // returned handle is also ours to release, outside the owner lock.
            if !flow.release.start(None) {
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
            }
            flow.generation = flow.generation.wrapping_add(1);
            let reserved = flow.release.take_token();
            let extra =
                reply_grant_token(&reply.token).filter(|token| reserved.as_ref() != Some(token));
            drop(owner);
            let cancel = cancel_wallet(reserved);
            let extra_failed = extra.is_some()
                && !matches!(
                    ReleaseTruth::from_cancel(cancel_wallet(extra), false),
                    ReleaseTruth::Clean
                );
            let Ok(mut owner) = healthy_lock() else {
                return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            };
            let Some(flow) = owner.operation.current_mut(ticket) else {
                return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
            };
            let truth = if extra_failed {
                flow.release.fail()
            } else {
                flow.release.complete_cancel(cancel, false)
            };
            set_ended_outcome(flow, VAULT_CREDENTIAL_OUTCOME_STORAGE, truth);
            return result_for(flow, flow.outcome, now_ms);
        }
        let identity = if reply.extra.len() == 17 {
            let mut value = [0u8; 17];
            value.copy_from_slice(&reply.extra);
            Some(value)
        } else {
            None
        };
        let identity_mismatch =
            flow.kind_needs_identity() && flow.identity_or_expected_mismatch(identity);
        if identity_mismatch {
            let cleanup = Some(Arc::new(Zeroizing::new(reply.token.to_vec())));
            flow.release.set_token(cleanup.clone());
            let outcome = if flow.admission_identity.is_some() {
                VAULT_CREDENTIAL_OUTCOME_DENIED
            } else {
                VAULT_CREDENTIAL_OUTCOME_STORAGE
            };
            flow.complete(outcome);
            let result = result_for(flow, outcome, now_ms);
            drop(owner);
            if cleanup.is_some() {
                let _ = cancel_wallet(cleanup);
            }
            return result;
        }
        flow.release
            .set_token(Some(Arc::new(Zeroizing::new(reply.token.to_vec()))));
        flow.identity = identity;
        if flow.identity.is_some() && kind_needs_policy(flow.kind) {
            flow.advance(Phase::Policy, VAULT_CREDENTIAL_ACTION_POLICY_READ);
        } else {
            // A failed credential probe has no identity. Let commit and ACK
            // report the mismatch and remaining wait so the user can retry;
            // policy and biometrics require a matched identity first.
            flow.advance(Phase::Commit, VAULT_CREDENTIAL_ACTION_STEP);
        }
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    }
    let outcome = match reply.code {
        steps::STEP_STALE => VAULT_CREDENTIAL_OUTCOME_STALE,
        steps::STEP_INVALID => VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST,
        _ => VAULT_CREDENTIAL_OUTCOME_STORAGE,
    };
    drop(owner);
    finish_storage_with_cleanup(ticket, now_ms, outcome)
}

/// Runs the native work result. The bytes are bounded before any copy and are
/// zeroized on every return; a root record is kept only in a zeroizing buffer
/// for this flow and cleared when the flow settles or cancels.
/// # Safety
/// `bytes` must be readable and unchanged for `len` bytes during this call.
/// Reports the result of the current worker step.
/// # Safety
/// `bytes` must be null or readable for `len` bytes during this call.
unsafe fn credential_work_done_impl(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() || !valid_work_result(status) {
        return invalid_input_result();
    }
    let bytes = match copy_bounded(
        bytes,
        len,
        crate::storage::wallet_files::ROOT_RECORD_BYTES.max(128),
    ) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    let root_phase = healthy_lock().ok().is_some_and(|owner| {
        owner
            .operation
            .current(ticket)
            .is_some_and(|flow| flow.revision == revision && flow.phase == Phase::Root)
    });
    if root_phase {
        return work_done_root(ticket, status, revision, bytes.as_slice(), now_ms);
    }
    let mut cleanup_requested = false;
    let mut cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
    let mut lock_after_cleanup = false;
    let result = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let live = owner.private_work.live(ticket);
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        flow.now_ms = now_ms;
        if flow.revision != revision {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if flow.release.reason().is_some() && flow.phase != Phase::RemoveEnrollment {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CANCELLED, now_ms);
        }
        if !live && flow.phase != Phase::RemoveEnrollment {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        match flow.phase {
            Phase::Policy => {
                if work != VAULT_CREDENTIAL_WORK_POLICY_READ {
                    return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
                }
                if status != VAULT_CREDENTIAL_WORK_RESULT_OK {
                    cleanup_requested = true;
                    cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                } else if let Some(policy) = PolicyState::decode(bytes.as_slice()) {
                    if flow.expired(now_ms) {
                        cleanup_requested = true;
                        cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_EXPIRED;
                        result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                    } else if flow
                        .expected_policy
                        .is_some_and(|expected| expected != policy.signing_policy)
                    {
                        cleanup_requested = true;
                        cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_DENIED;
                        result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                    } else {
                        flow.policy = Some(policy);
                        flow.biometric_required =
                            requires_biometric(flow.biometric_purpose, policy);
                        if flow.biometric_required {
                            if flow.identity.is_none() {
                                cleanup_requested = true;
                                cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
                                result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                            } else {
                                flow.advance(Phase::Biometric, VAULT_CREDENTIAL_ACTION_BIOMETRIC);
                                result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                            }
                        } else {
                            flow.after_pin_proof();
                            result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                        }
                    }
                } else {
                    cleanup_requested = true;
                    cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                }
            }
            Phase::RemoveEnrollment => {
                if work != VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE {
                    return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
                }
                if status == VAULT_CREDENTIAL_WORK_RESULT_OK {
                    flow.advance(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP);
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                } else {
                    let outcome = VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN;
                    flow.complete(outcome);
                    lock_after_cleanup = true;
                    result_for(flow, outcome, now_ms)
                }
            }
            Phase::RetireBiometric => {
                if work != VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE {
                    return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
                }
                if status != VAULT_CREDENTIAL_WORK_RESULT_OK {
                    drop(owner);
                    let result = finish_storage_with_cleanup(
                        ticket,
                        now_ms,
                        VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
                    );
                    let _ = lock_wallet();
                    return result;
                }
                if flow.retire_continue {
                    flow.biometric_retired = true;
                    if flow.expired(now_ms) {
                        cleanup_requested = true;
                        cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_EXPIRED;
                        result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                    } else {
                        flow.after_pin_proof();
                        result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                    }
                } else {
                    cleanup_requested = true;
                    cleanup_outcome = flow
                        .prepared_outcome
                        .unwrap_or(VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED);
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                }
            }
            _ => result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms),
        }
    };
    if cleanup_requested {
        // The caller's drive of the wallet entry happens without the Viewing
        // lock, so a cleanup that needs selection cannot deadlock.
        let (token, commit_sent) = {
            let Ok(mut owner) = healthy_lock() else {
                return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            };
            let Some(flow) = owner.operation.current_mut(ticket) else {
                return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
            };
            if !flow.active() {
                let outcome = flow.outcome;
                return result_for(flow, outcome, now_ms);
            }
            flow.generation = flow.generation.wrapping_add(1);
            flow.release.start(None);
            (flow.release.take_token(), flow.commit_sent)
        };
        let canceled = cancel_wallet(token);
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        let truth = flow.release.complete_cancel(canceled, commit_sent);
        let outcome = outcome_for_truth(truth, cleanup_outcome);
        if !flow.active() {
            set_ended_outcome(flow, cleanup_outcome, truth);
            return result_for(flow, flow.outcome, now_ms);
        }
        flow.release
            .remember_reason(if outcome == VAULT_CREDENTIAL_OUTCOME_EXPIRED {
                VAULT_CREDENTIAL_REASON_EXPIRED
            } else {
                VAULT_CREDENTIAL_REASON_USER
            });
        flow.complete(outcome);
        result_for(flow, outcome, now_ms)
    } else {
        if lock_after_cleanup {
            let _ = lock_wallet();
        }
        result
    }
}

/// Returns the bounded bytes the current work action needs from native. The
/// reservation counter/readback is private storage material, not a secret;
/// it is returned only to the exact live flow. Free the buffer with
/// `vault_mobile_free`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_work(ticket: u64) -> VaultCredentialWork {
    let empty = || VaultCredentialWork {
        status: VaultNativeStatus::InvalidHandle,
        work: VAULT_CREDENTIAL_WORK_NONE,
        revision: 0,
        reserved: 0,
        bytes: VaultMobileBuffer::empty(),
    };
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Ok(owner) = healthy_lock() else {
            let mut value = empty();
            value.status = VaultNativeStatus::Internal;
            return value;
        };
        let live = owner.private_work.live(ticket);
        let Some(flow) = owner.operation.current(ticket) else {
            return empty();
        };
        if !flow.active() || (!live && flow.phase != Phase::RemoveEnrollment) {
            return empty();
        }
        let (work, bytes) = match flow.phase {
            Phase::Root => (VAULT_CREDENTIAL_WORK_ROOT_READ, Vec::new()),
            Phase::Policy => (
                VAULT_CREDENTIAL_WORK_POLICY_READ,
                flow.identity.map_or_else(Vec::new, |value| value.to_vec()),
            ),
            Phase::RetireBiometric => (VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE, Vec::new()),
            Phase::RemoveEnrollment => (
                VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE,
                flow.identity.map_or_else(Vec::new, |value| value.to_vec()),
            ),
            _ => (VAULT_CREDENTIAL_WORK_NONE, Vec::new()),
        };
        VaultCredentialWork {
            status: VaultNativeStatus::Ok,
            work,
            revision: flow.revision,
            reserved: 0,
            bytes: into_buffer(bytes),
        }
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        let mut value = empty();
        value.status = VaultNativeStatus::Internal;
        value
    })
}

/// Reports a prompt closed without a submission. `reason` is one of the
/// `VAULT_CREDENTIAL_PROMPT_DONE_*` codes. Confirm Back rewinds only setup's
/// Set/Confirm child and keeps its original parent authority and deadline.
fn credential_prompt_done_impl(ticket: u64, reason: u32, now_ms: u64) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err()
        || !matches!(
            reason,
            VAULT_CREDENTIAL_PROMPT_DONE_BACK | VAULT_CREDENTIAL_PROMPT_DONE_CANCEL
        )
    {
        return invalid_input_result();
    }
    let mut expire_now = false;
    let mut cancel_reason = VAULT_CREDENTIAL_REASON_USER;
    {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let live = owner.private_work.live(ticket);
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if flow.release.reason().is_some() {
            cancel_reason = flow
                .release
                .reason()
                .unwrap_or(VAULT_CREDENTIAL_REASON_USER);
            if flow.expired(now_ms) {
                expire_now = true;
            }
        } else if flow.phase != Phase::Prompt {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        } else if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        } else if flow.expired(now_ms) {
            expire_now = true;
            cancel_reason = VAULT_CREDENTIAL_REASON_EXPIRED;
        } else if reason == VAULT_CREDENTIAL_PROMPT_DONE_BACK
            && (flow.kind == VAULT_CREDENTIAL_KIND_SETUP
                || (flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
                    && flow.grant.as_ref().is_some_and(|grant| {
                        grant.len() == 32 && grant.iter().any(|byte| *byte != 0)
                    })))
            && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CONFIRM
        {
            flow.feedback = VAULT_CREDENTIAL_FEEDBACK_NONE;
            flow.delay_ms = 0;
            flow.delay_until = 0;
            if let Some(previous) = flow.challenge_token.as_mut() {
                previous.zeroize();
            }
            flow.challenge_token = None;
            flow.set_prompt(VAULT_CREDENTIAL_PURPOSE_SET, VAULT_CREDENTIAL_FEEDBACK_NONE);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        } else {
            if let Some(previous) = flow.challenge_token.as_mut() {
                previous.zeroize();
            }
            flow.challenge_token = None;
            flow.release.remember_reason(VAULT_CREDENTIAL_REASON_USER);
        }
    }
    if expire_now {
        cancel_flow_inner(ticket, VAULT_CREDENTIAL_REASON_EXPIRED, now_ms)
    } else {
        cancel_flow_inner(ticket, cancel_reason, now_ms)
    }
}

fn biometric_done_inner(
    ticket: u64,
    revision: u32,
    outcome: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    if !matches!(
        outcome,
        VAULT_CREDENTIAL_BIOMETRIC_SUCCESS
            | VAULT_CREDENTIAL_BIOMETRIC_CANCELLED
            | VAULT_CREDENTIAL_BIOMETRIC_UNAVAILABLE
            | VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT
            | VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED
            | VAULT_CREDENTIAL_BIOMETRIC_STORAGE
            | VAULT_CREDENTIAL_BIOMETRIC_NOT_CONFIGURED
    ) {
        return invalid_input_result();
    }
    let mut cleanup_needed = false;
    let mut cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
    let mut retry_unlock = false;
    let result = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let live = owner.private_work.live(ticket);
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        if flow.revision != revision {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        flow.now_ms = now_ms;
        if !flow.active() || flow.phase != Phase::Biometric {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        if flow.release.reason().is_some() {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CANCELLED, now_ms);
        }
        if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        if flow.expired(now_ms) {
            drop(owner);
            return cancel_flow_inner(ticket, VAULT_CREDENTIAL_REASON_EXPIRED, now_ms);
        }
        match outcome {
            VAULT_CREDENTIAL_BIOMETRIC_SUCCESS => {
                flow.after_pin_proof();
                result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
            }
            VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED => {
                // Only a proven enrollment change retires the factor. The
                // native work deletes the binding/record before an outcome is
                // published; unknown/unreadable policy never reaches here.
                let continue_with_credential = matches!(
                    flow.biometric_purpose,
                    VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK
                        | VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE
                        | VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE
                );
                flow.retire_continue = continue_with_credential;
                flow.prepared_outcome = Some(if continue_with_credential {
                    VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED
                } else {
                    VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED
                });
                flow.advance(
                    Phase::RetireBiometric,
                    VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC,
                );
                result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
            }
            VAULT_CREDENTIAL_BIOMETRIC_CANCELLED
            | VAULT_CREDENTIAL_BIOMETRIC_UNAVAILABLE
            | VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT => {
                if flow.biometric_purpose == VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK
                    && flow.kind != VAULT_CREDENTIAL_KIND_CHANGE
                {
                    retry_unlock = true;
                    let feedback = match outcome {
                        VAULT_CREDENTIAL_BIOMETRIC_CANCELLED => {
                            VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED
                        }
                        VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT => {
                            VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT
                        }
                        _ => VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE,
                    };
                    flow.feedback = feedback;
                    flow.delay_ms = 0;
                    flow.delay_until = 0;
                    flow.prompt_purpose = VAULT_CREDENTIAL_PURPOSE_UNLOCK;
                    cleanup_needed = true;
                    cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_NONE;
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                } else {
                    let outcome = if outcome == VAULT_CREDENTIAL_BIOMETRIC_CANCELLED {
                        VAULT_CREDENTIAL_OUTCOME_CANCELLED
                    } else {
                        VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE
                    };
                    cleanup_needed = true;
                    cleanup_outcome = outcome;
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                }
            }
            _ => {
                cleanup_needed = true;
                cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
                result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
            }
        }
    };
    if cleanup_needed {
        let (token, commit_sent) = {
            let Ok(mut owner) = healthy_lock() else {
                return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            };
            let Some(flow) = owner.operation.current_mut(ticket) else {
                return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
            };
            if !flow.active() {
                let outcome = flow.outcome;
                return result_for(flow, outcome, now_ms);
            }
            flow.generation = flow.generation.wrapping_add(1);
            flow.release.start(None);
            (flow.release.take_token(), flow.commit_sent)
        };
        let canceled = cancel_wallet(token);
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        let truth = flow.release.complete_cancel(canceled, commit_sent);
        let outcome = match cleanup_outcome {
            VAULT_CREDENTIAL_OUTCOME_NONE => {
                if truth == ReleaseTruth::Clean {
                    VAULT_CREDENTIAL_OUTCOME_NONE
                } else {
                    outcome_for_truth(truth, VAULT_CREDENTIAL_OUTCOME_NONE)
                }
            }
            base => outcome_for_truth(truth, base),
        };
        if !flow.active() {
            set_ended_outcome(flow, cleanup_outcome, truth);
            return result_for(flow, flow.outcome, now_ms);
        }
        flow.release.clear_token();
        flow.identity = None;
        if !retry_unlock {
            flow.root = None;
        }
        if retry_unlock && outcome == VAULT_CREDENTIAL_OUTCOME_NONE {
            if let Some(reason) = flow.release.reason() {
                // A Back/Lock/background cancel that arrived while the clean
                // unlock release ran ends the flow instead of re-prompting.
                let outcome = outcome_for_truth(truth, base_cancel_outcome(reason));
                flow.complete(outcome);
                return result_for(flow, outcome, now_ms);
            }
            let purpose = VAULT_CREDENTIAL_PURPOSE_UNLOCK;
            let feedback = flow.feedback;
            flow.prompt_purpose = purpose;
            flow.feedback = feedback;
            flow.delay_ms = 0;
            flow.delay_until = 0;
            flow.advance(Phase::Prompt, VAULT_CREDENTIAL_ACTION_PROMPT);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        flow.complete(outcome);
        return result_for(flow, outcome, now_ms);
    }
    result
}

fn credential_biometric_done_impl(
    ticket: u64,
    revision: u32,
    outcome: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    biometric_done_inner(ticket, revision, outcome, now_ms)
}

fn lock_wallet() -> bool {
    let started = std::time::Instant::now();
    let mut delay_ms = 10u64;
    loop {
        let reply = steps::lock();
        if reply.code == steps::STEP_OK {
            return true;
        }
        if reply.code != steps::STEP_PENDING || started.elapsed() >= crate::SESSION_TIMEOUT {
            return false;
        }
        std::thread::sleep(std::time::Duration::from_millis(delay_ms));
        delay_ms = (delay_ms * 2).min(100);
    }
}

fn finish_ack_timeout(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if flow.phase != Phase::Ack {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        }
        flow.generation = flow.generation.wrapping_add(1);
        flow.release.clear_token();
    }
    let _ = lock_wallet();
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let Some(flow) = owner.operation.current_mut(ticket) else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    };
    if !flow.active() {
        let outcome = flow.outcome;
        return result_for(flow, outcome, now_ms);
    }
    let outcome = if flow.settlement_changed {
        completed_outcome(flow.settlement_changed, flow.biometric_retired)
    } else if flow.kind == VAULT_CREDENTIAL_KIND_CHANGE {
        flow.drop_grant();
        VAULT_CREDENTIAL_OUTCOME_EXPIRED
    } else {
        VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
    };
    flow.release
        .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
    flow.complete(outcome);
    result_for(flow, outcome, now_ms)
}

fn credential_commit_impl(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let (token, generation) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let live = owner.private_work.live(ticket);
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        if flow.phase != Phase::Commit {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        }
        if flow.expired(now_ms) || flow.release.reason().is_some() {
            let reason = flow
                .release
                .reason()
                .unwrap_or(VAULT_CREDENTIAL_REASON_EXPIRED);
            drop(owner);
            return cancel_flow_inner(ticket, reason, now_ms);
        }
        let Some(token) = flow.release.token_cloned() else {
            flow.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STORAGE, now_ms);
        };
        flow.commit_sent = true;
        flow.commit_in_flight = true;
        flow.generation = flow.generation.wrapping_add(1);
        let generation = flow.generation;
        (token, generation)
    };
    let reply = steps::commit(token.as_slice());
    #[cfg(test)]
    test_hooks::pause_after_commit();
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let Some(flow) = owner.operation.current_mut(ticket) else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    };
    if !flow.active() {
        let outcome = flow.outcome;
        return result_for(flow, outcome, now_ms);
    }
    flow.commit_in_flight = false;
    if flow.phase != Phase::Commit || flow.generation != generation {
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    }
    let settlement = if reply.extra.len() == 1 {
        reply.extra.first().copied()
    } else {
        None
    };
    // The explicit settlement byte wins over the outcome code. A delete that
    // reached the document must still be ACKed and reported as completed.
    if settlement == Some(1) {
        flow.settlement_changed = true;
        if flow.kind == VAULT_CREDENTIAL_KIND_DELETE && flow.identity.is_some() {
            flow.advance(
                Phase::RemoveEnrollment,
                VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT,
            );
        } else {
            flow.advance(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP);
        }
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    }
    if settlement == Some(0) {
        match reply.code {
            steps::STEP_OK => {
                flow.settlement_changed = false;
                flow.advance(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
            }
            steps::STEP_STORAGE | steps::STEP_PENDING => {
                // Retryable unchanged result: keep the staged owner and let
                // native repeat the action.
                if flow.release.reason().is_some() {
                    if flow.action != VAULT_CREDENTIAL_ACTION_CANCEL {
                        flow.action = VAULT_CREDENTIAL_ACTION_CANCEL;
                        flow.bump();
                    }
                    return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
                }
                flow.repeat_action(Phase::Commit, VAULT_CREDENTIAL_ACTION_STEP, now_ms);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
            }
            steps::STEP_STALE => {
                let outcome = match flow.release.reason() {
                    Some(VAULT_CREDENTIAL_REASON_EXPIRED) => VAULT_CREDENTIAL_OUTCOME_EXPIRED,
                    Some(_) => VAULT_CREDENTIAL_OUTCOME_CANCELLED,
                    None => VAULT_CREDENTIAL_OUTCOME_STALE,
                };
                flow.complete(outcome);
                return result_for(flow, outcome, now_ms);
            }
            _ => {}
        }
    } else if settlement == Some(2) {
        let outcome = VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN;
        flow.complete(outcome);
        return result_for(flow, outcome, now_ms);
    } else if reply.code == steps::STEP_PENDING {
        if flow.release.reason().is_some() {
            if flow.action != VAULT_CREDENTIAL_ACTION_CANCEL {
                flow.action = VAULT_CREDENTIAL_ACTION_CANCEL;
                flow.bump();
            }
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        flow.repeat_action(Phase::Commit, VAULT_CREDENTIAL_ACTION_STEP, now_ms);
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    }
    let outcome = match (reply.code, settlement) {
        (_, Some(2)) => VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
        (steps::STEP_STALE, _) => VAULT_CREDENTIAL_OUTCOME_STALE,
        (steps::STEP_INVALID, _) => VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST,
        _ => VAULT_CREDENTIAL_OUTCOME_STORAGE,
    };
    flow.complete(outcome);
    result_for(flow, outcome, now_ms)
}

fn credential_acknowledge_impl(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let (token, generation, timed_out) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if flow.phase != Phase::Ack {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        }
        let timed_out = flow.expired(now_ms) || flow.ack_timeout_dispatched;
        let Some(token) = flow.release.token_cloned() else {
            flow.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STORAGE, now_ms);
        };
        flow.generation = flow.generation.wrapping_add(1);
        let generation = flow.generation;
        (token, generation, timed_out)
    };
    let reply = steps::acknowledge(token.as_slice());
    #[cfg(test)]
    test_hooks::pause_after_ack();
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let Some(flow) = owner.operation.current_mut(ticket) else {
        let outcome = refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        drop(owner);
        if let Some(token) = reply_grant_token(reply.token.as_slice()) {
            let _ = cancel_wallet(Some(token));
        }
        return outcome;
    };
    if !flow.active() {
        let outcome = flow.outcome;
        let result = result_for(flow, outcome, now_ms);
        drop(owner);
        if let Some(token) = reply_grant_token(reply.token.as_slice()) {
            let _ = cancel_wallet(Some(token));
        }
        return result;
    }
    if flow.phase != Phase::Ack || flow.generation != generation {
        let result = result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        drop(owner);
        if let Some(token) = reply_grant_token(reply.token.as_slice()) {
            let _ = cancel_wallet(Some(token));
        }
        return result;
    }
    if timed_out && reply.code != steps::STEP_OK {
        drop(owner);
        return finish_ack_timeout(ticket, now_ms);
    }
    if reply.code != steps::STEP_OK
        && flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
        && flow.release.reason().is_some()
    {
        // A late worker answer after Lock, cancel or background cannot restart
        // the change or keep a continuation; a settled durable change still wins.
        let reason = flow
            .release
            .reason()
            .unwrap_or(VAULT_CREDENTIAL_REASON_USER);
        let outcome = if flow.settlement_changed {
            completed_outcome(flow.settlement_changed, flow.biometric_retired)
        } else {
            base_cancel_outcome(reason)
        };
        flow.release.clear_token();
        flow.drop_grant();
        flow.note_dropped_grant(reply.token.as_slice());
        flow.complete(outcome);
        let ticket = flow.ticket;
        let result = result_for(flow, outcome, now_ms);
        let dropped = flow.release.take_grants();
        drop(owner);
        release_credential_grants_off_main(ticket, dropped);
        return result;
    }
    match reply.code {
        steps::STEP_OK => {
            if flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
                && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CURRENT
            {
                if flow.release.reason().is_none()
                    && !timed_out
                    && reply.token.len() == 32
                    && !reply.token_is_empty()
                {
                    flow.grant = Some(Zeroizing::new(reply.token.to_vec()));
                    flow.release.clear_token();
                    flow.identity = None;
                    flow.policy = None;
                    flow.biometric_required = false;
                    flow.retire_continue = false;
                    flow.prepared_outcome = None;
                    flow.settlement_changed = false;
                    flow.commit_sent = false;
                    flow.commit_in_flight = false;
                    flow.delay_ms = 0;
                    flow.delay_until = 0;
                    flow.feedback = VAULT_CREDENTIAL_FEEDBACK_NONE;
                    flow.challenge_token = None;
                    flow.ack_timeout_dispatched = false;
                    flow.prompt_purpose = VAULT_CREDENTIAL_PURPOSE_SET;
                    flow.advance(Phase::Prompt, VAULT_CREDENTIAL_ACTION_PROMPT);
                    let ticket = flow.ticket;
                    let result = result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
                    let dropped = flow.release.take_grants();
                    drop(owner);
                    release_credential_grants_off_main(ticket, dropped);
                    return result;
                }
                // The old-proof answer arrived after ending/expiry or without
                // a valid continuation. Release any issued continuation and
                // never show the new Set prompt.
                let outcome = if flow.release.reason().is_some() || timed_out {
                    let reason = flow
                        .release
                        .reason()
                        .unwrap_or(VAULT_CREDENTIAL_REASON_EXPIRED);
                    base_cancel_outcome(reason)
                } else {
                    VAULT_CREDENTIAL_OUTCOME_STORAGE
                };
                flow.release.clear_token();
                flow.drop_grant();
                flow.note_dropped_grant(reply.token.as_slice());
                flow.complete(outcome);
                let ticket = flow.ticket;
                let result = result_for(flow, outcome, now_ms);
                let dropped = flow.release.take_grants();
                drop(owner);
                release_credential_grants_off_main(ticket, dropped);
                return result;
            }
            if flow.kind == VAULT_CREDENTIAL_KIND_CHANGE {
                // Only a durable settled change is a successful change result;
                // a change never publishes a grant.
                let outcome = if flow.settlement_changed {
                    completed_outcome(true, flow.biometric_retired)
                } else {
                    VAULT_CREDENTIAL_OUTCOME_STORAGE
                };
                flow.release.clear_token();
                flow.drop_grant();
                flow.note_dropped_grant(reply.token.as_slice());
                flow.complete(outcome);
                let ticket = flow.ticket;
                let result = result_for(flow, outcome, now_ms);
                let dropped = flow.release.take_grants();
                drop(owner);
                release_credential_grants_off_main(ticket, dropped);
                return result;
            }
            let outcome = completed_outcome(flow.settlement_changed, flow.biometric_retired);
            if !flow.verification_only
                && reply.token.len() == 32
                && !reply.token_is_empty()
                && flow.release.reason().is_none()
            {
                flow.grant = Some(Zeroizing::new(reply.token.to_vec()));
            } else {
                flow.drop_grant();
                flow.note_dropped_grant(reply.token.as_slice());
            }
            flow.complete(outcome);
            let ticket = flow.ticket;
            let dropped = flow.release.take_grants();
            let result = result_for(flow, outcome, now_ms);
            drop(owner);
            release_credential_grants_off_main(ticket, dropped);
            result
        }
        steps::STEP_PENDING if timed_out => {
            drop(owner);
            finish_ack_timeout(ticket, now_ms)
        }
        steps::STEP_PENDING => {
            flow.repeat_action(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP, now_ms);
            result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
        }
        steps::STEP_MISMATCH | steps::STEP_DUPLICATE | steps::STEP_DELAYED => {
            let change_new = flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
                && flow.prompt_purpose != VAULT_CREDENTIAL_PURPOSE_CURRENT;
            if change_new && flow.settlement_changed {
                let outcome = completed_outcome(true, flow.biometric_retired);
                flow.release.clear_token();
                flow.drop_grant();
                flow.note_dropped_grant(reply.token.as_slice());
                flow.complete(outcome);
                let ticket = flow.ticket;
                let result = result_for(flow, outcome, now_ms);
                let dropped = flow.release.take_grants();
                drop(owner);
                release_credential_grants_off_main(ticket, dropped);
                return result;
            }
            if change_new
                && matches!(reply.code, steps::STEP_DUPLICATE | steps::STEP_DELAYED)
                && reply.token.len() == 32
                && !reply.token_is_empty()
            {
                // A duplicate new credential keeps its admitted continuation
                // and returns to the new Set prompt inside the original window.
                let feedback = if reply.code == steps::STEP_DUPLICATE {
                    VAULT_CREDENTIAL_FEEDBACK_DUPLICATE
                } else {
                    VAULT_CREDENTIAL_FEEDBACK_DELAYED
                };
                flow.release.clear_token();
                flow.drop_grant();
                flow.grant = Some(Zeroizing::new(reply.token.to_vec()));
                flow.identity = None;
                flow.policy = None;
                flow.biometric_required = false;
                flow.retire_continue = false;
                flow.prepared_outcome = None;
                flow.settlement_changed = false;
                flow.commit_sent = false;
                flow.commit_in_flight = false;
                flow.challenge_token = None;
                flow.ack_timeout_dispatched = false;
                let delay = reply.wait.min(3_600_000);
                flow.delay_ms = delay;
                flow.delay_until = now_ms.saturating_add(delay);
                flow.feedback = feedback;
                flow.prompt_purpose = VAULT_CREDENTIAL_PURPOSE_SET;
                let purpose = flow.prompt_purpose;
                flow.set_prompt(purpose, feedback);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
            }
            if change_new {
                // A new-passcode failure without a fresh continuation cannot
                // return to the old passcode prompt or continue inside the window.
                flow.release.clear_token();
                flow.drop_grant();
                flow.note_dropped_grant(reply.token.as_slice());
                flow.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
                let ticket = flow.ticket;
                let outcome = flow.outcome;
                let result = result_for(flow, outcome, now_ms);
                let dropped = flow.release.take_grants();
                drop(owner);
                release_credential_grants_off_main(ticket, dropped);
                return result;
            }
            let old_change_current = flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
                && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CURRENT;
            let feedback = if reply.code == steps::STEP_DUPLICATE {
                VAULT_CREDENTIAL_FEEDBACK_DUPLICATE
            } else {
                VAULT_CREDENTIAL_FEEDBACK_MISMATCH
            };
            flow.release.clear_token();
            flow.drop_grant();
            flow.note_dropped_grant(reply.token.as_slice());
            flow.identity = None;
            flow.policy = None;
            flow.biometric_required = false;
            flow.retire_continue = false;
            flow.prepared_outcome = None;
            flow.settlement_changed = false;
            flow.commit_sent = false;
            flow.commit_in_flight = false;
            flow.ack_timeout_dispatched = false;
            flow.challenge_token = None;
            if old_change_current {
                // A wrong current credential returns to Current with a fresh
                // candidate window on the next submission.
                flow.deadline_started = false;
            }
            let delay = reply.wait.min(3_600_000);
            flow.delay_ms = delay;
            flow.delay_until = now_ms.saturating_add(delay);
            flow.feedback = feedback;
            flow.prompt_purpose = initial_prompt_purpose(flow.kind, flow.purpose)
                .unwrap_or(VAULT_CREDENTIAL_PURPOSE_UNLOCK);
            let purpose = flow.prompt_purpose;
            flow.set_prompt(purpose, feedback);
            result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
        }
        steps::STEP_STALE => {
            let outcome = if flow.settlement_changed {
                completed_outcome(flow.settlement_changed, flow.biometric_retired)
            } else {
                flow.drop_grant();
                VAULT_CREDENTIAL_OUTCOME_STORAGE
            };
            flow.note_dropped_grant(reply.token.as_slice());
            flow.complete(outcome);
            result_for(flow, outcome, now_ms)
        }
        _ => {
            let outcome = if flow.settlement_changed {
                completed_outcome(flow.settlement_changed, flow.biometric_retired)
            } else if reply.extra.first().copied() == Some(2) {
                flow.drop_grant();
                VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
            } else {
                flow.drop_grant();
                VAULT_CREDENTIAL_OUTCOME_STORAGE
            };
            flow.note_dropped_grant(reply.token.as_slice());
            flow.complete(outcome);
            result_for(flow, outcome, now_ms)
        }
    }
}

/// Takes the completed operation's one-use grant/continuation exactly once.
/// The grant is never stored in a snapshot and is zeroized here on every exit.
/// # Safety
/// `out` must be writable for 32 bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_take_grant(
    ticket: u64,
    out: *mut u8,
    now_ms: u64,
) -> VaultNativeStatus {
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
        let (ticket, status, dropped) = {
            let live = owner.private_work.live(ticket);
            let Some(flow) = owner.operation.current_mut(ticket) else {
                return VaultNativeStatus::InvalidHandle;
            };
            let flow_ticket = flow.ticket;
            if flow.active() {
                return VaultNativeStatus::Pending;
            }
            let refused = flow.verification_only
                || flow.release.reason().is_some()
                || flow.expired(now_ms)
                || !live
                || !matches!(
                    flow.outcome,
                    VAULT_CREDENTIAL_OUTCOME_COMPLETED
                        | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
                        | VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED
                        | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED
                );
            if refused {
                flow.drop_grant();
                (
                    flow_ticket,
                    VaultNativeStatus::InvalidHandle,
                    flow.release.take_grants(),
                )
            } else if let Some(grant) = flow.grant.take() {
                if grant.len() != 32 || grant.iter().all(|byte| *byte == 0) {
                    (
                        flow_ticket,
                        VaultNativeStatus::InvalidHandle,
                        flow.release.take_grants(),
                    )
                } else {
                    // SAFETY: the caller promised 32 writable bytes; the grant copy is moved
                    // directly into the caller's buffer and zeroized when dropped.
                    let out = unsafe { std::slice::from_raw_parts_mut(out, 32) };
                    out.copy_from_slice(grant.as_slice());
                    (
                        flow_ticket,
                        VaultNativeStatus::Ok,
                        flow.release.take_grants(),
                    )
                }
            } else {
                (
                    flow_ticket,
                    VaultNativeStatus::InvalidHandle,
                    flow.release.take_grants(),
                )
            }
        };
        drop(owner);
        release_credential_grants_off_main(ticket, dropped);
        status
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        VaultNativeStatus::Internal
    })
}

/// Result of reconciling the setup parent's exact credential child under the
/// caller's Viewing lock. Any grant that is refused stays queued for
/// `release_pending_grants` after the caller drops that lock.
pub(super) enum SetupChildTaken {
    Active,
    Foreign,
    Completed { grant: Zeroizing<Vec<u8>> },
    CompletedWithoutGrant { expired: bool },
    Terminal { outcome: u32 },
}

/// Takes a completed setup child's grant exactly once under the caller's
/// Viewing lock. A refused grant is queued in the child flow and released by
/// `release_pending_grants` after the lock is dropped; no wallet command runs
/// here.
pub(super) fn take_setup_child(
    owner: &mut ViewingOwner,
    parent: u64,
    child: u64,
    now_ms: u64,
) -> SetupChildTaken {
    let live = owner.private_work.live(child);
    let Some(flow) = owner.operation.current_mut(child) else {
        return SetupChildTaken::Foreign;
    };
    if !live || flow.kind != VAULT_CREDENTIAL_KIND_SETUP || flow.parent != parent {
        return SetupChildTaken::Foreign;
    }
    if flow.active() {
        return SetupChildTaken::Active;
    }
    let outcome = flow.outcome;
    if !matches!(
        outcome,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED
            | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
            | VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED
            | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED
    ) {
        flow.drop_grant();
        return SetupChildTaken::Terminal { outcome };
    }
    let expired = flow.expired(now_ms);
    if flow.verification_only || flow.release.reason().is_some() || expired {
        flow.drop_grant();
        return SetupChildTaken::CompletedWithoutGrant { expired };
    }
    let Some(grant) = flow.grant.take() else {
        return SetupChildTaken::CompletedWithoutGrant { expired: false };
    };
    if grant.len() != 32 || grant.iter().all(|byte| *byte == 0) {
        return SetupChildTaken::CompletedWithoutGrant { expired: false };
    }
    SetupChildTaken::Completed { grant }
}

fn credential_cancel_impl(ticket: u64, reason: u32, now_ms: u64) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err()
        || !matches!(
            reason,
            VAULT_CREDENTIAL_REASON_USER
                | VAULT_CREDENTIAL_REASON_BACKGROUND
                | VAULT_CREDENTIAL_REASON_LOCK
                | VAULT_CREDENTIAL_REASON_EXPIRED
                | VAULT_CREDENTIAL_REASON_SELECTION_REPLACED
                | VAULT_CREDENTIAL_REASON_DETACHED
                | VAULT_CREDENTIAL_REASON_CAPTURE
        )
    {
        return invalid_input_result();
    }
    cancel_flow_inner(ticket, reason, now_ms)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_snapshot(ticket: u64) -> VaultCredentialSnapshot {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Ok(owner) = healthy_lock() else {
            return VaultCredentialSnapshot::default();
        };
        owner.operation.snapshot(ticket)
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        VaultCredentialSnapshot::default()
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_prompt(ticket: u64) -> VaultCredentialPrompt {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Ok(owner) = healthy_lock() else {
            return VaultCredentialPrompt::default();
        };
        owner.operation.prompt(ticket)
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        VaultCredentialPrompt::default()
    })
}

fn credential_step_impl(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let acknowledge = {
        let Ok(owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        owner
            .operation
            .current(ticket)
            .is_some_and(|flow| flow.active() && flow.phase == Phase::Ack)
    };
    if acknowledge {
        credential_acknowledge_impl(ticket, now_ms)
    } else {
        credential_commit_impl(ticket, now_ms)
    }
}

#[cfg(test)]
pub(crate) fn active_for_test() -> bool {
    healthy_lock()
        .ok()
        .is_some_and(|owner| owner.operation.active())
}

#[cfg(test)]
pub(crate) fn flow_root_present_for_test(ticket: u64) -> bool {
    healthy_lock().ok().is_some_and(|owner| {
        owner
            .operation
            .current(ticket)
            .is_some_and(|flow| flow.root.is_some())
    })
}

#[cfg(test)]
pub(crate) fn flow_revoked_material_cleared_for_test(ticket: u64) -> bool {
    healthy_lock().ok().is_some_and(|owner| {
        owner.operation.current(ticket).is_some_and(|flow| {
            flow.root.is_none()
                && flow.challenge_token.is_none()
                && flow.grant.is_none()
                && flow.intent.is_empty()
                && flow.session.is_empty()
        })
    })
}

#[cfg(test)]
pub(crate) fn bump_generation_for_test(ticket: u64) -> bool {
    let Ok(mut owner) = healthy_lock() else {
        return false;
    };
    let Some(flow) = owner.operation.current_mut(ticket) else {
        return false;
    };
    flow.generation = flow.generation.wrapping_add(1);
    true
}

#[cfg(test)]
pub(crate) fn flip_admission_identity_for_test(ticket: u64) -> bool {
    let Ok(mut owner) = healthy_lock() else {
        return false;
    };
    let Some(flow) = owner.operation.current_mut(ticket) else {
        return false;
    };
    let Some(identity) = flow.admission_identity.as_mut() else {
        return false;
    };
    identity[0] ^= 0xff;
    true
}

#[cfg(test)]
pub(crate) fn flow_secrets_cleared_for_test(ticket: u64) -> bool {
    healthy_lock().ok().is_some_and(|owner| {
        owner.operation.current(ticket).is_some_and(|flow| {
            flow.root.is_none()
                && flow.release.token().is_none()
                && flow.challenge_token.is_none()
                && flow.grant.is_none()
                && flow.intent.is_empty()
                && flow.session.is_empty()
        })
    })
}

struct EndedCredentialRelease {
    ticket: u64,
    token: Arc<Zeroizing<Vec<u8>>>,
}

/// Ends an active flow for a finishing work ticket without waiting on the
/// wallet gate. Durable ACK and enrollment cleanup keep their in-flight
/// result. Otherwise the flow ends now as cancelled or expired; a held wallet
/// token or an in-flight worker release is tracked so the outcome stays
/// uncertain until the real command-10 answer settles.
fn end_flow_without_waiting(
    flow: &mut CredentialFlow,
    reason: u32,
    now_ms: u64,
) -> Option<EndedCredentialRelease> {
    flow.now_ms = now_ms;
    if flow.phase == Phase::Ack
        || flow.phase == Phase::RemoveEnrollment
        || (flow.phase == Phase::Commit && flow.commit_in_flight)
    {
        flow.release.remember_reason(reason);
        return None;
    }
    let stored_reason = flow.release.remember_reason(reason);
    let commit_sent = flow.commit_sent;
    let token = flow.release.take_token();
    if let Some(token) = token {
        flow.release.set_token(Some(token));
        if flow.release.start(Some(stored_reason)) {
            let token = flow.release.take_token().expect("held credential token");
            let outcome = outcome_for_cancel(CancelOutcome::Unknown, stored_reason, commit_sent);
            flow.complete(outcome);
            return Some(EndedCredentialRelease {
                ticket: flow.ticket,
                token,
            });
        }
        let token = flow.release.take_token().expect("held credential token");
        let outcome = outcome_for_cancel(CancelOutcome::Unknown, stored_reason, commit_sent);
        flow.complete(outcome);
        return Some(EndedCredentialRelease {
            ticket: flow.ticket,
            token,
        });
    }
    let first = if flow.release.running() {
        CancelOutcome::Unknown
    } else {
        CancelOutcome::NoToken
    };
    let outcome = outcome_for_cancel(first, stored_reason, commit_sent);
    flow.complete(outcome);
    None
}

fn apply_ended_credential_release(ticket: u64, cancel: CancelOutcome) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    if let Some(flow) = owner
        .operation
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket)
    {
        if flow.active() || !flow.release.running() {
            return;
        }
        let truth = flow.release.complete_cancel(cancel, flow.commit_sent);
        let reason = flow
            .release
            .reason()
            .unwrap_or(VAULT_CREDENTIAL_REASON_USER);
        set_ended_outcome(flow, base_cancel_outcome(reason), truth);
    }
}

fn release_ended_credential(release: Option<EndedCredentialRelease>) {
    let Some(EndedCredentialRelease { ticket, token }) = release else {
        return;
    };
    let worker_token = Arc::clone(&token);
    let started = crate::wallet_api::spawn_cleanup_worker(
        "vault-credential-release",
        move || {
            let cancel = cancel_wallet(Some(worker_token));
            apply_ended_credential_release(ticket, cancel);
        },
        move || apply_ended_credential_release(ticket, CancelOutcome::Uncertain),
    );
    if started.is_err() {
        apply_ended_credential_release(ticket, CancelOutcome::Uncertain);
    }
    drop(token);
}

/// Ends the credential flow owned by a finishing work ticket, or the active
/// credential child of a finishing parent ticket, without waiting on the
/// wallet gate. Held tokens and grants are handed to one shared cleanup
/// worker; a failed start or worker panic resolves the flow as uncertain.
pub(super) fn parent_work_ended(parent: u64) {
    let (ended, dropped_ticket, dropped) = {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        owner
            .operation
            .consumed_approvals
            .retain(|(_, origin)| *origin != parent);
        let mut ended = None;
        if let Some(flow) = owner.operation.flow.as_mut() {
            let parent_owned = flow.parent == parent;
            let ticket_owned = flow.ticket == parent;
            if parent_owned || ticket_owned {
                if parent_owned {
                    flow.consumed_approval = None;
                }
                flow.drop_grant();
                if flow.active() {
                    let reason = if parent_owned {
                        VAULT_CREDENTIAL_REASON_USER
                    } else {
                        VAULT_CREDENTIAL_REASON_DETACHED
                    };
                    ended = end_flow_without_waiting(flow, reason, flow.now_ms);
                }
            }
        }
        let (dropped_ticket, dropped) = owner.operation.flow.as_mut().map_or_else(
            || (0, Vec::new()),
            |flow| (flow.ticket, flow.release.take_grants()),
        );
        (ended, dropped_ticket, dropped)
    };
    release_ended_credential(ended);
    release_credential_grants_off_main(dropped_ticket, dropped);
}

/// Acknowledges the exact ticket and action revision. An old or foreign
/// acknowledgement is ignored, never an error. A matching one clears the
/// current action (and the pending effect) without bumping the revision.
fn credential_ack_action_impl(ticket: u64, revision: u32, now_ms: u64) -> VaultLifecycleResult {
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let Some(flow) = owner.operation.current_mut(ticket) else {
        // Unknown/old acknowledgements are ignored.
        return refused_result(VAULT_CREDENTIAL_OUTCOME_NONE);
    };
    if revision != 0 && flow.revision == revision {
        flow.action = 0;
        flow.unacked = false;
    }
    let reply = if flow.active() {
        VAULT_CREDENTIAL_OUTCOME_NONE
    } else {
        flow.outcome
    };
    result_for(flow, reply, now_ms.max(flow.now_ms))
}

/// Repeats the pending credential effect after any ordinary lifecycle event
/// and adds the credential deadline to the single wake when due.
pub(super) fn credential_follow(now_ms: u64, result: &mut VaultLifecycleResult) {
    let (ticket, dropped) = {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        if owner.operation.follow(now_ms) {
            result.effects |= LIFECYCLE_EFFECT_CREDENTIAL_CHANGED;
        }
        let wake = owner.operation.wake(now_ms);
        if let Some(wake) = wake {
            result.wake_ms = if result.wake_ms == 0 {
                wake
            } else {
                result.wake_ms.min(wake)
            };
        }
        owner.operation.flow.as_mut().map_or_else(
            || (0, Vec::new()),
            |flow| (flow.ticket, flow.release.take_grants()),
        )
    };
    release_credential_grants_off_main(ticket, dropped);
}

/// Bounded authorized read for a completed selected-wallet re-authorization
/// (kinds 4..=7). Consumes the flow's terminal one-use grant via wallet command
/// 5, releases it with command 10 after dropping the Viewing lock, and returns
/// the bounded 80-byte protected record in `bytes`. Free it with
/// `vault_mobile_free`. A Lock, cancel, background, expiry, ended ticket or
/// panic before or during the read refuses the result and releases the grant
/// once; the flow's terminal action revision is carried in `revision`.
/// # Safety
/// `root` and `intent` must be readable for their stated lengths during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_authorized_read(
    ticket: u64,
    root: *const u8,
    root_len: usize,
    intent: *const u8,
    intent_len: usize,
    now_ms: u64,
) -> VaultCredentialWork {
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| unsafe {
        post_grant::authorized_read(ticket, root, root_len, intent, intent_len, now_ms)
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        abort_credential_after_panic();
        VaultCredentialWork {
            status: VaultNativeStatus::Internal,
            work: VAULT_CREDENTIAL_WORK_NONE,
            revision: 0,
            reserved: 0,
            bytes: VaultMobileBuffer::empty(),
        }
    });
    release_pending_grants();
    result
}

#[cfg(test)]
mod tests;

fn lock_after_credential_panic() {
    crate::wallet_api::invalidate_pending();
    let _ = crate::wallet_selection::lock();
}

/// Ends the flow after a contained panic.  A panic inside a started release
/// ends the active flow or the already ended flow with cleanup uncertainty and
/// clears the pending mark; a held token from an earlier phase is zeroized and
/// released off the Viewing lock.
fn abort_credential_after_panic() {
    let (ticket, token, grants) = {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        let Some(flow) = owner.operation.flow.as_mut() else {
            return;
        };
        let running = flow.release.running();
        let held_token = flow.release.token().is_some();
        let active = flow.active();
        if active || running || held_token {
            let reason = flow.release.remember_reason(VAULT_CREDENTIAL_REASON_USER);
            let truth = flow.release.fail();
            if active {
                flow.complete(VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
            } else {
                set_ended_outcome(flow, base_cancel_outcome(reason), truth);
            }
        }
        flow.drop_grant();
        let token = flow.release.take_token();
        let grants = flow.release.take_grants();
        (flow.ticket, token, grants)
    };
    if let Some(token) = token {
        let _ = cancel_wallet(Some(token));
    }
    release_credential_grants_off_main(ticket, grants);
}

/// Runs one credential C ABI call under the shared panic wrapper. A panic is
/// contained, the wallet is invalidated and locked, and the caller receives an
/// explicit failure instead of aborting the process.
fn guarded_lifecycle(
    now_ms: u64,
    call: impl FnOnce() -> VaultLifecycleResult,
) -> VaultLifecycleResult {
    let result = match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let mut result = call();
        super::lifecycle::merge_credential_result(now_ms, &mut result);
        result
    })) {
        Ok(result) => result,
        Err(_) => {
            lock_after_credential_panic();
            abort_credential_after_panic();
            let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            result
        }
    };
    release_pending_grants();
    result
}

/// Starts a credential flow on the exact registered work ticket.
/// # Safety
/// `intent`, `session`, and `clock` must be null or readable for their stated
/// bounded lengths during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_begin(
    ticket: u64,
    kind: u32,
    purpose: u32,
    parent: u64,
    method: u32,
    intent: *const u8,
    intent_len: usize,
    session: *const u8,
    session_len: usize,
    now_ms: u64,
    facts: u32,
    expected_signing_policy: u32,
    clock: *const u8,
    clock_len: usize,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || unsafe {
        credential_begin_impl(
            ticket,
            kind,
            purpose,
            parent,
            method,
            intent,
            intent_len,
            session,
            session_len,
            now_ms,
            facts,
            expected_signing_policy,
            clock,
            clock_len,
        )
    })
}

/// Submits the one-use prompt token without any credential bytes.
/// # Safety
/// `token` must be null or readable for `token_len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_submit(
    ticket: u64,
    token: *const u8,
    token_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || unsafe {
        credential_submit_impl(ticket, token, token_len, now_ms)
    })
}

/// Borrows the credential and optional setup candidate exactly once.
/// # Safety
/// `credential` and `candidate` must be null or readable for their stated
/// bounded lengths during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_probe(
    ticket: u64,
    credential: *const u8,
    credential_len: usize,
    candidate: *const u8,
    candidate_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || unsafe {
        credential_probe_impl(
            ticket,
            credential,
            credential_len,
            candidate,
            candidate_len,
            now_ms,
        )
    })
}

/// Reports the result of the current native work action.
/// # Safety
/// `bytes` must be null or readable for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_work_done(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || unsafe {
        credential_work_done_impl(ticket, work, status, revision, bytes, len, now_ms)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_prompt_done(
    ticket: u64,
    reason: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || {
        credential_prompt_done_impl(ticket, reason, now_ms)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_biometric_done(
    ticket: u64,
    revision: u32,
    outcome: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || {
        credential_biometric_done_impl(ticket, revision, outcome, now_ms)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_step(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || credential_step_impl(ticket, now_ms))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_cancel(
    ticket: u64,
    reason: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || credential_cancel_impl(ticket, reason, now_ms))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_ack_action(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || {
        credential_ack_action_impl(ticket, revision, now_ms)
    })
}
