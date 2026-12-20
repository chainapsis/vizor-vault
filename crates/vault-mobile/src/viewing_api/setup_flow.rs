//! Setup and recovery parent owner.
//!
//! One admitted setup spans the public credential choice, the credential
//! child, the recovery word display and backup quiz, restore input and the
//! save order. Rust owns every phase, revision, deadline, cause ranking,
//! borrow permission and terminal outcome. Native relays the facts it sees,
//! runs the ordered snapshot actions on its worker, writes the mutable word
//! packets and wipes every copy it makes. No token, index, word, quiz choice
//! or credential ever appears in a snapshot, effect, reply or debug value.
//!
//! The ABI uses an independent dirty owner bit and a
//! `VaultSetupSnapshot` whose ordered action bit and revision are acknowledged
//! by `vault_setup_ack`. Until that acknowledgement Rust repeats the effect.

use super::{
    admission::*, auto_lock::AutoLockEvent, lifecycle::*, private_work::VAULT_WORK_SETUP,
    word_borrow::*, *,
};
use crate::vault_api::recovery::{
    RECOVERY_INPUT_INDEX_BYTES, RECOVERY_INPUT_TOKEN_BYTES, RecoveryInput, RecoverySubmit,
};
use crate::wallet_api::release::{ReleaseState, ReleaseTruth};
use crate::{VaultMobileBuffer, VaultNativeStatus, into_buffer};
use std::collections::VecDeque;
use std::panic::{AssertUnwindSafe, catch_unwind};
use zeroize::{Zeroize, Zeroizing};

// Native reads the setup snapshot and executes its ordered action.
/// Cover and teardown facts delivered on the shared lifecycle event entry.
/// Results that have a data call (retire cleanup, step results, erasure)
/// never use an event; these three stay events because native observes them
/// as OS/lifecycle transitions with no action revision or bytes: FLOW_END is
/// native teardown of the setup ticket, SUSPEND/RESUME are cover raised and
/// lowered (distinct from Dart's revisioned RESUME_DISPLAY action).
pub const LIFECYCLE_SETUP_FLOW_END: u32 = 81;
pub const LIFECYCLE_SETUP_SUSPEND: u32 = 82;
pub const LIFECYCLE_SETUP_RESUME: u32 = 83;

pub const VAULT_SETUP_MODE_CREATE: u32 = 1;
pub const VAULT_SETUP_MODE_RESTORE: u32 = 2;

/// Public setup phases read from `VaultSetupSnapshot::phase`. Zero means no
/// such flow. Terminal phases stay readable for the terminal receipt.
pub const VAULT_SETUP_PHASE_CHOICE: u32 = 1;
pub const VAULT_SETUP_PHASE_CREDENTIAL: u32 = 2;
pub const VAULT_SETUP_PHASE_INTRODUCTION: u32 = 3;
pub const VAULT_SETUP_PHASE_WORDS_READY: u32 = 4;
pub const VAULT_SETUP_PHASE_QUIZ_READY: u32 = 5;
pub const VAULT_SETUP_PHASE_EXHAUSTED: u32 = 6;
pub const VAULT_SETUP_PHASE_CONFIRMED: u32 = 7;
pub const VAULT_SETUP_PHASE_SAVING: u32 = 8;
pub const VAULT_SETUP_PHASE_RESTORE_INPUT: u32 = 9;
pub const VAULT_SETUP_PHASE_COMPLETED: u32 = 10;
pub const VAULT_SETUP_PHASE_CANCELLED: u32 = 11;
pub const VAULT_SETUP_PHASE_CANCELLED_AFTER_BACKUP_EXHAUSTION: u32 = 12;
pub const VAULT_SETUP_PHASE_FAILED: u32 = 13;

/// Explicit terminal and reply outcomes. Native maps the code; it never
/// derives an answer from phase, effect bits or a later snapshot read.
pub const VAULT_SETUP_OUTCOME_NONE: u32 = 0;
pub const VAULT_SETUP_OUTCOME_COMPLETED: u32 = 1;
pub const VAULT_SETUP_OUTCOME_CANCELLED: u32 = 2;
pub const VAULT_SETUP_OUTCOME_BACKUP_EXHAUSTED: u32 = 3;
pub const VAULT_SETUP_OUTCOME_STORAGE: u32 = 4;
pub const VAULT_SETUP_OUTCOME_EXPIRED: u32 = 5;
pub const VAULT_SETUP_OUTCOME_INACTIVE: u32 = 6;
pub const VAULT_SETUP_OUTCOME_UNAVAILABLE: u32 = 7;
pub const VAULT_SETUP_OUTCOME_BUSY: u32 = 8;
pub const VAULT_SETUP_OUTCOME_STALE: u32 = 9;
pub const VAULT_SETUP_OUTCOME_INVALID_REQUEST: u32 = 10;
pub const VAULT_SETUP_OUTCOME_REWOUND: u32 = 11;
pub const VAULT_SETUP_OUTCOME_DENIED: u32 = 12;
pub const VAULT_SETUP_OUTCOME_INTERRUPTED: u32 = 13;
pub const VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN: u32 = 14;
pub const VAULT_SETUP_OUTCOME_INVALID_WORDS: u32 = 15;
pub const VAULT_SETUP_OUTCOME_ABSENT: u32 = 16;
pub const VAULT_SETUP_OUTCOME_CLOSED: u32 = 17;
pub const VAULT_SETUP_OUTCOME_SCREEN_CAPTURE: u32 = 18;
pub const VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE: u32 = 19;
pub const VAULT_SETUP_OUTCOME_CHOICE_CORRECT: u32 = 20;
pub const VAULT_SETUP_OUTCOME_CHOICE_WRONG: u32 = 21;

pub const VAULT_SETUP_REFUSAL_NONE: u32 = 0;
pub const VAULT_SETUP_REFUSAL_STORAGE: u32 = 1;
pub const VAULT_SETUP_REFUSAL_EXPIRED: u32 = 2;
pub const VAULT_SETUP_REFUSAL_INACTIVE: u32 = 3;
pub const VAULT_SETUP_REFUSAL_UNAVAILABLE: u32 = 4;
pub const VAULT_SETUP_REFUSAL_DENIED: u32 = 5;
pub const VAULT_SETUP_REFUSAL_SCREEN_CAPTURE: u32 = 6;
pub const VAULT_SETUP_REFUSAL_SCREENSHOT_EXPOSURE: u32 = 7;

/// Ordered snapshot actions. Native runs the single active action, reports
/// its result, then acknowledges the exact revision.
pub const VAULT_SETUP_ACTION_PROMPT: u32 = 1;
pub const VAULT_SETUP_ACTION_WORK: u32 = 1 << 1;
pub const VAULT_SETUP_ACTION_SECRET_ERASE: u32 = 1 << 2;
pub const VAULT_SETUP_ACTION_RETIRE: u32 = 1 << 5;

/// Public actions passed to `vault_setup_action`.
pub const VAULT_SETUP_COMMAND_CHOOSE_METHOD: u32 = 1;
pub const VAULT_SETUP_COMMAND_REVEAL_WORDS: u32 = 2;
pub const VAULT_SETUP_COMMAND_SHOW_WORDS_AGAIN: u32 = 3;
pub const VAULT_SETUP_COMMAND_BEGIN_QUIZ: u32 = 4;
pub const VAULT_SETUP_COMMAND_SAVE: u32 = 5;
pub const VAULT_SETUP_COMMAND_RESUME_DISPLAY: u32 = 6;
pub const VAULT_SETUP_COMMAND_ADVANCE_WORDS: u32 = 7;
pub const VAULT_SETUP_COMMAND_CHOOSE_QUIZ: u32 = 8;
pub const VAULT_SETUP_COMMAND_BACK: u32 = 9;
pub const VAULT_SETUP_COMMAND_CANCEL: u32 = 10;
pub const VAULT_SETUP_COMMAND_INPUT_CANCEL: u32 = 11;
pub const VAULT_SETUP_COMMAND_ADVANCE_QUIZ: u32 = 12;

/// Work kinds returned by `vault_setup_work`.
pub const VAULT_SETUP_WORK_NONE: u32 = 0;
pub const VAULT_SETUP_WORK_DRAFT_WORDS: u32 = 1;
pub const VAULT_SETUP_WORK_QUIZ_CHOICES: u32 = 2;
pub const VAULT_SETUP_WORK_SAVE_PREPARE: u32 = 3;
pub const VAULT_SETUP_WORK_SAVE_STAGE: u32 = 4;
pub const VAULT_SETUP_WORK_BIOMETRIC_BIND: u32 = 5;
pub const VAULT_SETUP_WORK_SAVE_COMMIT: u32 = 6;
pub const VAULT_SETUP_WORK_SAVE_ACK: u32 = 7;
pub const VAULT_SETUP_WORK_BIOMETRIC_RETIRE: u32 = 8;
pub const VAULT_SETUP_WORK_SAVE_RELEASE: u32 = 9;
pub const VAULT_SETUP_WORK_RELEASE_GRANT: u32 = 10;

pub const VAULT_SETUP_WORK_RESULT_OK: u32 = 0;
pub const VAULT_SETUP_WORK_RESULT_FAILED: u32 = 1;
pub const VAULT_SETUP_WORK_RESULT_STORAGE: u32 = 2;
pub const VAULT_SETUP_WORK_RESULT_UNCERTAIN: u32 = 3;
pub const VAULT_SETUP_WORK_RESULT_LOST: u32 = 4;
pub const VAULT_SETUP_WORK_RESULT_MISMATCH: u32 = 5;
pub const VAULT_SETUP_WORK_RESULT_SKIPPED: u32 = 6;
pub const VAULT_SETUP_WORK_RESULT_PENDING: u32 = 7;

pub const VAULT_SETUP_FLAG_SUSPENDED: u32 = 1;
pub const VAULT_SETUP_FLAG_QUIZ_PROTECTED: u32 = 2;
pub const VAULT_SETUP_FLAG_WORDS_RELEASED: u32 = 4;
pub const VAULT_SETUP_FLAG_INPUT_ACTIVE: u32 = 8;
pub const VAULT_SETUP_FLAG_BIOMETRICS: u32 = 16;
pub const VAULT_SETUP_FLAG_CREDENTIAL_ACCEPTED: u32 = 32;
pub const VAULT_SETUP_FLAG_CREDENTIAL_REWOUND: u32 = 64;
pub const VAULT_SETUP_FLAG_BORROW_OPEN: u32 = 128;
pub const VAULT_SETUP_FLAG_SAVE_COMMITTED: u32 = 256;
pub const VAULT_SETUP_FLAG_RETIRED: u32 = 512;
pub const VAULT_SETUP_FLAG_ADDITION_RENEWED: u32 = 1024;
pub const VAULT_SETUP_FLAG_ADDITION_LOCKED: u32 = 2048;

pub const VAULT_SETUP_FEEDBACK_NONE: u32 = 0;
pub const VAULT_SETUP_FEEDBACK_INVALID_WORDS: u32 = 1;
pub const VAULT_SETUP_FEEDBACK_BIOMETRIC_SKIPPED: u32 = 2;
pub const VAULT_SETUP_FEEDBACK_QUIZ_CORRECT: u32 = 3;
pub const VAULT_SETUP_FEEDBACK_QUIZ_WRONG: u32 = 4;

pub const VAULT_SETUP_METHOD_PIN: u32 = 1;
pub const VAULT_SETUP_METHOD_PASSWORD: u32 = 2;

const SAVE_TIMEOUT_MS: u64 = 300_000;
const CLEANUP_TIMEOUT_MS: u64 = 120_000;
const SLEEP_GRACE_MS: u64 = 10_000;
const WAKE_GAP_MS: u64 = 1_000;
const RETRY_FIRST_MS: u64 = 10;
const RETRY_MAX_MS: u64 = 1_000;
const MAX_WORK_BYTES: usize = 128;

/// CHOOSE_METHOD packs method/biometrics in facts bits 17..19; they must not
/// overlap any known lifecycle/admission fact bit.
const _: () = assert!(((0x7 << 17) & KNOWN_FACTS) == 0);

#[derive(Clone, Copy, Debug)]
struct CleanupDeadline {
    base_ms: u64,
    grace_until_ms: Option<u64>,
    last_attempt_ms: u64,
}

impl CleanupDeadline {
    fn new(now_ms: u64, base_ms: u64) -> Self {
        Self {
            base_ms,
            grace_until_ms: None,
            last_attempt_ms: now_ms,
        }
    }

    fn due_ms(&self) -> u64 {
        self.grace_until_ms.unwrap_or(self.base_ms)
    }

    fn due(&self, now_ms: u64) -> bool {
        now_ms >= self.due_ms()
    }

    fn pending(&mut self, now_ms: u64) -> bool {
        let gap = now_ms.saturating_sub(self.last_attempt_ms) > WAKE_GAP_MS;
        self.last_attempt_ms = now_ms;
        if now_ms < self.base_ms {
            return false;
        }
        if self.grace_until_ms.is_none() {
            if gap {
                self.grace_until_ms = Some(now_ms.saturating_add(SLEEP_GRACE_MS));
                return false;
            }
            return true;
        }
        now_ms >= self.due_ms()
    }
}

/// The one setup snapshot. It names only numbers and has no secret field.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultSetupSnapshot {
    pub ticket: u64,
    pub phase: u32,
    pub action: u32,
    pub revision: u32,
    pub outcome: u32,
    pub mode: u32,
    pub method: u32,
    pub feedback: u32,
    pub round: u32,
    pub tries_left: u32,
    pub quiz_end: u32,
    pub cleanup: u32,
    pub refusal: u32,
    pub flags: u32,
    pub saving_revision: u32,
    pub reserved: u32,
    /// 0 = run the action now; above 0 = wait this many ms, then send WAKE.
    pub retry_delay_ms: u64,
}

/// One ordered worker step. `bytes` is the bounded input for this step: the
/// forty-eight word indices, the twenty-two quiz packet, or save handles.
/// Native wipes the buffer after it writes its own copy.
#[repr(C)]
pub struct VaultSetupWork {
    pub status: VaultNativeStatus,
    pub work: u32,
    pub revision: u32,
    pub reserved: u32,
    pub bytes: VaultMobileBuffer,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Phase {
    Choice,
    Credential,
    Introduction,
    WordsReady,
    QuizReady,
    Exhausted,
    Confirmed,
    Saving,
    RestoreInput,
    Completed,
    Cancelled,
    CancelledAfterBackupExhaustion,
    Failed,
}

impl Phase {
    fn public(self) -> u32 {
        match self {
            Self::Choice => VAULT_SETUP_PHASE_CHOICE,
            Self::Credential => VAULT_SETUP_PHASE_CREDENTIAL,
            Self::Introduction => VAULT_SETUP_PHASE_INTRODUCTION,
            Self::WordsReady => VAULT_SETUP_PHASE_WORDS_READY,
            Self::QuizReady => VAULT_SETUP_PHASE_QUIZ_READY,
            Self::Exhausted => VAULT_SETUP_PHASE_EXHAUSTED,
            Self::Confirmed => VAULT_SETUP_PHASE_CONFIRMED,
            Self::Saving => VAULT_SETUP_PHASE_SAVING,
            Self::RestoreInput => VAULT_SETUP_PHASE_RESTORE_INPUT,
            Self::Completed => VAULT_SETUP_PHASE_COMPLETED,
            Self::Cancelled => VAULT_SETUP_PHASE_CANCELLED,
            Self::CancelledAfterBackupExhaustion => {
                VAULT_SETUP_PHASE_CANCELLED_AFTER_BACKUP_EXHAUSTION
            }
            Self::Failed => VAULT_SETUP_PHASE_FAILED,
        }
    }

    fn terminal(self) -> bool {
        matches!(
            self,
            Self::Completed | Self::Cancelled | Self::CancelledAfterBackupExhaustion | Self::Failed
        )
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum RevokeReason {
    User,
    Lock,
    Background,
    Destroy,
    Expired,
    Capture,
    Exposure,
}

impl RevokeReason {
    fn cause(self) -> u32 {
        match self {
            Self::User | Self::Destroy => SETUP_CAUSE_CANCELLED,
            Self::Lock | Self::Background | Self::Expired => SETUP_CAUSE_INTERRUPTED,
            Self::Capture => SETUP_CAUSE_CAPTURE,
            Self::Exposure => SETUP_CAUSE_EXPOSURE,
        }
    }

    fn refusal(self) -> u32 {
        match self {
            Self::User => VAULT_SETUP_REFUSAL_NONE,
            Self::Expired => VAULT_SETUP_REFUSAL_EXPIRED,
            Self::Lock | Self::Background | Self::Destroy => VAULT_SETUP_REFUSAL_INACTIVE,
            Self::Capture => VAULT_SETUP_REFUSAL_SCREEN_CAPTURE,
            Self::Exposure => VAULT_SETUP_REFUSAL_SCREENSHOT_EXPOSURE,
        }
    }

    fn outcome(self) -> u32 {
        match self {
            Self::User => VAULT_SETUP_OUTCOME_CANCELLED,
            Self::Expired => VAULT_SETUP_OUTCOME_EXPIRED,
            Self::Lock | Self::Background | Self::Destroy => VAULT_SETUP_OUTCOME_INTERRUPTED,
            Self::Capture => VAULT_SETUP_OUTCOME_SCREEN_CAPTURE,
            Self::Exposure => VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE,
        }
    }
}

struct SaveState {
    step: u32,
    deadline_ms: u64,
    retry_at_ms: u64,
    retry_delay_ms: u64,
    staged_handle: Zeroizing<Vec<u8>>,
    identity: Zeroizing<Vec<u8>>,
    authorization: Zeroizing<Vec<u8>>,
    cancel_reason: Option<RevokeReason>,
    committed: bool,
    commit_started: bool,
    bound: bool,
    bind_attempted: bool,
    bound_identity: Zeroizing<Vec<u8>>,
}

impl SaveState {
    fn new(deadline_ms: u64, authorization: Zeroizing<Vec<u8>>) -> Self {
        Self {
            step: VAULT_SETUP_WORK_SAVE_PREPARE,
            deadline_ms,
            retry_at_ms: 0,
            retry_delay_ms: RETRY_FIRST_MS,
            staged_handle: Zeroizing::new(Vec::new()),
            identity: Zeroizing::new(Vec::new()),
            authorization,
            cancel_reason: None,
            committed: false,
            commit_started: false,
            bound: false,
            bind_attempted: false,
            bound_identity: Zeroizing::new(Vec::new()),
        }
    }

    fn clear_secrets(&mut self) {
        self.staged_handle.zeroize();
        self.authorization.zeroize();
        self.identity.zeroize();
        self.bound_identity.zeroize();
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum TerminalStep {
    ReleaseGrant,
    ReleaseStaged,
    RetireBiometric,
    Retire,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum AfterErase {
    None,
    WordsReleased,
    Suspended,
    QuizAdvance,
    Terminal {
        phase: Phase,
        outcome: u32,
        refusal: u32,
    },
}

#[derive(Clone, PartialEq, Eq)]
struct PendingQuiz {
    outcome: u32,
    index: u32,
    remaining: u32,
    generation: u64,
    packet: Zeroizing<Vec<u8>>,
    correct: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum EntryKind {
    EmptyStore,
    Addition([u8; 8]),
}

/// The one setup parent. No token, index or credential value is stored except
/// zeroizing handles for the current work step.
struct SetupFlow {
    ticket: u64,
    mode: u32,
    phase: Phase,
    revision: u32,
    generation: u64,
    action: u32,
    outcome: u32,
    refusal: u32,
    unacked: bool,
    resend: bool,
    now_ms: u64,
    method: u32,
    use_biometrics: bool,
    chosen_method: u32,
    chosen_biometrics: bool,
    credential_choice: Option<(u32, bool)>,
    credential_accepted: bool,
    credential_rewound: bool,
    authorization: Zeroizing<Vec<u8>>,
    child_ticket: Option<u64>,
    quiz_round: u32,
    quiz_tries_left: u32,
    quiz_generation: u64,
    quiz_end: u32,
    quiz_cleanup_clean: bool,
    quiz_protected: bool,
    quiz_chosen: bool,
    pending_quiz: Option<PendingQuiz>,
    covered: bool,
    suspended_revision: Option<u32>,
    suspended_phase: Option<Phase>,
    released_words_revision: Option<u32>,
    delivered_words_revision: Option<u32>,
    delivered_quiz_revision: Option<u32>,
    borrow_generation: u64,
    borrow_revision: u32,
    pending_work: u32,
    quiz_packet: Option<Zeroizing<Vec<u8>>>,
    awaiting_erase: bool,
    after_erase: AfterErase,
    save: Option<SaveState>,
    saved_committed: bool,
    /// An in-flight commit or acknowledgement whose reply may still prove a
    /// durable change after the flow already ended uncertain. Only the step
    /// and action revision are kept; it holds no secret.
    late_save: Option<(u32, u32)>,
    late_stage_revision: Option<u32>,
    terminal_plan: VecDeque<TerminalStep>,
    terminal_grant: Option<Zeroizing<Vec<u8>>>,
    terminal_staged: Option<Zeroizing<Vec<u8>>>,
    terminal_identity: Option<Zeroizing<Vec<u8>>>,
    terminal_deadline: Option<CleanupDeadline>,
    terminal_retry_at_ms: u64,
    terminal_retry_delay_ms: u64,
    terminal_late_announced: bool,
    terminal_final_announced: bool,
    terminal_fallback: Option<(Phase, u32, u32)>,
    terminal_reason: Option<RevokeReason>,
    commit_taken: bool,
    work_issued: Option<u32>,
    input: RecoveryInput,
    feedback: u32,
    cleanup: u32,
    retired: bool,
    saving_revision: u32,
    entry: EntryKind,
    addition_result: u32,
    addition_pending: Option<([u8; 8], bool, bool)>,
}

impl SetupFlow {
    fn new(ticket: u64, mode: u32, now_ms: u64, generation: u64, entry: EntryKind) -> Self {
        Self {
            ticket,
            mode,
            phase: Phase::Choice,
            revision: 1,
            generation,
            action: VAULT_SETUP_ACTION_PROMPT,
            outcome: VAULT_SETUP_OUTCOME_NONE,
            refusal: VAULT_SETUP_REFUSAL_NONE,
            unacked: true,
            resend: false,
            now_ms,
            method: VAULT_SETUP_METHOD_PIN,
            use_biometrics: false,
            chosen_method: VAULT_SETUP_METHOD_PIN,
            chosen_biometrics: false,
            credential_choice: None,
            credential_accepted: false,
            credential_rewound: false,
            authorization: Zeroizing::new(Vec::new()),
            child_ticket: None,
            quiz_round: 0,
            quiz_tries_left: 0,
            quiz_generation: 0,
            quiz_end: SETUP_CAUSE_NONE,
            quiz_cleanup_clean: true,
            quiz_protected: false,
            quiz_chosen: false,
            pending_quiz: None,
            covered: false,
            suspended_revision: None,
            suspended_phase: None,
            released_words_revision: None,
            delivered_words_revision: None,
            delivered_quiz_revision: None,
            borrow_generation: 0,
            borrow_revision: 0,
            pending_work: VAULT_SETUP_WORK_NONE,
            quiz_packet: None,
            awaiting_erase: false,
            after_erase: AfterErase::None,
            save: None,
            saved_committed: false,
            late_save: None,
            late_stage_revision: None,
            terminal_plan: VecDeque::new(),
            terminal_grant: None,
            terminal_staged: None,
            terminal_identity: None,
            terminal_deadline: None,
            terminal_retry_at_ms: 0,
            terminal_retry_delay_ms: RETRY_FIRST_MS,
            terminal_late_announced: false,
            terminal_final_announced: false,
            terminal_fallback: None,
            terminal_reason: None,
            commit_taken: false,
            work_issued: None,
            input: RecoveryInput::default(),
            feedback: VAULT_SETUP_FEEDBACK_NONE,
            cleanup: 0,
            retired: false,
            saving_revision: 0,
            entry,
            addition_result: 0,
            addition_pending: None,
        }
    }

    fn active(&self) -> bool {
        !self.phase.terminal()
    }

    fn pending_effect(&self) -> bool {
        self.action != 0 || self.unacked || self.resend
    }

    fn bump(&mut self) {
        self.revision = self.revision.saturating_add(1).max(1);
        self.unacked = true;
        self.generation = self.generation.wrapping_add(1);
    }

    fn advance(&mut self, phase: Phase, action: u32) {
        self.phase = phase;
        self.action = action;
        self.work_issued = None;
        self.bump();
    }

    fn capture_terminal_secrets(&mut self, outcome: u32, previous_action: u32) {
        self.terminal_plan.clear();
        self.terminal_grant = None;
        self.terminal_staged = None;
        self.terminal_identity = None;
        self.terminal_deadline = None;
        self.terminal_retry_at_ms = 0;
        self.terminal_retry_delay_ms = RETRY_FIRST_MS;
        self.terminal_late_announced = false;
        self.terminal_final_announced = false;
        self.terminal_fallback = None;
        let was_work_issued = self.work_issued;
        self.work_issued = None;
        let saved_reason = self.save.as_ref().and_then(|save| save.cancel_reason);
        if outcome == VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN {
            self.terminal_fallback = Some(match saved_reason {
                Some(RevokeReason::User) => (
                    Phase::Cancelled,
                    VAULT_SETUP_OUTCOME_CANCELLED,
                    VAULT_SETUP_REFUSAL_NONE,
                ),
                Some(reason) => (Phase::Failed, reason.outcome(), reason.refusal()),
                None => (
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                ),
            });
        }
        if let EntryKind::Addition(attempt) = self.entry
            && outcome != VAULT_SETUP_OUTCOME_COMPLETED
            && self.addition_result == 0
        {
            let lock_reason = self.terminal_reason == Some(RevokeReason::Lock);
            let allow_renew = !lock_reason
                && outcome == VAULT_SETUP_OUTCOME_CANCELLED
                && self.quiz_cleanup_clean
                && matches!(self.quiz_end, SETUP_CAUSE_NONE | SETUP_CAUSE_CANCELLED);
            self.addition_pending = Some((attempt, allow_renew, lock_reason));
        }
        if outcome == VAULT_SETUP_OUTCOME_COMPLETED {
            self.authorization.zeroize();
            if let Some(mut save) = self.save.take() {
                save.clear_secrets();
            }
            self.terminal_plan.push_back(TerminalStep::Retire);
            return;
        }
        let mut grant = std::mem::take(&mut self.authorization);
        let mut staged = Zeroizing::new(Vec::new());
        let mut bound_identity = Zeroizing::new(Vec::new());
        let retire_bound = outcome != VAULT_SETUP_OUTCOME_COMPLETED;
        let defer_retire_until_proved_not_written =
            outcome == VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN;
        let _ = previous_action;
        if let Some(mut save) = self.save.take() {
            if save.step == VAULT_SETUP_WORK_SAVE_STAGE && was_work_issued.is_some() {
                self.late_stage_revision = Some(self.revision);
            }
            if grant.is_empty() && !save.authorization.is_empty() {
                grant = std::mem::take(&mut save.authorization);
            }
            if !save.staged_handle.is_empty() {
                staged = std::mem::take(&mut save.staged_handle);
            }
            if (save.bound || save.bind_attempted)
                && retire_bound
                && !save.bound_identity.is_empty()
            {
                bound_identity = std::mem::take(&mut save.bound_identity);
            }
            save.clear_secrets();
        }
        if !grant.is_empty() {
            self.terminal_grant = Some(grant);
            self.terminal_plan.push_back(TerminalStep::ReleaseGrant);
        } else {
            grant.zeroize();
        }
        if !staged.is_empty() {
            self.terminal_staged = Some(staged);
            self.terminal_plan.push_back(TerminalStep::ReleaseStaged);
        } else {
            staged.zeroize();
        }
        if !bound_identity.is_empty() {
            self.terminal_identity = Some(bound_identity);
            if !defer_retire_until_proved_not_written {
                self.terminal_plan.push_back(TerminalStep::RetireBiometric);
            }
        } else {
            bound_identity.zeroize();
        }
        self.terminal_plan.push_back(TerminalStep::Retire);
    }

    fn issue_next_terminal(&mut self) {
        self.pending_work = VAULT_SETUP_WORK_NONE;
        let Some(step) = self.terminal_plan.pop_front() else {
            self.action = 0;
            self.unacked = false;
            return;
        };
        self.work_issued = None;
        self.terminal_retry_at_ms = 0;
        self.terminal_retry_delay_ms = RETRY_FIRST_MS;
        self.terminal_late_announced = false;
        self.terminal_final_announced = false;
        match step {
            TerminalStep::ReleaseGrant => {
                self.action = VAULT_SETUP_ACTION_WORK;
                self.pending_work = VAULT_SETUP_WORK_RELEASE_GRANT;
                self.terminal_deadline = Some(CleanupDeadline::new(
                    self.now_ms,
                    self.now_ms.saturating_add(CLEANUP_TIMEOUT_MS),
                ));
            }
            TerminalStep::ReleaseStaged => {
                self.action = VAULT_SETUP_ACTION_WORK;
                self.pending_work = VAULT_SETUP_WORK_SAVE_RELEASE;
                self.terminal_deadline = Some(CleanupDeadline::new(
                    self.now_ms,
                    self.now_ms.saturating_add(CLEANUP_TIMEOUT_MS),
                ));
            }
            TerminalStep::RetireBiometric => {
                self.action = VAULT_SETUP_ACTION_WORK;
                self.pending_work = VAULT_SETUP_WORK_BIOMETRIC_RETIRE;
                self.terminal_deadline = Some(CleanupDeadline::new(
                    self.now_ms,
                    self.now_ms.saturating_add(CLEANUP_TIMEOUT_MS),
                ));
            }
            TerminalStep::Retire => {
                if let Some(mut identity) = self.terminal_identity.take() {
                    identity.zeroize();
                }
                self.action = VAULT_SETUP_ACTION_RETIRE;
                self.terminal_deadline = None;
            }
        }
        self.unacked = true;
        self.revision = self.revision.saturating_add(1).max(1);
        self.generation = self.generation.wrapping_add(1);
    }

    fn settle(&mut self, phase: Phase, outcome: u32, refusal: u32, action: u32) {
        let was_terminal = self.phase.terminal();
        let previous_action = self.action;
        self.phase = phase;
        self.outcome = outcome;
        self.refusal = refusal;
        self.action = 0;
        self.pending_work = VAULT_SETUP_WORK_NONE;
        self.quiz_packet = None;
        self.pending_quiz = None;
        self.awaiting_erase = false;
        self.after_erase = AfterErase::None;
        self.input.clear();
        if phase.terminal() && !was_terminal {
            self.capture_terminal_secrets(outcome, previous_action);
        } else {
            self.authorization.zeroize();
            if let Some(mut save) = self.save.take() {
                save.clear_secrets();
            }
        }
        if phase.terminal() {
            self.suspended_revision = None;
            self.suspended_phase = None;
            self.released_words_revision = None;
            self.quiz_protected = false;
            self.covered = false;
            // Every terminal transition erases the recovery phrase draft.
            crate::vault_api::setup_draft_reset();
            if action == VAULT_SETUP_ACTION_SECRET_ERASE {
                self.action = VAULT_SETUP_ACTION_SECRET_ERASE;
                self.unacked = true;
                self.revision = self.revision.saturating_add(1).max(1);
                self.generation = self.generation.wrapping_add(1);
            } else {
                self.issue_next_terminal();
            }
        } else {
            self.action = action;
            self.unacked = action != 0;
            self.work_issued = None;
            self.revision = self.revision.saturating_add(1).max(1);
            self.generation = self.generation.wrapping_add(1);
        }
    }

    fn complete_saved(&mut self) {
        if let Some(save) = self.save.as_mut() {
            save.committed = true;
            save.clear_secrets();
        }
        self.save = None;
        self.late_save = None;
        self.late_stage_revision = None;
        self.saved_committed = true;
        self.settle(
            Phase::Completed,
            VAULT_SETUP_OUTCOME_COMPLETED,
            VAULT_SETUP_REFUSAL_NONE,
            VAULT_SETUP_ACTION_RETIRE,
        );
        self.cleanup = 0;
    }

    fn snapshot(&self, borrow_open: bool) -> VaultSetupSnapshot {
        let mut flags = 0;
        if self.covered || self.suspended_revision.is_some() {
            flags |= VAULT_SETUP_FLAG_SUSPENDED;
        }
        if self.quiz_protected {
            flags |= VAULT_SETUP_FLAG_QUIZ_PROTECTED;
        }
        if self.released_words_revision == Some(self.revision)
            && self.released_words_revision.is_some()
        {
            flags |= VAULT_SETUP_FLAG_WORDS_RELEASED;
        }
        if self.input.active() {
            flags |= VAULT_SETUP_FLAG_INPUT_ACTIVE;
        }
        if self.use_biometrics {
            flags |= VAULT_SETUP_FLAG_BIOMETRICS;
        }
        if self.credential_accepted {
            flags |= VAULT_SETUP_FLAG_CREDENTIAL_ACCEPTED;
        }
        if self.credential_rewound {
            flags |= VAULT_SETUP_FLAG_CREDENTIAL_REWOUND;
        }
        if borrow_open {
            flags |= VAULT_SETUP_FLAG_BORROW_OPEN;
        }
        if self.saved_committed {
            flags |= VAULT_SETUP_FLAG_SAVE_COMMITTED;
        }
        if self.retired {
            flags |= VAULT_SETUP_FLAG_RETIRED;
        }
        if self.addition_result == VAULT_SETUP_FLAG_ADDITION_RENEWED {
            flags |= VAULT_SETUP_FLAG_ADDITION_RENEWED;
        }
        if self.addition_result == VAULT_SETUP_FLAG_ADDITION_LOCKED {
            flags |= VAULT_SETUP_FLAG_ADDITION_LOCKED;
        }
        VaultSetupSnapshot {
            ticket: self.ticket,
            phase: self.phase.public(),
            action: self.action,
            revision: self.revision,
            outcome: self.outcome,
            mode: self.mode,
            method: if self.phase == Phase::Choice {
                self.chosen_method
            } else {
                self.method
            },
            feedback: self.feedback,
            round: if self.phase == Phase::QuizReady {
                self.quiz_round
            } else {
                0
            },
            tries_left: if self.phase == Phase::QuizReady {
                self.quiz_tries_left
            } else {
                0
            },
            quiz_end: self.quiz_end,
            cleanup: self.cleanup,
            refusal: self.refusal,
            flags,
            saving_revision: self.saving_revision,
            reserved: 0,
            retry_delay_ms: self.retry_remaining(),
        }
    }

    fn retry_remaining(&self) -> u64 {
        let target = if self.active() {
            self.save.as_ref().map_or(0, |save| save.retry_at_ms)
        } else {
            self.terminal_retry_at_ms
        };
        target.saturating_sub(self.now_ms)
    }

    fn wake(&self, now_ms: u64) -> Option<u64> {
        if self.active() {
            let save = self.save.as_ref()?;
            if now_ms >= save.deadline_ms {
                return None;
            }
            let deadline = save.deadline_ms - now_ms;
            if save.retry_at_ms > now_ms {
                Some(deadline.min(save.retry_at_ms - now_ms))
            } else {
                Some(deadline)
            }
        } else {
            let deadline = self.terminal_deadline.as_ref()?;
            let due = deadline.due_ms();
            if now_ms >= due {
                return None;
            }
            if self.action == 0 && self.terminal_retry_at_ms > now_ms {
                Some((self.terminal_retry_at_ms - now_ms).min(due - now_ms))
            } else {
                Some(due - now_ms)
            }
        }
    }
}

#[derive(Default)]
pub(crate) struct SetupFlows {
    flow: Option<SetupFlow>,
    generation: u64,
    fault_owed: bool,
    /// Owner-level state for the deferred addition decision. It survives the
    /// flow retiring and ending its ticket, so a successor begin is refused
    /// BUSY until the worker result arrives.
    addition: ReleaseState,
    addition_ticket: Option<u64>,
}

impl SetupFlows {
    pub(super) fn busy(&self) -> bool {
        self.flow.as_ref().is_some_and(SetupFlow::active) || self.addition_running()
    }

    pub(super) fn addition_running(&self) -> bool {
        self.addition.running()
    }

    pub(super) fn pending_effect(&self) -> bool {
        self.flow.as_ref().is_some_and(SetupFlow::pending_effect)
    }

    pub(super) fn wake(&self, now_ms: u64) -> Option<u64> {
        let flow_wake = self.flow.as_ref().and_then(|flow| flow.wake(now_ms));
        let addition_wake = self
            .addition
            .running()
            .then(|| self.addition.pending_wait_ms(now_ms));
        match (flow_wake, addition_wake) {
            (Some(left), Some(right)) => Some(left.min(right)),
            (Some(left), None) => Some(left),
            (None, Some(right)) => Some(right),
            (None, None) => None,
        }
    }

    pub(super) fn observe(
        &mut self,
        words: &mut WordBorrows,
        event: AutoLockEvent,
        now_ms: u64,
        lock: bool,
    ) {
        if event == AutoLockEvent::Wake
            && !lock
            && self.addition.on_wake(now_ms)
            && let Some(flow) = self.flow.as_mut()
        {
            flow.unacked = true;
        }
        let Some(flow) = self.flow.as_mut() else {
            return;
        };
        if !flow.active() {
            return;
        }
        flow.now_ms = now_ms;
        let reason = match event {
            AutoLockEvent::Background => Some(if lock {
                RevokeReason::Lock
            } else {
                RevokeReason::Background
            }),
            AutoLockEvent::Inactive | AutoLockEvent::LockNow => lock.then_some(RevokeReason::Lock),
            AutoLockEvent::Active | AutoLockEvent::Admission | AutoLockEvent::Wake => {
                lock.then_some(RevokeReason::Lock)
            }
        };
        if let Some(reason) = reason {
            revoke(flow, words, reason, now_ms);
        }
    }

    #[cfg(any(test, target_os = "android"))]
    pub(super) fn undelivered(&mut self) {
        let Some(flow) = self.flow.as_mut() else {
            return;
        };
        if flow.active() || flow.action != 0 {
            flow.resend = true;
        }
    }

    pub(super) fn follow(&mut self, now_ms: u64) -> bool {
        let Some(flow) = self.flow.as_mut() else {
            return false;
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let deadline_due = flow
                .terminal_deadline
                .as_ref()
                .is_some_and(|deadline| deadline.due(now_ms));
            if flow.action == 0
                && flow.pending_work != VAULT_SETUP_WORK_NONE
                && flow.terminal_retry_at_ms > 0
                && (now_ms >= flow.terminal_retry_at_ms || deadline_due)
            {
                if deadline_due && flow.terminal_late_announced && flow.terminal_final_announced {
                    terminal_uncertain_flow(flow, now_ms);
                    self.fault_owed = true;
                } else if deadline_due {
                    flow.terminal_retry_at_ms = 0;
                    flow.action = VAULT_SETUP_ACTION_WORK;
                    flow.unacked = true;
                    flow.work_issued = None;
                    if flow.terminal_late_announced {
                        // One final attempt when the grace budget ends.
                        flow.terminal_final_announced = true;
                    } else {
                        // One late attempt after a deadline that passed while
                        // the process slept keeps the same action revision.
                        flow.terminal_late_announced = true;
                    }
                } else {
                    flow.terminal_retry_at_ms = 0;
                    flow.action = VAULT_SETUP_ACTION_WORK;
                    flow.unacked = true;
                    flow.work_issued = None;
                    flow.revision = flow.revision.saturating_add(1).max(1);
                    flow.generation = flow.generation.wrapping_add(1);
                }
            }
            let resend = std::mem::take(&mut flow.resend);
            return resend || flow.pending_effect();
        }
        flow.now_ms = now_ms;
        let mut terminal_reason = None;
        let mut retired_late = None;
        let mut complete_now = false;
        if let Some(save) = flow.save.as_mut() {
            let deadline_passed = now_ms >= save.deadline_ms;
            if deadline_passed && save.committed {
                complete_now = true;
            } else if deadline_passed {
                let reason = *save.cancel_reason.get_or_insert(RevokeReason::Expired);
                save.retry_at_ms = 0;
                if save.step < VAULT_SETUP_WORK_SAVE_COMMIT
                    || (save.step == VAULT_SETUP_WORK_SAVE_COMMIT && !save.commit_started)
                {
                    terminal_reason = Some(reason);
                } else {
                    retired_late = Some((save.step, flow.revision));
                }
            } else if save.retry_at_ms > 0 && now_ms >= save.retry_at_ms && flow.action == 0 {
                save.retry_at_ms = 0;
                if let Some(reason) = save.cancel_reason {
                    terminal_reason = Some(reason);
                } else {
                    flow.action = VAULT_SETUP_ACTION_WORK;
                    flow.pending_work = save.step;
                    flow.work_issued = None;
                    flow.bump();
                }
            }
        }
        if complete_now {
            flow.complete_saved();
        } else if let Some(reason) = terminal_reason {
            terminal_after_deadline(flow, reason);
        } else if let Some(late) = retired_late {
            flow.settle(
                Phase::Failed,
                VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                VAULT_SETUP_REFUSAL_STORAGE,
                VAULT_SETUP_ACTION_RETIRE,
            );
            flow.cleanup = 2;
            flow.late_save = Some(late);
        }
        flow.resend || flow.pending_effect()
    }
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

fn invalid_input_result() -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    result.status = VaultNativeStatus::InvalidInput;
    result.reply = VAULT_SETUP_OUTCOME_INVALID_REQUEST;
    result
}

fn refused_result(reply: u32) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    result.reply = reply;
    result
}

fn result_for(flow: &SetupFlow, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    if flow.pending_effect() {
        result.dirty_owners = crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP;
    }
    result.ticket = flow.ticket;
    result.reply = reply;
    result.wake_ms = flow.wake(now_ms).unwrap_or(0);
    result
}

fn with_reply(mut result: VaultLifecycleResult, reply: u32) -> VaultLifecycleResult {
    result.reply = reply;
    result
}

fn valid_work_result(status: u32) -> bool {
    matches!(
        status,
        VAULT_SETUP_WORK_RESULT_OK
            | VAULT_SETUP_WORK_RESULT_FAILED
            | VAULT_SETUP_WORK_RESULT_STORAGE
            | VAULT_SETUP_WORK_RESULT_UNCERTAIN
            | VAULT_SETUP_WORK_RESULT_LOST
            | VAULT_SETUP_WORK_RESULT_MISMATCH
            | VAULT_SETUP_WORK_RESULT_SKIPPED
            | VAULT_SETUP_WORK_RESULT_PENDING
    )
}

// ---------------------------------------------------------------------------
// S6a seam: the only place this module names a credential child.
// ---------------------------------------------------------------------------

mod seam {
    use super::*;

    pub(super) const CHILD_COMPLETED: u32 = 1;
    pub(super) const CHILD_CANCELLED: u32 = 5;
    pub(super) const CHILD_STORAGE: u32 = 7;
    pub(super) const CHILD_STALE: u32 = 8;
    pub(super) const CHILD_EXPIRED: u32 = 12;
    pub(super) const CHILD_UNAVAILABLE: u32 = 14;
    pub(super) const CHILD_CLEANUP_UNCERTAIN: u32 = 16;
    pub(super) const CHILD_CONSUMED: u32 = 21;
    pub(super) const CHILD_DENIED: u32 = 22;

    /// Maps one explicit credential child outcome to the seam code.
    pub(super) fn map_outcome(outcome: u32) -> u32 {
        match outcome {
            VAULT_CREDENTIAL_OUTCOME_NONE => CHILD_STALE,
            VAULT_CREDENTIAL_OUTCOME_COMPLETED
            | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
            | VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED
            | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED => CHILD_COMPLETED,
            VAULT_CREDENTIAL_OUTCOME_CANCELLED => CHILD_CANCELLED,
            VAULT_CREDENTIAL_OUTCOME_STORAGE => CHILD_STORAGE,
            VAULT_CREDENTIAL_OUTCOME_STALE
            | VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION
            | VAULT_CREDENTIAL_OUTCOME_ABSENT => CHILD_STALE,
            VAULT_CREDENTIAL_OUTCOME_EXPIRED => CHILD_EXPIRED,
            VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE | VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED => {
                CHILD_UNAVAILABLE
            }
            VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN => CHILD_CLEANUP_UNCERTAIN,
            VAULT_CREDENTIAL_OUTCOME_CONSUMED => CHILD_CONSUMED,
            VAULT_CREDENTIAL_OUTCOME_DENIED => CHILD_DENIED,
            _ => CHILD_CANCELLED,
        }
    }

    pub(super) fn start(flow: &mut SetupFlow, child: u64, method: u32, biometrics: bool) -> bool {
        if child == 0 || !matches!(flow.phase, Phase::Choice | Phase::Credential) {
            return false;
        }
        flow.child_ticket = Some(child);
        flow.method = method;
        flow.use_biometrics = biometrics;
        true
    }

    pub(super) fn rewind(flow: &mut SetupFlow) -> bool {
        if flow.phase != Phase::Credential
            || flow.child_ticket.is_none()
            || flow.credential_accepted
            || flow.credential_rewound
        {
            return false;
        }
        flow.credential_rewound = true;
        true
    }

    pub(super) fn finished(
        owner: &mut ViewingOwner,
        parent: u64,
        child: u64,
        outcome: u32,
        authorization: Option<Zeroizing<Vec<u8>>>,
        now_ms: u64,
    ) -> Option<VaultLifecycleResult> {
        let matches = owner.setup.flow.as_ref().is_some_and(|flow| {
            flow.ticket == parent
                && flow.phase == Phase::Credential
                && flow.child_ticket == Some(child)
        });
        if !matches {
            return None;
        }
        let create = owner
            .setup
            .flow
            .as_ref()
            .is_some_and(|flow| flow.mode == VAULT_SETUP_MODE_CREATE);
        let draft_ready = if outcome == CHILD_COMPLETED && create {
            crate::vault_api::setup_draft_create().is_ok()
        } else {
            true
        };
        let grant_valid = authorization
            .as_ref()
            .is_some_and(|value| value.len() == 32 && value.iter().any(|byte| *byte != 0));
        let flow = owner.setup.flow.as_mut()?;
        flow.now_ms = now_ms;
        flow.child_ticket = None;
        match outcome {
            CHILD_COMPLETED if !grant_valid => {
                // A completed child without a usable grant (cancelled or past
                // its deadline) returns to the choice; it never fails storage.
                flow.credential_choice = None;
                flow.credential_rewound = false;
                flow.credential_accepted = false;
                flow.authorization.zeroize();
                flow.advance(Phase::Choice, VAULT_SETUP_ACTION_PROMPT);
                Some(result_for(flow, VAULT_SETUP_OUTCOME_CANCELLED, now_ms))
            }
            CHILD_COMPLETED => {
                flow.credential_accepted = true;
                flow.credential_rewound = false;
                flow.authorization = authorization.unwrap_or_default();
                flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
                if create {
                    if draft_ready {
                        flow.advance(Phase::Introduction, VAULT_SETUP_ACTION_PROMPT);
                        Some(result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms))
                    } else {
                        fail(
                            flow,
                            Phase::Failed,
                            VAULT_SETUP_OUTCOME_STORAGE,
                            VAULT_SETUP_REFUSAL_STORAGE,
                        );
                        Some(result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms))
                    }
                } else {
                    flow.advance(Phase::RestoreInput, VAULT_SETUP_ACTION_PROMPT);
                    Some(result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms))
                }
            }
            CHILD_CANCELLED => {
                flow.credential_choice = None;
                flow.credential_rewound = false;
                flow.credential_accepted = false;
                flow.authorization.zeroize();
                flow.advance(Phase::Choice, VAULT_SETUP_ACTION_PROMPT);
                Some(result_for(flow, VAULT_SETUP_OUTCOME_CANCELLED, now_ms))
            }
            CHILD_EXPIRED => {
                fail(
                    flow,
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_EXPIRED,
                    VAULT_SETUP_REFUSAL_EXPIRED,
                );
                Some(result_for(flow, VAULT_SETUP_OUTCOME_EXPIRED, now_ms))
            }
            CHILD_UNAVAILABLE => {
                fail(
                    flow,
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_UNAVAILABLE,
                    VAULT_SETUP_REFUSAL_UNAVAILABLE,
                );
                Some(result_for(flow, VAULT_SETUP_OUTCOME_UNAVAILABLE, now_ms))
            }
            CHILD_CLEANUP_UNCERTAIN => {
                fail(
                    flow,
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                    VAULT_SETUP_REFUSAL_STORAGE,
                );
                flow.cleanup = 2;
                Some(result_for(
                    flow,
                    VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                    now_ms,
                ))
            }
            CHILD_STORAGE => {
                fail(
                    flow,
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                );
                Some(result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms))
            }
            CHILD_STALE | CHILD_CONSUMED => {
                flow.credential_choice = None;
                flow.credential_rewound = false;
                flow.advance(Phase::Choice, VAULT_SETUP_ACTION_PROMPT);
                Some(result_for(flow, VAULT_SETUP_OUTCOME_CANCELLED, now_ms))
            }
            CHILD_DENIED => {
                fail(
                    flow,
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_DENIED,
                    VAULT_SETUP_REFUSAL_DENIED,
                );
                Some(result_for(flow, VAULT_SETUP_OUTCOME_DENIED, now_ms))
            }
            _ => {
                fail(
                    flow,
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                );
                Some(result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms))
            }
        }
    }
}

fn fail(flow: &mut SetupFlow, phase: Phase, outcome: u32, refusal: u32) {
    flow.settle(phase, outcome, refusal, VAULT_SETUP_ACTION_RETIRE);
}

/// Ends the flow at once on user cancel, Lock, background or destroy. An
/// accepted durable save is allowed to answer later; every other step ends
/// synchronously in Rust and asks native to retire its owners.
fn revoke(flow: &mut SetupFlow, words: &mut WordBorrows, reason: RevokeReason, now_ms: u64) {
    flow.now_ms = now_ms;
    flow.input.clear();
    if flow.phase == Phase::Saving
        && let Some(save) = flow.save.as_mut()
    {
        save.cancel_reason.get_or_insert(reason);
        let in_write = match save.step {
            VAULT_SETUP_WORK_SAVE_COMMIT => save.commit_started,
            VAULT_SETUP_WORK_SAVE_ACK => true,
            _ => false,
        };
        if in_write {
            // Keep the in-flight action revision and any pending retry: its
            // worker result can still settle durably and must be accepted.
            return;
        }
    }
    flow.terminal_reason = Some(reason);
    flow.quiz_end = stronger_cause(flow.quiz_end, reason.cause());
    if flow.quiz_protected || flow.quiz_end != SETUP_CAUSE_NONE {
        flow.quiz_cleanup_clean = flow.quiz_cleanup_clean && reason == RevokeReason::User;
    }
    let outcome = if reason == RevokeReason::User && flow.phase == Phase::Exhausted {
        VAULT_SETUP_OUTCOME_BACKUP_EXHAUSTED
    } else {
        reason.outcome()
    };
    let phase = if outcome == VAULT_SETUP_OUTCOME_BACKUP_EXHAUSTED {
        Phase::CancelledAfterBackupExhaustion
    } else if reason == RevokeReason::User {
        Phase::Cancelled
    } else {
        Phase::Failed
    };
    let refusal = reason.refusal();
    if words.view_for(flow.ticket).is_some() {
        // Closing a displayed borrow is the first effect even when main is
        // blocked: wipe the native packet, report the actual result, then
        // retire the rest of the terminal owners.
        words.begin_erase(flow.ticket, reason.cause());
        flow.settle(phase, outcome, refusal, VAULT_SETUP_ACTION_SECRET_ERASE);
        flow.awaiting_erase = true;
        flow.after_erase = AfterErase::Terminal {
            phase,
            outcome,
            refusal,
        };
    } else {
        flow.settle(phase, outcome, refusal, VAULT_SETUP_ACTION_RETIRE);
    }
    flow.cleanup = 0;
}

fn terminal_after_deadline(flow: &mut SetupFlow, reason: RevokeReason) {
    flow.terminal_reason = Some(reason);
    flow.quiz_end = stronger_cause(flow.quiz_end, reason.cause());
    flow.settle(
        Phase::Failed,
        reason.outcome(),
        reason.refusal(),
        VAULT_SETUP_ACTION_RETIRE,
    );
    flow.cleanup = 0;
}

fn maybe_issue_erase(owner: &mut ViewingOwner, cause: u32, after: AfterErase) -> bool {
    let Some(ticket) = owner.setup.flow.as_ref().map(|flow| flow.ticket) else {
        return false;
    };
    let Some(view) = owner.words.view_for(ticket) else {
        return false;
    };
    if !owner.words.begin_erase(ticket, cause) {
        return false;
    }
    let flow = owner.setup.flow.as_mut().expect("flow exists");
    flow.action = VAULT_SETUP_ACTION_SECRET_ERASE;
    flow.awaiting_erase = true;
    flow.after_erase = after;
    flow.pending_work = VAULT_SETUP_WORK_NONE;
    flow.borrow_revision = view.revision;
    flow.bump();
    true
}

/// Reconciles a finished credential child into the parent. The child outcome
/// and grant are read and moved under one Viewing lock; any refused grant is
/// released by the wallet layer after that lock is dropped.
/// Rust decides renew or Lock for a claimed addition after terminal cleanup
/// work has finished, then records the explicit result in the snapshot. Wallet
/// work runs on the shared cleanup worker with no Viewing lock held so a
/// lifecycle event never waits on the wallet gate.
pub(super) struct DeferredWork(u64, ([u8; 8], bool, bool));
pub(super) fn take_deferred(owner: &mut ViewingOwner) -> Option<DeferredWork> {
    let flow = owner.setup.flow.as_mut()?;
    if !flow.active()
        && flow.terminal_plan.is_empty()
        && (flow.action == VAULT_SETUP_ACTION_RETIRE || flow.action == 0)
        && let Some(next) = flow.addition_pending.take()
    {
        let ticket = flow.ticket;
        owner.setup.addition.start(None);
        owner.setup.addition_ticket = Some(ticket);
        Some(DeferredWork(ticket, next))
    } else {
        None
    }
}

#[cfg(test)]
fn finalize_deferred(now_ms: u64) {
    let pending = healthy_lock()
        .ok()
        .and_then(|mut owner| take_deferred(&mut owner));
    if let Some(work) = pending {
        run_deferred(work, now_ms);
    }
}

pub(super) fn run_deferred(work: DeferredWork, now_ms: u64) {
    let DeferredWork(ticket, (attempt, allow_renew, lock_reason)) = work;
    let started = crate::wallet_api::spawn_cleanup_worker(
        "vault-setup-addition",
        move || {
            let decision =
                crate::wallet_api::setup_finish_addition(attempt, allow_renew, lock_reason);
            apply_addition_result(ticket, now_ms, decision);
        },
        move || {
            apply_addition_result(
                ticket,
                now_ms,
                crate::wallet_api::WalletSetupAddition::Locked,
            );
        },
    );
    if started.is_err() {
        apply_addition_result(
            ticket,
            now_ms,
            crate::wallet_api::WalletSetupAddition::Locked,
        );
    }
}

fn apply_addition_result(
    ticket: u64,
    now_ms: u64,
    decision: crate::wallet_api::WalletSetupAddition,
) {
    let (flag, truth) = match decision {
        crate::wallet_api::WalletSetupAddition::Renewed => {
            (VAULT_SETUP_FLAG_ADDITION_RENEWED, ReleaseTruth::Clean)
        }
        crate::wallet_api::WalletSetupAddition::Locked => {
            (VAULT_SETUP_FLAG_ADDITION_LOCKED, ReleaseTruth::Uncertain)
        }
    };
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    owner.setup.addition.finish_truth(truth);
    if owner.setup.addition_ticket == Some(ticket) {
        owner.setup.addition_ticket = None;
    }
    if let Some(flow) = owner
        .setup
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket)
    {
        flow.addition_result = flag;
        flow.now_ms = now_ms;
        // Always raise a fresh revision and effect, also after native has
        // already retired the action; otherwise the flag change is silent.
        flow.bump();
    }
}

/// Replaces pending terminal cleanup with owned tokens that must be released
/// after the Viewing lock drops. No wallet command runs under the lock.
fn take_abandoned_tokens(flow: &mut SetupFlow) -> Vec<Zeroizing<Vec<u8>>> {
    let mut tokens = Vec::new();
    if let Some(token) = flow.terminal_grant.take()
        && token.len() == 32
        && token.iter().any(|byte| *byte != 0)
    {
        tokens.push(token);
    }
    if let Some(token) = flow.terminal_staged.take()
        && token.len() == 32
        && token.iter().any(|byte| *byte != 0)
    {
        tokens.push(token);
    }
    if let Some(mut identity) = flow.terminal_identity.take() {
        identity.zeroize();
    }
    flow.authorization.zeroize();
    if let Some(mut save) = flow.save.take() {
        save.clear_secrets();
    }
    flow.terminal_plan.clear();
    flow.terminal_deadline = None;
    flow.terminal_retry_at_ms = 0;
    flow.action = 0;
    flow.unacked = false;
    flow.pending_work = VAULT_SETUP_WORK_NONE;
    flow.awaiting_erase = false;
    flow.after_erase = AfterErase::None;
    flow.work_issued = None;
    flow.retired = true;
    crate::vault_api::setup_draft_reset();
    tokens
}

/// Every Lock that runs through `lock_once` (wallet command 6, internal
/// selection invalidation and the panic path) ends the active setup flow.
pub(super) fn lock_owner(owner: &mut ViewingOwner) {
    let now = owner.setup.flow.as_ref().map_or(0, |flow| flow.now_ms);
    let ViewingOwner { setup, words, .. } = owner;
    if let Some(flow) = setup.flow.as_mut()
        && flow.active()
    {
        revoke(flow, words, RevokeReason::Lock, now);
    }
}

/// Hook from `vault_work_end`: ending the setup work ticket ends its flow at
/// once, returns any wallet grants/staged handles for release after the lock
/// drops, and never touches a newer flow.
pub(super) fn work_ended(owner: &mut ViewingOwner, ticket: u64) -> Vec<Zeroizing<Vec<u8>>> {
    let now = {
        let ViewingOwner { setup, .. } = &*owner;
        let Some(flow) = setup.flow.as_ref() else {
            return Vec::new();
        };
        if flow.ticket != ticket {
            return Vec::new();
        }
        flow.now_ms
    };
    let ViewingOwner { setup, words, .. } = owner;
    let Some(flow) = setup.flow.as_mut() else {
        return Vec::new();
    };
    if flow.active() {
        revoke(flow, words, RevokeReason::Destroy, now);
    }
    // An in-flight write keeps its late result path; everything else is final.
    if !flow.active() {
        take_abandoned_tokens(flow)
    } else {
        Vec::new()
    }
}

/// Releases tokens left by an ended setup ticket on the shared cleanup
/// worker. Called with no Viewing lock held from the main-thread
/// `vault_work_end`; a failed start or worker panic marks cleanup uncertain.
pub(super) fn release_abandoned(ticket: u64, tokens: Vec<Zeroizing<Vec<u8>>>) {
    crate::viewing_api::operation::release_tokens_off_main(
        "vault-setup-release",
        tokens,
        move || report_abandoned_cleanup_uncertain(ticket),
    );
}

fn report_abandoned_cleanup_uncertain(ticket: u64) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    if let Some(flow) = owner
        .setup
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket)
    {
        flow.cleanup = 2;
        if flow.outcome != VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN {
            flow.outcome = VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN;
        }
    }
    owner.session_control.report_cleanup_fault();
}

fn poll_child(now_ms: u64) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    poll_child_locked(&mut owner, now_ms);
    drop(owner);
    crate::viewing_api::operation::release_pending_grants();
}
fn poll_child_locked(owner: &mut ViewingOwner, now_ms: u64) {
    let pending = owner.setup.flow.as_ref().and_then(|flow| {
        if flow.phase != Phase::Credential {
            return None;
        }
        let child = flow.child_ticket?;
        Some((flow.ticket, child, flow.now_ms.max(now_ms)))
    });
    let Some((parent, child, now)) = pending else {
        return;
    };
    let taken = crate::viewing_api::operation::take_setup_child(owner, parent, child, now);
    let (outcome, authorization) = match taken {
        crate::viewing_api::operation::SetupChildTaken::Active => return,
        crate::viewing_api::operation::SetupChildTaken::Foreign => {
            let snapshot = owner.operation.snapshot(child);
            if snapshot.ticket != child || snapshot.outcome == VAULT_CREDENTIAL_OUTCOME_NONE {
                // Native may not have entered the child yet; wait for its report.
                return;
            }
            // The child exists but is not this setup parent's live SETUP child.
            (seam::CHILD_STALE, None)
        }
        crate::viewing_api::operation::SetupChildTaken::Completed { grant } => {
            (seam::CHILD_COMPLETED, Some(grant))
        }
        crate::viewing_api::operation::SetupChildTaken::CompletedWithoutGrant { expired } => (
            if expired {
                seam::CHILD_EXPIRED
            } else {
                seam::CHILD_CANCELLED
            },
            None,
        ),
        crate::viewing_api::operation::SetupChildTaken::Terminal { outcome } => {
            (seam::map_outcome(outcome), None)
        }
    };
    let _ = seam::finished(owner, parent, child, outcome, authorization, now);
}

#[cfg(test)]
static SETUP_TEST_PANIC: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

#[cfg(test)]
pub(crate) fn arm_setup_panic_for_test() {
    SETUP_TEST_PANIC.store(true, std::sync::atomic::Ordering::SeqCst);
}

fn test_panic_point() {
    #[cfg(test)]
    if SETUP_TEST_PANIC.swap(false, std::sync::atomic::Ordering::SeqCst) {
        panic!("setup panic probe");
    }
}

fn panic_lock() {
    crate::wallet_api::invalidate_pending();
    crate::vault_api::reset_draft();
    let _ = crate::viewing_api::wallet_selection::lock();
}

fn internal_storage_result() -> VaultLifecycleResult {
    let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
    result.status = VaultNativeStatus::Internal;
    result
}

fn guarded_setup_lifecycle(
    now_ms: u64,
    call: impl FnOnce() -> VaultLifecycleResult,
) -> VaultLifecycleResult {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        let mut result = call();
        crate::viewing_api::lifecycle::merge_setup_result(now_ms, &mut result);
        result
    })) {
        Ok(result) => result,
        Err(_) => {
            panic_lock();
            internal_storage_result()
        }
    }
}

// ---------------------------------------------------------------------------
// Lifecycle events.
// ---------------------------------------------------------------------------

#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_effects_done(
    ticket: u64,
    facts: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || setup_effects_done_inner(ticket, facts, now_ms))
}

/// Reports that native retired the setup owners. `facts` carries the known
/// facts, including `VAULT_FACT_CLEANUP_FAULT` when the retire did not confirm.
fn setup_effects_done_inner(ticket: u64, facts: u32, now_ms: u64) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() || facts & !KNOWN_FACTS != 0 {
        return invalid_input_result();
    }
    let fault = facts & VAULT_FACT_CLEANUP_FAULT != 0;
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_SETUP_OUTCOME_STORAGE);
    };
    let Some(flow) = owner.setup.flow.as_mut() else {
        return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
    };
    if flow.ticket != ticket {
        return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
    }
    if flow.active() {
        return refused_result(VAULT_SETUP_OUTCOME_INVALID_REQUEST);
    }
    flow.now_ms = now_ms;
    flow.retired = true;
    flow.cleanup = if fault { 2 } else { 1 };
    crate::vault_api::setup_draft_reset();
    if fault {
        flow.refusal = VAULT_SETUP_REFUSAL_STORAGE;
        flow.quiz_cleanup_clean = false;
        if flow.outcome != VAULT_SETUP_OUTCOME_COMPLETED
            && flow.outcome != VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN
            && flow.outcome != VAULT_SETUP_OUTCOME_SCREEN_CAPTURE
            && flow.outcome != VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE
        {
            flow.outcome = VAULT_SETUP_OUTCOME_STORAGE;
            flow.phase = Phase::Failed;
        }
    }
    if flow.action == VAULT_SETUP_ACTION_RETIRE {
        flow.action = 0;
        flow.unacked = false;
    }
    let reply = flow.outcome;
    result_for(flow, reply, now_ms)
}

pub(super) fn event_locked(
    owner: Option<&mut ViewingOwner>,
    event: u32,
    now_ms: u64,
    facts: u32,
    ticket: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    match event {
        LIFECYCLE_SETUP_FLOW_END => {
            if facts & !KNOWN_FACTS != 0 {
                return invalid_input_result();
            }
            let Some(owner) = owner else {
                return refused_result(VAULT_SETUP_OUTCOME_STORAGE);
            };
            let ViewingOwner { setup, words, .. } = owner;
            let Some(flow) = setup.flow.as_mut() else {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            };
            if flow.ticket != ticket {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            }
            flow.now_ms = now_ms;
            if flow.active() {
                revoke(flow, words, RevokeReason::Destroy, now_ms);
            }
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
        LIFECYCLE_SETUP_SUSPEND => {
            if facts & !KNOWN_FACTS != 0 {
                return invalid_input_result();
            }
            let Some(owner) = owner else {
                return refused_result(VAULT_SETUP_OUTCOME_STORAGE);
            };
            let borrow_open = owner.words.view_for(ticket).is_some();
            let Some(flow) = owner.setup.flow.as_mut() else {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            };
            if flow.ticket != ticket {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            }
            flow.now_ms = now_ms;
            if !flow.active() {
                let reply = flow.outcome;
                return result_for(flow, reply, now_ms);
            }
            let phase = flow.phase;
            let awaiting = flow.awaiting_erase;
            let was_covered = flow.covered;
            flow.covered = true;
            match phase {
                // A save worker owns its revision until settlement.
                Phase::Saving => {}
                Phase::RestoreInput => {
                    if flow.suspended_revision.is_none() {
                        flow.suspended_revision = Some(flow.revision);
                        flow.suspended_phase = Some(phase);
                    }
                    // A transient cover denies submission but keeps the one-use input.
                    flow.bump();
                }
                Phase::WordsReady | Phase::QuizReady => {
                    if flow.suspended_revision.is_none() {
                        flow.suspended_revision = Some(flow.revision);
                        flow.suspended_phase = Some(phase);
                    }
                    if borrow_open && !awaiting {
                        let _ = maybe_issue_erase(owner, SETUP_CAUSE_NONE, AfterErase::Suspended);
                    } else if !was_covered {
                        flow.bump();
                    }
                }
                Phase::Confirmed | Phase::Exhausted => {
                    if flow.suspended_revision.is_none() {
                        flow.suspended_revision = Some(flow.revision);
                        flow.suspended_phase = Some(phase);
                    }
                    flow.bump();
                }
                _ => {
                    if !was_covered {
                        flow.bump();
                    }
                }
            }
            let flow = owner.setup.flow.as_mut().expect("checked above");
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
        LIFECYCLE_SETUP_RESUME => {
            if facts & !KNOWN_FACTS != 0 || facts & VAULT_FACT_FOREGROUND == 0 {
                return invalid_input_result();
            }
            let Some(owner) = owner else {
                return refused_result(VAULT_SETUP_OUTCOME_STORAGE);
            };
            let Some(flow) = owner.setup.flow.as_mut() else {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            };
            if flow.ticket != ticket {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            }
            flow.now_ms = now_ms;
            if flow.active() {
                let was_covered = flow.covered;
                flow.covered = false;
                if flow.suspended_phase == Some(Phase::RestoreInput) {
                    flow.suspended_revision = None;
                    flow.suspended_phase = None;
                    flow.bump();
                } else if was_covered && flow.phase != Phase::Saving {
                    // Keep the suspended display revision range until the
                    // revisioned RESUME_DISPLAY refresh, but announce that the
                    // cover is lowered so actions can run again.
                    flow.bump();
                }
            }
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
        _ => invalid_input_result(),
    }
}

/// Revokes the open setup flow when the screen is replaced or destroyed.
/// Returns whether a setup effect bit is owed.
pub(super) fn detached_locked(owner: &mut crate::viewing_api::ViewingOwner, now_ms: u64) -> bool {
    let ViewingOwner { setup, words, .. } = owner;
    let Some(flow) = setup.flow.as_mut() else {
        return false;
    };
    if flow.active() {
        revoke(flow, words, RevokeReason::Destroy, now_ms);
    }
    flow.pending_effect()
}

pub(super) fn observe(owner: &mut ViewingOwner, event: AutoLockEvent, now_ms: u64, lock: bool) {
    let ViewingOwner { setup, words, .. } = owner;
    setup.observe(words, event, now_ms, lock);
}

pub(super) fn follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    poll_child_locked(owner, 0);

    let ViewingOwner {
        setup,
        session_control,
        ..
    } = owner;
    let pending = setup.follow(now_ms);
    if pending {
        result.dirty_owners |= crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP;
    }
    if setup.fault_owed {
        setup.fault_owed = false;
        session_control.report_work_fault(1 << VAULT_WORK_SETUP);
    }
    if let Some(wake) = owner.setup.wake(now_ms) {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
}

// ---------------------------------------------------------------------------
// C ABI.
// ---------------------------------------------------------------------------

#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_begin(
    ticket: u64,
    mode: u32,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || setup_begin_inner(ticket, mode, now_ms, facts))
}

/// Starts one setup parent on a live, native-registered `VAULT_WORK_SETUP`
/// ticket. `facts` carries the admission facts plus foreground.
fn setup_begin_refusal(owner: &ViewingOwner, ticket: u64, facts: u32) -> Option<u32> {
    if facts & VAULT_FACT_CLEANUP_FAULT != 0 || owner.session_control.cleanup_faulted() {
        return Some(VAULT_SETUP_OUTCOME_STORAGE);
    }
    if !owner.auto_lock.admitted() {
        return Some(VAULT_SETUP_OUTCOME_INACTIVE);
    }
    if owner.session_control.admission_blocked()
        || owner.wallet_transition
        || owner.camera_permission.busy()
        || owner.wallet.is_some()
        || owner.base_ready.is_some()
        || owner.pending_hidden.is_some()
        || owner.closing_hidden.is_some()
        || crate::viewing_api::network::mutation_pending(owner)
        || owner.setup.addition.running()
        || owner.protected.slot_busy()
        || owner
            .setup
            .flow
            .as_ref()
            .is_some_and(|flow| flow.addition_pending.is_some())
        || owner.private_work.kinds() != 1 << VAULT_WORK_SETUP
        || owner.private_work.kinds_of(&[ticket]) != 1 << VAULT_WORK_SETUP
        || owner.setup.flow.as_ref().is_some_and(|flow| {
            flow.active() || (flow.action != 0 && owner.private_work.kinds_of(&[flow.ticket]) != 0)
        })
    {
        return Some(VAULT_SETUP_OUTCOME_BUSY);
    }
    None
}

fn setup_begin_inner(ticket: u64, mode: u32, now_ms: u64, facts: u32) -> VaultLifecycleResult {
    if ticket == 0
        || !matches!(mode, VAULT_SETUP_MODE_CREATE | VAULT_SETUP_MODE_RESTORE)
        || facts & !KNOWN_FACTS != 0
        || facts & VAULT_FACT_FOREGROUND == 0
        || crate::round_api::validate_now_ms(now_ms).is_err()
    {
        return invalid_input_result();
    }
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    // Check all admission rules before touching the wallet entry.
    {
        let Ok(owner) = healthy_lock() else {
            let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        if let Some(reply) = setup_begin_refusal(&owner, ticket, facts) {
            return refused_result(reply);
        }
    }
    let entry = match crate::wallet_api::setup_entry_prepare(ticket) {
        Ok(crate::wallet_api::WalletSetupEntry::EmptyStore) => EntryKind::EmptyStore,
        Ok(crate::wallet_api::WalletSetupEntry::Addition(attempt)) => EntryKind::Addition(attempt),
        Err(error) => {
            let reply = match error {
                vault_store::multi_wallet::MultiWalletError::AttemptInProgress => {
                    VAULT_SETUP_OUTCOME_BUSY
                }
                vault_store::multi_wallet::MultiWalletError::StaleSelection
                | vault_store::multi_wallet::MultiWalletError::InvalidAttempt => {
                    VAULT_SETUP_OUTCOME_STALE
                }
                _ => VAULT_SETUP_OUTCOME_STORAGE,
            };
            return refused_result(reply);
        }
    };
    let Ok(mut owner) = healthy_lock() else {
        if let EntryKind::Addition(attempt) = entry {
            let _ = crate::wallet_api::setup_finish_addition(attempt, false, false);
        }
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    if let Some(reply) = setup_begin_refusal(&owner, ticket, facts) {
        let addition = match entry {
            EntryKind::Addition(attempt) => Some(attempt),
            EntryKind::EmptyStore => None,
        };
        drop(owner);
        if let Some(attempt) = addition {
            let _ = crate::wallet_api::setup_finish_addition(attempt, false, false);
        }
        return refused_result(reply);
    }
    let mut abandoned = Vec::new();
    let mut abandoned_ticket = 0u64;
    {
        let ViewingOwner {
            setup,
            words,
            private_work,
            ..
        } = &mut *owner;
        if let Some(old) = setup.flow.as_mut()
            && !old.active()
            && old.ticket != ticket
            && private_work.kinds_of(&[old.ticket]) == 0
        {
            let old_ticket = old.ticket;
            let _ = words.release_owner_gone(old_ticket);
            abandoned = take_abandoned_tokens(old);
            abandoned_ticket = old_ticket;
        }
    }
    owner.setup.generation = owner.setup.generation.wrapping_add(1).max(1);
    let generation = owner.setup.generation;
    let flow = SetupFlow::new(ticket, mode, now_ms, generation, entry);
    let result = result_for(&flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
    owner.setup.flow = Some(flow);
    drop(owner);
    release_abandoned(abandoned_ticket, abandoned);
    result
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_snapshot(ticket: u64) -> VaultSetupSnapshot {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        setup_snapshot_inner(ticket)
    })) {
        Ok(snapshot) => snapshot,
        Err(_) => {
            panic_lock();
            VaultSetupSnapshot {
                phase: VAULT_SETUP_PHASE_FAILED,
                outcome: VAULT_SETUP_OUTCOME_STORAGE,
                refusal: VAULT_SETUP_REFUSAL_STORAGE,
                ..VaultSetupSnapshot::default()
            }
        }
    }
}

fn setup_snapshot_inner(ticket: u64) -> VaultSetupSnapshot {
    poll_child(0);
    let Ok(owner) = healthy_lock() else {
        return VaultSetupSnapshot {
            phase: VAULT_SETUP_PHASE_FAILED,
            outcome: VAULT_SETUP_OUTCOME_STORAGE,
            refusal: VAULT_SETUP_REFUSAL_STORAGE,
            ..VaultSetupSnapshot::default()
        };
    };
    let Some(flow) = owner
        .setup
        .flow
        .as_ref()
        .filter(|flow| flow.ticket == ticket)
    else {
        return VaultSetupSnapshot::default();
    };
    let borrow_open = owner.words.view_for(ticket).is_some();
    let now_ms = flow.now_ms;
    let mut snapshot = flow.snapshot(borrow_open);
    if owner.setup.addition.running() {
        snapshot.retry_delay_ms = owner.setup.addition.pending_wait_ms(now_ms);
    }
    snapshot
}

/// Acknowledges the exact ticket and action revision. An old or foreign
/// acknowledgement is ignored; a matching one clears the current action
/// without bumping the revision.
#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_ack(ticket: u64, revision: u32) -> VaultLifecycleResult {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        let (mut result, now) = setup_ack_inner(ticket, revision);
        if let Some(now_ms) = now {
            crate::viewing_api::lifecycle::merge_setup_result(now_ms, &mut result);
        }
        result
    })) {
        Ok(result) => result,
        Err(_) => {
            panic_lock();
            internal_storage_result()
        }
    }
}

fn setup_ack_inner(ticket: u64, revision: u32) -> (VaultLifecycleResult, Option<u64>) {
    poll_child(0);
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return (result, None);
    };
    let Some(flow) = owner.setup.flow.as_mut() else {
        return (refused_result(VAULT_SETUP_OUTCOME_NONE), None);
    };
    let flow_now = flow.now_ms;
    if flow.ticket != ticket {
        return (refused_result(VAULT_SETUP_OUTCOME_NONE), Some(flow_now));
    }
    if revision != 0 && flow.revision == revision {
        flow.action = 0;
        flow.unacked = false;
        flow.resend = false;
    }
    let reply = if flow.active() {
        VAULT_SETUP_OUTCOME_NONE
    } else {
        flow.outcome
    };
    let now = flow.now_ms;
    (result_for(flow, reply, now), Some(now))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_action(
    ticket: u64,
    action: u32,
    revision: u32,
    value: u64,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || {
        setup_action_inner(ticket, action, revision, value, now_ms, facts)
    })
}

/// One public setup action. `revision` must match the snapshot revision, or
/// the suspended revision range for `RESUME_DISPLAY`.
fn setup_action_inner(
    ticket: u64,
    action: u32,
    revision: u32,
    value: u64,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let encoded = facts & !KNOWN_FACTS;
    if action == VAULT_SETUP_COMMAND_CHOOSE_METHOD {
        if encoded & !(0x7 << 17) != 0 {
            return invalid_input_result();
        }
    } else if encoded != 0 {
        return invalid_input_result();
    }
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    poll_child(0);
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let (active, current_revision, outcome) = {
        let Some(flow) = owner
            .setup
            .flow
            .as_mut()
            .filter(|flow| flow.ticket == ticket)
        else {
            return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        (flow.active(), flow.revision, flow.outcome)
    };
    if !active {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, outcome, now_ms);
    }
    if facts & VAULT_FACT_FOREGROUND == 0 {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INACTIVE, now_ms);
    }
    {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        if flow.covered
            || (flow.suspended_revision.is_some() && action != VAULT_SETUP_COMMAND_RESUME_DISPLAY)
        {
            return result_for(flow, VAULT_SETUP_OUTCOME_INACTIVE, now_ms);
        }
    }
    if action == VAULT_SETUP_COMMAND_RESUME_DISPLAY {
        return resume_display(&mut owner, ticket, revision, now_ms);
    }
    if current_revision != revision {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        return with_reply(result_for(flow, outcome, now_ms), VAULT_SETUP_OUTCOME_STALE);
    }
    match action {
        VAULT_SETUP_COMMAND_CHOOSE_METHOD => {
            choose_method(&mut owner, ticket, value, encoded, now_ms)
        }
        VAULT_SETUP_COMMAND_REVEAL_WORDS => reveal_words(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_SHOW_WORDS_AGAIN => show_words_again(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_BEGIN_QUIZ => begin_quiz(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_ADVANCE_WORDS => advance_words(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_CHOOSE_QUIZ => choose_quiz(&mut owner, ticket, value, now_ms),
        VAULT_SETUP_COMMAND_ADVANCE_QUIZ => advance_quiz(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_SAVE => save_action(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_BACK => back_action(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_CANCEL => cancel_action(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_INPUT_CANCEL => input_cancel(&mut owner, ticket, now_ms),
        _ => invalid_input_result(),
    }
}

fn choose_method(
    owner: &mut ViewingOwner,
    ticket: u64,
    child: u64,
    encoded: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _ = ticket;
    if encoded & !(0x7 << 17) != 0 {
        return invalid_input_result();
    }
    let params = (encoded >> 17) & 0x7;
    let method = match (params & 0x3) + 1 {
        1 => VAULT_SETUP_METHOD_PIN,
        2 => VAULT_SETUP_METHOD_PASSWORD,
        _ => return invalid_input_result(),
    };
    let biometrics = params & 0x4 != 0;
    let flow = owner.setup.flow.as_mut().expect("flow exists");
    if flow.phase != Phase::Choice && !flow.credential_rewound {
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    if flow.credential_rewound {
        if flow.phase != Phase::Credential
            || flow.credential_choice != Some((method, biometrics))
            || flow.credential_accepted
        {
            return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
        }
        flow.credential_rewound = false;
        flow.phase = Phase::Credential;
        if !seam::start(flow, child, method, biometrics) {
            return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
        }
        flow.advance(Phase::Credential, VAULT_SETUP_ACTION_PROMPT);
        return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
    }
    if child == 0 {
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    flow.credential_choice = Some((method, biometrics));
    flow.chosen_method = method;
    flow.chosen_biometrics = biometrics;
    flow.credential_accepted = false;
    flow.credential_rewound = false;
    flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
    flow.phase = Phase::Credential;
    if !seam::start(flow, child, method, biometrics) {
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    flow.advance(Phase::Credential, VAULT_SETUP_ACTION_PROMPT);
    result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
}

fn fail_borrow(flow: &mut SetupFlow, refusal: BorrowRefusal) {
    flow.quiz_cleanup_clean = false;
    match refusal {
        BorrowRefusal::Fenced => {
            fail(
                flow,
                Phase::Failed,
                VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                VAULT_SETUP_REFUSAL_STORAGE,
            );
            flow.cleanup = 2;
        }
        BorrowRefusal::Busy | BorrowRefusal::Stale => {
            fail(
                flow,
                Phase::Failed,
                VAULT_SETUP_OUTCOME_STORAGE,
                VAULT_SETUP_REFUSAL_STORAGE,
            );
        }
    }
}

fn set_work(flow: &mut SetupFlow, phase: Phase, work: u32) {
    flow.phase = phase;
    flow.pending_work = work;
    flow.action = VAULT_SETUP_ACTION_WORK;
    flow.work_issued = None;
}

fn reveal_words(owner: &mut ViewingOwner, ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && flow.phase == Phase::Introduction
            && owner.words.view_for(ticket).is_none()
    };
    if !valid {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let opened = {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        flow.revision = flow.revision.saturating_add(1).max(1);
        flow.unacked = true;
        set_work(flow, Phase::WordsReady, VAULT_SETUP_WORK_DRAFT_WORDS);
        owner
            .words
            .open(ticket, flow.revision, SETUP_BORROW_KIND_WORDS, 0)
    };
    match opened {
        Ok(generation) => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            flow.borrow_revision = flow.revision;
            flow.borrow_generation = generation;
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        Err(refusal) => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            fail_borrow(flow, refusal);
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
    }
}

fn show_words_again(owner: &mut ViewingOwner, ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && flow.phase == Phase::Exhausted
            && owner.words.view_for(ticket).is_none()
    };
    if !valid {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    if crate::vault_api::setup_draft_quiz_return().is_err() {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        fail(
            flow,
            Phase::Failed,
            VAULT_SETUP_OUTCOME_STORAGE,
            VAULT_SETUP_REFUSAL_STORAGE,
        );
        return result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms);
    }
    let opened = {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        flow.revision = flow.revision.saturating_add(1).max(1);
        flow.unacked = true;
        flow.quiz_protected = true;
        flow.quiz_chosen = false;
        set_work(flow, Phase::WordsReady, VAULT_SETUP_WORK_DRAFT_WORDS);
        owner
            .words
            .open(ticket, flow.revision, SETUP_BORROW_KIND_WORDS, 0)
    };
    match opened {
        Ok(generation) => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            flow.borrow_revision = flow.revision;
            flow.borrow_generation = generation;
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        Err(refusal) => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            fail_borrow(flow, refusal);
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
    }
}

fn apply_quiz_issue(
    owner: &mut ViewingOwner,
    ticket: u64,
    issue: crate::vault_api::SetupQuiz,
    now_ms: u64,
) -> VaultLifecycleResult {
    let phase = match issue.outcome {
        0 | 1 | 2 | 5 => Phase::QuizReady,
        3 => Phase::Exhausted,
        4 => Phase::Confirmed,
        _ => Phase::Failed,
    };
    if phase == Phase::Failed {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        fail(
            flow,
            Phase::Failed,
            VAULT_SETUP_OUTCOME_STORAGE,
            VAULT_SETUP_REFUSAL_STORAGE,
        );
        return result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms);
    }
    if phase != Phase::QuizReady {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        flow.phase = phase;
        flow.quiz_protected = false;
        flow.quiz_chosen = false;
        flow.quiz_packet = None;
        flow.pending_work = VAULT_SETUP_WORK_NONE;
        flow.action = VAULT_SETUP_ACTION_PROMPT;
        flow.revision = flow.revision.saturating_add(1).max(1);
        flow.unacked = true;
        return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
    }
    let opened = {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        flow.phase = Phase::QuizReady;
        flow.quiz_round = issue.index + 1;
        flow.quiz_tries_left = issue.remaining;
        flow.quiz_generation = issue.generation;
        flow.quiz_chosen = false;
        flow.quiz_packet = Some(issue.packet);
        flow.pending_work = VAULT_SETUP_WORK_QUIZ_CHOICES;
        flow.action = VAULT_SETUP_ACTION_WORK;
        flow.work_issued = None;
        flow.revision = flow.revision.saturating_add(1).max(1);
        flow.unacked = true;
        owner.words.open(
            ticket,
            flow.revision,
            SETUP_BORROW_KIND_QUIZ,
            issue.index + 1,
        )
    };
    match opened {
        Ok(generation) => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            flow.borrow_revision = flow.revision;
            flow.borrow_generation = generation;
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        Err(refusal) => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            flow.quiz_packet = None;
            fail_borrow(flow, refusal);
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
    }
}

fn begin_quiz(owner: &mut ViewingOwner, ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && flow.phase == Phase::WordsReady
            && flow.released_words_revision == Some(flow.revision)
            && flow.quiz_protected
            && owner.words.view_for(ticket).is_none()
    };
    if !valid {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    match crate::vault_api::setup_draft_quiz_begin() {
        Ok(issue) => apply_quiz_issue(owner, ticket, issue, now_ms),
        Err(_) => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            fail(
                flow,
                Phase::Failed,
                VAULT_SETUP_OUTCOME_STORAGE,
                VAULT_SETUP_REFUSAL_STORAGE,
            );
            result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms)
        }
    }
}

fn advance_words(owner: &mut ViewingOwner, ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && flow.phase == Phase::WordsReady
            && flow.delivered_words_revision == Some(flow.revision)
            && flow.released_words_revision.is_none()
            && owner
                .words
                .open_at(ticket, flow.revision, SETUP_BORROW_KIND_WORDS)
    };
    if !valid {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        flow.quiz_protected = true;
    }
    if !maybe_issue_erase(owner, SETUP_CAUSE_NONE, AfterErase::WordsReleased) {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let flow = owner.setup.flow.as_ref().expect("flow exists");
    result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
}

fn choose_quiz(
    owner: &mut ViewingOwner,
    ticket: u64,
    position: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        flow.phase == Phase::QuizReady
            && flow.delivered_quiz_revision == Some(flow.revision)
            && !flow.quiz_chosen
            && flow.pending_quiz.is_none()
            && position < 5
            && owner.words.view_for(ticket).is_some_and(|view| {
                view.kind == SETUP_BORROW_KIND_QUIZ
                    && view.round == flow.quiz_round
                    && view.revision == flow.revision
            })
    };
    if !valid {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let generation = owner
        .setup
        .flow
        .as_ref()
        .expect("flow exists")
        .quiz_generation;
    match crate::vault_api::setup_draft_quiz_choose(generation, position as u8) {
        Ok(issue) => {
            let correct = !matches!(issue.outcome, 2 | 3);
            let pending = PendingQuiz {
                outcome: issue.outcome,
                index: issue.index,
                remaining: issue.remaining,
                generation: issue.generation,
                packet: issue.packet,
                correct,
            };
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            // Feedback keeps the displayed choices, borrow and public revision
            // until the separate advance action closes the read.
            flow.quiz_chosen = true;
            flow.pending_quiz = Some(pending);
            flow.quiz_generation = issue.generation;
            flow.quiz_tries_left = issue.remaining;
            flow.feedback = if correct {
                VAULT_SETUP_FEEDBACK_QUIZ_CORRECT
            } else {
                VAULT_SETUP_FEEDBACK_QUIZ_WRONG
            };
            let reply = if correct {
                VAULT_SETUP_OUTCOME_CHOICE_CORRECT
            } else {
                VAULT_SETUP_OUTCOME_CHOICE_WRONG
            };
            result_for(flow, reply, now_ms)
        }
        Err(VaultNativeStatus::BindingMismatch) => {
            let flow = owner.setup.flow.as_ref().expect("flow exists");
            result_for(flow, VAULT_SETUP_OUTCOME_STALE, now_ms)
        }
        Err(_) => {
            let ticket_for_erase = {
                let flow = owner.setup.flow.as_mut().expect("flow exists");
                flow.now_ms = now_ms;
                flow.quiz_packet = None;
                flow.pending_quiz = None;
                flow.settle(
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                    VAULT_SETUP_ACTION_SECRET_ERASE,
                );
                flow.awaiting_erase = true;
                flow.after_erase = AfterErase::Terminal {
                    phase: Phase::Failed,
                    outcome: VAULT_SETUP_OUTCOME_STORAGE,
                    refusal: VAULT_SETUP_REFUSAL_STORAGE,
                };
                flow.ticket
            };
            let _ = owner
                .words
                .begin_erase(ticket_for_erase, SETUP_CAUSE_INTERRUPTED);
            let flow = owner.setup.flow.as_ref().expect("flow exists");
            result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms)
        }
    }
}

fn advance_quiz(owner: &mut ViewingOwner, ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        flow.phase == Phase::QuizReady
            && flow.pending_quiz.is_some()
            && owner.words.view_for(ticket).is_some_and(|view| {
                view.kind == SETUP_BORROW_KIND_QUIZ
                    && view.round == flow.quiz_round
                    && view.revision == flow.revision
            })
    };
    if !valid {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    if !maybe_issue_erase(owner, SETUP_CAUSE_NONE, AfterErase::QuizAdvance) {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let flow = owner.setup.flow.as_ref().expect("flow exists");
    result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
}

fn save_action(owner: &mut ViewingOwner, ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let _ = ticket;
    let valid = {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && flow.phase == Phase::Confirmed
            && flow.credential_accepted
    };
    if !valid {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let flow = owner.setup.flow.as_mut().expect("flow exists");
    let deadline = now_ms.saturating_add(SAVE_TIMEOUT_MS);
    let authorization = std::mem::take(&mut flow.authorization);
    flow.phase = Phase::Saving;
    flow.revision = flow.revision.saturating_add(1).max(1);
    flow.unacked = true;
    flow.saving_revision = flow.revision;
    flow.action = VAULT_SETUP_ACTION_WORK;
    flow.work_issued = None;
    flow.pending_work = VAULT_SETUP_WORK_SAVE_PREPARE;
    flow.save = Some(SaveState::new(deadline, authorization));
    result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
}

fn back_action(owner: &mut ViewingOwner, ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let _ = ticket;
    let flow = owner.setup.flow.as_mut().expect("flow exists");
    if !seam::rewind(flow) {
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    flow.advance(Phase::Credential, VAULT_SETUP_ACTION_PROMPT);
    result_for(flow, VAULT_SETUP_OUTCOME_REWOUND, now_ms)
}

fn cancel_action(owner: &mut ViewingOwner, ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let _ = ticket;
    let keep_saving = {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        if !flow.active() {
            let reply = flow.outcome;
            return result_for(flow, reply, now_ms);
        }
        let mut keep = false;
        if flow.phase == Phase::Saving
            && let Some(save) = flow.save.as_mut()
        {
            save.cancel_reason.get_or_insert(RevokeReason::User);
            keep = match save.step {
                VAULT_SETUP_WORK_SAVE_COMMIT => save.commit_started,
                VAULT_SETUP_WORK_SAVE_ACK => true,
                _ => false,
            };
        }
        keep
    };
    if keep_saving {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
    }
    let ViewingOwner { setup, words, .. } = owner;
    let flow = setup.flow.as_mut().expect("flow exists");
    revoke(flow, words, RevokeReason::User, now_ms);
    let reply = flow.outcome;
    result_for(flow, reply, now_ms)
}

fn input_cancel(owner: &mut ViewingOwner, ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let _ = ticket;
    let flow = owner.setup.flow.as_mut().expect("flow exists");
    if flow.phase != Phase::RestoreInput {
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let closed = flow.input.cancel();
    let reply = if closed {
        VAULT_SETUP_OUTCOME_CLOSED
    } else {
        VAULT_SETUP_OUTCOME_ABSENT
    };
    flow.bump();
    with_reply(result_for(flow, reply, now_ms), reply)
}

fn resume_display(
    owner: &mut ViewingOwner,
    ticket: u64,
    requested: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && matches!(
                flow.phase,
                Phase::WordsReady | Phase::QuizReady | Phase::Confirmed | Phase::Exhausted
            )
            && !flow.awaiting_erase
            && owner.words.view_for(ticket).is_none()
            && !owner.words.is_fenced()
    };
    if !valid {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let (suspended, current, phase) = {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        (flow.suspended_revision, flow.revision, flow.phase)
    };
    let Some(suspended) = suspended else {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    };
    if requested == 0 || requested < suspended || requested > current {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_STALE, now_ms);
    }
    {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        flow.now_ms = now_ms;
        flow.suspended_revision = None;
        flow.suspended_phase = None;
        flow.quiz_chosen = false;
    }
    match phase {
        Phase::WordsReady => {
            let opened = {
                let flow = owner.setup.flow.as_mut().expect("flow exists");
                flow.phase = Phase::WordsReady;
                flow.delivered_words_revision = None;
                flow.delivered_quiz_revision = None;
                flow.released_words_revision = None;
                flow.pending_work = VAULT_SETUP_WORK_DRAFT_WORDS;
                flow.action = VAULT_SETUP_ACTION_WORK;
                flow.work_issued = None;
                flow.revision = flow.revision.saturating_add(1).max(1);
                flow.unacked = true;
                owner
                    .words
                    .open(ticket, flow.revision, SETUP_BORROW_KIND_WORDS, 0)
            };
            match opened {
                Ok(generation) => {
                    let flow = owner.setup.flow.as_mut().expect("flow exists");
                    flow.borrow_revision = flow.revision;
                    flow.borrow_generation = generation;
                    result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
                }
                Err(refusal) => {
                    let flow = owner.setup.flow.as_mut().expect("flow exists");
                    fail_borrow(flow, refusal);
                    let reply = flow.outcome;
                    result_for(flow, reply, now_ms)
                }
            }
        }
        Phase::QuizReady => {
            let pending = owner
                .setup
                .flow
                .as_ref()
                .expect("flow exists")
                .pending_quiz
                .clone();
            if let Some(pending) = pending {
                if !matches!(pending.outcome, 0 | 1 | 2 | 5) {
                    let flow = owner.setup.flow.as_mut().expect("flow exists");
                    flow.pending_quiz = None;
                    flow.phase = if pending.outcome == 4 {
                        Phase::Confirmed
                    } else {
                        Phase::Exhausted
                    };
                    flow.quiz_protected = false;
                    flow.quiz_chosen = false;
                    flow.quiz_packet = None;
                    flow.pending_work = VAULT_SETUP_WORK_NONE;
                    flow.action = VAULT_SETUP_ACTION_PROMPT;
                    flow.quiz_generation = pending.generation;
                    flow.quiz_round = pending.index + 1;
                    flow.quiz_tries_left = pending.remaining;
                    flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
                    flow.bump();
                    return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
                }
                // The accepted answer already advanced the draft; resume
                // issues the fresh one-use challenge packet without replaying choose.
                match crate::vault_api::setup_draft_quiz_resume(pending.generation) {
                    Ok(issue) => {
                        let opened = {
                            let flow = owner.setup.flow.as_mut().expect("flow exists");
                            flow.pending_quiz = None;
                            flow.phase = Phase::QuizReady;
                            flow.quiz_packet = Some(issue.packet);
                            flow.quiz_generation = issue.generation;
                            flow.quiz_round = issue.index + 1;
                            flow.quiz_tries_left = issue.remaining;
                            flow.quiz_chosen = false;
                            flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
                            flow.pending_work = VAULT_SETUP_WORK_QUIZ_CHOICES;
                            flow.action = VAULT_SETUP_ACTION_WORK;
                            flow.work_issued = None;
                            flow.revision = flow.revision.saturating_add(1).max(1);
                            flow.unacked = true;
                            owner.words.open(
                                ticket,
                                flow.revision,
                                SETUP_BORROW_KIND_QUIZ,
                                issue.index + 1,
                            )
                        };
                        return match opened {
                            Ok(generation) => {
                                let flow = owner.setup.flow.as_mut().expect("flow exists");
                                flow.borrow_revision = flow.revision;
                                flow.borrow_generation = generation;
                                result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
                            }
                            Err(refusal) => {
                                let flow = owner.setup.flow.as_mut().expect("flow exists");
                                flow.quiz_packet = None;
                                fail_borrow(flow, refusal);
                                let reply = flow.outcome;
                                result_for(flow, reply, now_ms)
                            }
                        };
                    }
                    Err(VaultNativeStatus::BindingMismatch) => {
                        let flow = owner.setup.flow.as_ref().expect("flow exists");
                        return result_for(flow, VAULT_SETUP_OUTCOME_STALE, now_ms);
                    }
                    Err(_) => {
                        let flow = owner.setup.flow.as_mut().expect("flow exists");
                        flow.pending_quiz = None;
                        fail(
                            flow,
                            Phase::Failed,
                            VAULT_SETUP_OUTCOME_STORAGE,
                            VAULT_SETUP_REFUSAL_STORAGE,
                        );
                        return result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms);
                    }
                }
            }
            let generation = owner
                .setup
                .flow
                .as_ref()
                .expect("flow exists")
                .quiz_generation;
            match crate::vault_api::setup_draft_quiz_resume(generation) {
                Ok(issue) => {
                    let opened = {
                        let flow = owner.setup.flow.as_mut().expect("flow exists");
                        flow.quiz_packet = Some(issue.packet);
                        flow.quiz_generation = issue.generation;
                        flow.quiz_round = issue.index + 1;
                        flow.quiz_tries_left = issue.remaining;
                        flow.pending_work = VAULT_SETUP_WORK_QUIZ_CHOICES;
                        flow.action = VAULT_SETUP_ACTION_WORK;
                        flow.work_issued = None;
                        flow.revision = flow.revision.saturating_add(1).max(1);
                        flow.unacked = true;
                        owner.words.open(
                            ticket,
                            flow.revision,
                            SETUP_BORROW_KIND_QUIZ,
                            issue.index + 1,
                        )
                    };
                    match opened {
                        Ok(generation) => {
                            let flow = owner.setup.flow.as_mut().expect("flow exists");
                            flow.borrow_revision = flow.revision;
                            flow.borrow_generation = generation;
                            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
                        }
                        Err(refusal) => {
                            let flow = owner.setup.flow.as_mut().expect("flow exists");
                            flow.quiz_packet = None;
                            fail_borrow(flow, refusal);
                            let reply = flow.outcome;
                            result_for(flow, reply, now_ms)
                        }
                    }
                }
                Err(VaultNativeStatus::BindingMismatch) => {
                    let flow = owner.setup.flow.as_mut().expect("flow exists");
                    result_for(flow, VAULT_SETUP_OUTCOME_STALE, now_ms)
                }
                Err(_) => {
                    let flow = owner.setup.flow.as_mut().expect("flow exists");
                    fail(
                        flow,
                        Phase::Failed,
                        VAULT_SETUP_OUTCOME_STORAGE,
                        VAULT_SETUP_REFUSAL_STORAGE,
                    );
                    result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms)
                }
            }
        }
        Phase::Confirmed | Phase::Exhausted => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            flow.phase = phase;
            flow.action = VAULT_SETUP_ACTION_PROMPT;
            flow.pending_work = VAULT_SETUP_WORK_NONE;
            flow.quiz_protected = false;
            flow.revision = flow.revision.saturating_add(1).max(1);
            flow.unacked = true;
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        _ => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms)
        }
    }
}

/// Mints the one-use recovery input capability token for the exact live
/// restore input surface. No token ever appears in a snapshot or result.
/// # Safety
/// `out` must be writable for 32 bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_setup_token(ticket: u64, out: *mut u8) -> VaultNativeStatus {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        // SAFETY: the caller keeps the output writable for this call.
        unsafe { setup_token_inner(ticket, out) }
    })) {
        Ok(status) => status,
        Err(_) => {
            panic_lock();
            VaultNativeStatus::Internal
        }
    }
}

unsafe fn setup_token_inner(ticket: u64, out: *mut u8) -> VaultNativeStatus {
    if out.is_null() {
        return VaultNativeStatus::InvalidInput;
    }
    if crate::ensure_custody_healthy().is_err() {
        return VaultNativeStatus::Internal;
    }
    let Ok(mut owner) = healthy_lock() else {
        return VaultNativeStatus::Internal;
    };
    let Some(flow) = owner
        .setup
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket)
    else {
        return VaultNativeStatus::InvalidHandle;
    };
    if flow.phase != Phase::RestoreInput || flow.suspended_revision.is_some() || flow.covered {
        return VaultNativeStatus::InvalidHandle;
    }
    let mut token = match flow.input.begin() {
        Ok(token) => token,
        Err(VaultNativeStatus::Pending) => return VaultNativeStatus::Pending,
        Err(status) => return status,
    };
    // SAFETY: the caller promised 32 writable bytes.
    let target = unsafe { std::slice::from_raw_parts_mut(out, RECOVERY_INPUT_TOKEN_BYTES) };
    target.copy_from_slice(&token);
    token.zeroize();
    VaultNativeStatus::Ok
}

/// Submits the one-use recovery input token with the forty-eight index bytes
/// borrowed for this call only.
/// # Safety
/// `token` and `indices` must be null or readable for their stated lengths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_setup_submit(
    ticket: u64,
    token: *const u8,
    token_len: usize,
    indices: *const u8,
    indices_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || {
        setup_submit_inner(ticket, token, token_len, indices, indices_len, now_ms)
    })
}

fn setup_submit_inner(
    ticket: u64,
    token: *const u8,
    token_len: usize,
    indices: *const u8,
    indices_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let supplied = match copy_bounded(token, token_len, RECOVERY_INPUT_TOKEN_BYTES) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    let input = match copy_bounded(indices, indices_len, RECOVERY_INPUT_INDEX_BYTES) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    if supplied.len() != RECOVERY_INPUT_TOKEN_BYTES {
        return invalid_input_result();
    }
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let phase_ok = {
        let Some(flow) = owner
            .setup
            .flow
            .as_mut()
            .filter(|flow| flow.ticket == ticket)
        else {
            return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if !flow.active() || flow.phase != Phase::RestoreInput {
            let reply = if flow.active() {
                VAULT_SETUP_OUTCOME_STALE
            } else {
                flow.outcome
            };
            return result_for(flow, reply, now_ms);
        }
        if flow.suspended_revision.is_some() || flow.covered {
            return result_for(flow, VAULT_SETUP_OUTCOME_INACTIVE, now_ms);
        }
        true
    };
    let _ = phase_ok;
    let verdict = {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        flow.input.submit(supplied.as_slice(), input.as_slice())
    };
    let flow = owner.setup.flow.as_mut().expect("flow exists");
    match verdict {
        RecoverySubmit::Accepted => {
            let deadline = now_ms.saturating_add(SAVE_TIMEOUT_MS);
            let authorization = std::mem::take(&mut flow.authorization);
            flow.phase = Phase::Saving;
            flow.revision = flow.revision.saturating_add(1).max(1);
            flow.unacked = true;
            flow.saving_revision = flow.revision;
            flow.action = VAULT_SETUP_ACTION_WORK;
            flow.work_issued = None;
            flow.pending_work = VAULT_SETUP_WORK_SAVE_PREPARE;
            flow.save = Some(SaveState::new(deadline, authorization));
            flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        RecoverySubmit::InvalidWords => {
            flow.feedback = VAULT_SETUP_FEEDBACK_INVALID_WORDS;
            flow.action = VAULT_SETUP_ACTION_PROMPT;
            flow.bump();
            result_for(flow, VAULT_SETUP_OUTCOME_INVALID_WORDS, now_ms)
        }
        RecoverySubmit::OutOfRange => {
            let reply = flow.outcome;
            with_reply(
                result_for(flow, reply, now_ms),
                VAULT_SETUP_OUTCOME_INVALID_REQUEST,
            )
        }
        RecoverySubmit::Stale => {
            let reply = flow.outcome;
            with_reply(result_for(flow, reply, now_ms), VAULT_SETUP_OUTCOME_STALE)
        }
        RecoverySubmit::Failed => {
            fail(
                flow,
                Phase::Failed,
                VAULT_SETUP_OUTCOME_STORAGE,
                VAULT_SETUP_REFUSAL_STORAGE,
            );
            result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms)
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_erased(
    ticket: u64,
    revision: u32,
    cause: u32,
    clean: u8,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || {
        setup_erased_inner(ticket, revision, cause, clean, now_ms)
    })
}

/// Reports the actual erasure of a word or quiz display. A clean report opens
/// the pending next borrow or terminal continuation; an unclean one latches
/// the process fence and ends storage-uncertain with the cause preserved.
fn setup_erased_inner(
    ticket: u64,
    revision: u32,
    cause: u32,
    clean: u8,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() || !valid_cause(cause) || clean > 1 {
        return invalid_input_result();
    }
    let clean = clean == 1;
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let flow_matches = owner
        .setup
        .flow
        .as_ref()
        .is_some_and(|flow| flow.ticket == ticket);
    if !flow_matches {
        // A late report for an older ticket still settles its orphaned word
        // borrow even after the flow is gone or replaced. Native reports the
        // SECRET_ERASE action revision, not the borrow's opening revision.
        if let Some(report) = owner.words.report_erase_orphan(ticket, cause, clean)
            && !report.clean
        {
            owner
                .session_control
                .report_work_fault(1 << VAULT_WORK_SETUP);
        }
        return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
    }
    let (active, awaiting, current_revision, outcome, borrow_revision, after) = {
        let flow = owner.setup.flow.as_mut().expect("checked above");
        flow.now_ms = now_ms;
        (
            flow.active(),
            flow.awaiting_erase,
            flow.revision,
            flow.outcome,
            flow.borrow_revision,
            flow.after_erase,
        )
    };
    let capture = matches!(cause, SETUP_CAUSE_CAPTURE | SETUP_CAUSE_EXPOSURE);
    if capture {
        let (outcome_code, refusal) = if cause == SETUP_CAUSE_CAPTURE {
            (
                VAULT_SETUP_OUTCOME_SCREEN_CAPTURE,
                VAULT_SETUP_REFUSAL_SCREEN_CAPTURE,
            )
        } else {
            (
                VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE,
                VAULT_SETUP_REFUSAL_SCREENSHOT_EXPOSURE,
            )
        };
        let already = matches!(
            outcome,
            VAULT_SETUP_OUTCOME_SCREEN_CAPTURE | VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE
        );
        if active && !awaiting {
            let flow = owner.setup.flow.as_ref().expect("flow exists");
            let saving = flow.phase == Phase::Saving;
            let in_write = flow.save.as_ref().is_some_and(|save| match save.step {
                VAULT_SETUP_WORK_SAVE_COMMIT => save.commit_started,
                VAULT_SETUP_WORK_SAVE_ACK => true,
                _ => false,
            });
            if saving && in_write {
                let reason = if cause == SETUP_CAUSE_CAPTURE {
                    RevokeReason::Capture
                } else {
                    RevokeReason::Exposure
                };
                let flow = owner.setup.flow.as_mut().expect("flow exists");
                if let Some(save) = flow.save.as_mut() {
                    save.cancel_reason.get_or_insert(reason);
                }
                return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
            }
        }
        if !active && !awaiting && already {
            let flow = owner.setup.flow.as_ref().expect("flow exists");
            return with_reply(result_for(flow, outcome, now_ms), VAULT_SETUP_OUTCOME_STALE);
        }
        if current_revision != revision || (!active && !awaiting) {
            let flow = owner.setup.flow.as_ref().expect("flow exists");
            return with_reply(result_for(flow, outcome, now_ms), VAULT_SETUP_OUTCOME_STALE);
        }
        let report = if owner.words.view_for(ticket).is_some() {
            owner
                .words
                .report_erase(ticket, borrow_revision, cause, clean)
        } else {
            Ok(EraseReport {
                kind: 0,
                round: 0,
                cause,
                clean,
            })
        };
        let Ok(report) = report else {
            let flow = owner.setup.flow.as_ref().expect("flow exists");
            return with_reply(
                result_for(flow, flow.outcome, now_ms),
                VAULT_SETUP_OUTCOME_STALE,
            );
        };
        if !report.clean {
            owner
                .session_control
                .report_work_fault(1 << VAULT_WORK_SETUP);
        }
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        let was_active = flow.active();
        flow.awaiting_erase = false;
        flow.after_erase = AfterErase::None;
        flow.quiz_packet = None;
        flow.pending_quiz = None;
        if flow.quiz_protected || flow.quiz_end != SETUP_CAUSE_NONE {
            flow.quiz_end = stronger_cause(flow.quiz_end, report.cause);
        }
        flow.quiz_cleanup_clean = flow.quiz_cleanup_clean && report.clean;
        if was_active {
            flow.settle(
                Phase::Failed,
                outcome_code,
                refusal,
                VAULT_SETUP_ACTION_RETIRE,
            );
        } else {
            flow.phase = Phase::Failed;
            flow.outcome = outcome_code;
            flow.refusal = refusal;
            if flow.action == VAULT_SETUP_ACTION_SECRET_ERASE || flow.action == 0 {
                flow.issue_next_terminal();
            }
        }
        flow.cleanup = if report.clean { 1 } else { 2 };
        if !report.clean {
            flow.quiz_cleanup_clean = false;
            flow.quiz_protected = false;
        }
        let reply = flow.outcome;
        return result_for(flow, reply, now_ms);
    }
    if !active && !awaiting {
        if let Some(report) = owner.words.report_erase_orphan(ticket, cause, clean)
            && !report.clean
        {
            owner
                .session_control
                .report_work_fault(1 << VAULT_WORK_SETUP);
        }
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, outcome, now_ms);
    }
    if !awaiting || current_revision != revision {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        return with_reply(result_for(flow, outcome, now_ms), VAULT_SETUP_OUTCOME_STALE);
    }
    let report = owner
        .words
        .report_erase(ticket, borrow_revision, cause, clean);
    let Ok(report) = report else {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        flow.awaiting_erase = false;
        flow.action = 0;
        flow.unacked = false;
        return with_reply(
            result_for(flow, flow.outcome, now_ms),
            VAULT_SETUP_OUTCOME_STALE,
        );
    };
    if !report.clean {
        owner
            .session_control
            .report_work_fault(1 << VAULT_WORK_SETUP);
    }
    let flow = owner.setup.flow.as_mut().expect("flow exists");
    flow.awaiting_erase = false;
    flow.action = 0;
    flow.unacked = false;
    if flow.quiz_protected || flow.quiz_end != SETUP_CAUSE_NONE {
        flow.quiz_end = stronger_cause(flow.quiz_end, report.cause);
        if !report.clean {
            flow.quiz_cleanup_clean = false;
        }
    }
    if !report.clean {
        let was_active = flow.active();
        flow.quiz_cleanup_clean = false;
        flow.quiz_protected = false;
        if was_active {
            flow.settle(
                Phase::Failed,
                VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                VAULT_SETUP_REFUSAL_STORAGE,
                VAULT_SETUP_ACTION_RETIRE,
            );
        } else if !matches!(
            flow.outcome,
            VAULT_SETUP_OUTCOME_COMPLETED | VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN
        ) {
            flow.phase = Phase::Failed;
            flow.outcome = VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN;
            flow.refusal = VAULT_SETUP_REFUSAL_STORAGE;
            flow.action = 0;
            flow.unacked = false;
            flow.pending_work = VAULT_SETUP_WORK_NONE;
            flow.after_erase = AfterErase::None;
            crate::vault_api::setup_draft_reset();
            flow.issue_next_terminal();
        } else {
            flow.issue_next_terminal();
        }
        flow.cleanup = 2;
        flow.quiz_cleanup_clean = false;
        flow.quiz_protected = false;
        return result_for(flow, flow.outcome, now_ms);
    }
    match after {
        AfterErase::None => {
            flow.bump();
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        AfterErase::Suspended => {
            flow.after_erase = AfterErase::None;
            flow.bump();
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        AfterErase::WordsReleased => {
            flow.after_erase = AfterErase::None;
            flow.phase = Phase::WordsReady;
            flow.released_words_revision = None;
            let covered = flow.covered || flow.suspended_revision.is_some();
            flow.action = if covered {
                0
            } else {
                VAULT_SETUP_ACTION_PROMPT
            };
            flow.pending_work = VAULT_SETUP_WORK_NONE;
            flow.bump();
            flow.released_words_revision = Some(flow.revision);
            if covered {
                flow.quiz_protected = true;
            }
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        AfterErase::QuizAdvance => {
            flow.after_erase = AfterErase::None;
            let Some(pending) = flow.pending_quiz.take() else {
                fail(
                    flow,
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                );
                return result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms);
            };
            let covered = flow.covered || flow.suspended_revision.is_some();
            if matches!(pending.outcome, 0 | 1 | 2 | 5) {
                if covered {
                    // The cover stays up: apply the next challenge state but
                    // install no borrow or work until RESUME_DISPLAY.
                    let flow = owner.setup.flow.as_mut().expect("flow exists");
                    flow.phase = Phase::QuizReady;
                    flow.quiz_packet = None;
                    flow.pending_work = VAULT_SETUP_WORK_NONE;
                    flow.action = 0;
                    flow.quiz_chosen = false;
                    flow.quiz_generation = pending.generation;
                    flow.quiz_round = pending.index + 1;
                    flow.quiz_tries_left = pending.remaining;
                    flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
                    flow.bump();
                    flow.unacked = true;
                    return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
                }
                let revision = {
                    let flow = owner.setup.flow.as_mut().expect("flow exists");
                    flow.phase = Phase::QuizReady;
                    flow.quiz_packet = Some(pending.packet);
                    flow.pending_work = VAULT_SETUP_WORK_QUIZ_CHOICES;
                    flow.action = VAULT_SETUP_ACTION_WORK;
                    flow.work_issued = None;
                    flow.quiz_chosen = false;
                    flow.quiz_generation = pending.generation;
                    flow.quiz_round = pending.index + 1;
                    flow.quiz_tries_left = pending.remaining;
                    flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
                    flow.bump();
                    flow.revision
                };
                let opened = owner
                    .words
                    .open(ticket, revision, SETUP_BORROW_KIND_QUIZ, pending.index + 1)
                    .map(|borrow_generation| (revision, borrow_generation));
                match opened {
                    Ok((revision, borrow_generation)) => {
                        let flow = owner.setup.flow.as_mut().expect("flow exists");
                        flow.borrow_revision = revision;
                        flow.borrow_generation = borrow_generation;
                        result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
                    }
                    Err(refusal) => {
                        let flow = owner.setup.flow.as_mut().expect("flow exists");
                        flow.quiz_packet = None;
                        fail_borrow(flow, refusal);
                        let reply = flow.outcome;
                        result_for(flow, reply, now_ms)
                    }
                }
            } else if matches!(pending.outcome, 3 | 4) {
                flow.phase = if pending.outcome == 4 {
                    Phase::Confirmed
                } else {
                    Phase::Exhausted
                };
                flow.quiz_protected = false;
                flow.quiz_chosen = false;
                flow.quiz_packet = None;
                flow.pending_work = VAULT_SETUP_WORK_NONE;
                flow.quiz_generation = pending.generation;
                flow.quiz_round = pending.index + 1;
                flow.quiz_tries_left = pending.remaining;
                flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
                flow.action = if covered {
                    0
                } else {
                    VAULT_SETUP_ACTION_PROMPT
                };
                flow.bump();
                result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
            } else {
                fail(
                    flow,
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                );
                result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms)
            }
        }
        AfterErase::Terminal { .. } => {
            flow.after_erase = AfterErase::None;
            flow.quiz_cleanup_clean = flow.quiz_cleanup_clean && report.clean;
            flow.issue_next_terminal();
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
    }
}

/// Returns the bounded bytes for the current setup work action. The word and
/// quiz borrows are consumed here exactly once; a second call is refused.
/// Free the returned buffer with `vault_mobile_free`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_work(ticket: u64) -> VaultSetupWork {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        setup_work_inner(ticket)
    })) {
        Ok(work) => work,
        Err(_) => {
            panic_lock();
            VaultSetupWork {
                status: VaultNativeStatus::Internal,
                work: VAULT_SETUP_WORK_NONE,
                revision: 0,
                reserved: 0,
                bytes: VaultMobileBuffer::empty(),
            }
        }
    }
}

fn setup_work_inner(ticket: u64) -> VaultSetupWork {
    let empty = || VaultSetupWork {
        status: VaultNativeStatus::InvalidHandle,
        work: VAULT_SETUP_WORK_NONE,
        revision: 0,
        reserved: 0,
        bytes: VaultMobileBuffer::empty(),
    };
    let Ok(mut owner) = healthy_lock() else {
        let mut value = empty();
        value.status = VaultNativeStatus::Internal;
        return value;
    };
    let (
        revision,
        work,
        action,
        unacked,
        work_issued,
        phase,
        active,
        borrow_generation,
        borrow_revision,
        covered,
    ) = {
        let Some(flow) = owner
            .setup
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket)
        else {
            return empty();
        };
        let active = flow.active();
        let terminal_work = !active
            && matches!(
                flow.pending_work,
                VAULT_SETUP_WORK_RELEASE_GRANT
                    | VAULT_SETUP_WORK_SAVE_RELEASE
                    | VAULT_SETUP_WORK_BIOMETRIC_RETIRE
            );
        if !active && !terminal_work {
            return empty();
        }
        (
            flow.revision,
            flow.pending_work,
            flow.action,
            flow.unacked,
            flow.work_issued,
            flow.phase,
            active,
            flow.borrow_generation,
            flow.borrow_revision,
            flow.covered || flow.suspended_revision.is_some(),
        )
    };
    if work == VAULT_SETUP_WORK_NONE
        || work_issued.is_some()
        || !(action == VAULT_SETUP_ACTION_WORK || (action == 0 && !unacked))
    {
        return empty();
    }
    let is_word_work = matches!(
        work,
        VAULT_SETUP_WORK_DRAFT_WORDS | VAULT_SETUP_WORK_QUIZ_CHOICES
    );
    if is_word_work && covered {
        return empty();
    }
    if work == VAULT_SETUP_WORK_SAVE_COMMIT {
        if let Some(save) = owner
            .setup
            .flow
            .as_ref()
            .and_then(|flow| flow.save.as_ref())
            && save.cancel_reason.is_some()
        {
            return empty();
        }
        if let Some(flow) = owner.setup.flow.as_mut() {
            flow.commit_taken = true;
            if let Some(save) = flow.save.as_mut() {
                save.commit_started = true;
            }
        }
    }
    let bytes = match work {
        VAULT_SETUP_WORK_DRAFT_WORDS => {
            if phase != Phase::WordsReady
                || owner
                    .words
                    .consume(ticket, borrow_revision, borrow_generation)
                    .is_err()
            {
                return empty();
            }
            match crate::vault_api::setup_draft_words() {
                Ok(value) => value,
                Err(status) => {
                    let mut value = empty();
                    value.status = status;
                    return value;
                }
            }
        }
        VAULT_SETUP_WORK_QUIZ_CHOICES => {
            if phase != Phase::QuizReady
                || owner
                    .words
                    .consume(ticket, borrow_revision, borrow_generation)
                    .is_err()
            {
                return empty();
            }
            match owner
                .setup
                .flow
                .as_mut()
                .and_then(|flow| flow.quiz_packet.take())
            {
                Some(value) => value,
                None => return empty(),
            }
        }
        VAULT_SETUP_WORK_SAVE_PREPARE => {
            if phase != Phase::Saving {
                return empty();
            }
            Zeroizing::new(Vec::new())
        }
        VAULT_SETUP_WORK_SAVE_STAGE => {
            if phase != Phase::Saving {
                return empty();
            }
            let token = match crate::vault_api::setup_draft_token() {
                Ok(value) => value,
                Err(_) => return empty(),
            };
            let mut buffer = Zeroizing::new(token.to_vec());
            let Some((_, _, authorization)) = save_authorization(&owner, ticket) else {
                return empty();
            };
            if authorization.len() == 32 {
                buffer.extend_from_slice(authorization.as_slice());
            } else {
                buffer.extend_from_slice(&[0u8; 32]);
            }
            buffer
        }
        VAULT_SETUP_WORK_BIOMETRIC_BIND => {
            if phase != Phase::Saving {
                return empty();
            }
            let Some(identity) = owner
                .setup
                .flow
                .as_ref()
                .and_then(|flow| flow.save.as_ref())
                .map(|save| save.identity.clone())
                .filter(|identity| identity.len() == 17)
            else {
                return empty();
            };
            identity
        }
        VAULT_SETUP_WORK_SAVE_COMMIT | VAULT_SETUP_WORK_SAVE_ACK => {
            if phase != Phase::Saving {
                return empty();
            }
            let Some(handle) = owner
                .setup
                .flow
                .as_ref()
                .and_then(|flow| flow.save.as_ref())
                .map(|save| save.staged_handle.clone())
                .filter(|handle| handle.len() == 32)
            else {
                return empty();
            };
            handle
        }
        VAULT_SETUP_WORK_RELEASE_GRANT => {
            if active {
                return empty();
            }
            match owner
                .setup
                .flow
                .as_ref()
                .and_then(|flow| flow.terminal_grant.as_ref())
            {
                Some(value) if value.len() == 32 => value.clone(),
                _ => return empty(),
            }
        }
        VAULT_SETUP_WORK_SAVE_RELEASE => {
            if active {
                return empty();
            }
            match owner
                .setup
                .flow
                .as_ref()
                .and_then(|flow| flow.terminal_staged.as_ref())
            {
                Some(value) if value.len() == 32 => value.clone(),
                _ => return empty(),
            }
        }
        VAULT_SETUP_WORK_BIOMETRIC_RETIRE => {
            if active {
                return empty();
            }
            match owner
                .setup
                .flow
                .as_ref()
                .and_then(|flow| flow.terminal_identity.as_ref())
            {
                Some(value) if value.len() == 17 => value.clone(),
                _ => return empty(),
            }
        }
        _ => return empty(),
    };
    if let Some(flow) = owner.setup.flow.as_mut() {
        flow.work_issued = Some(revision);
    }
    drop(owner);
    let mut bytes = bytes;
    VaultSetupWork {
        status: VaultNativeStatus::Ok,
        work,
        revision,
        reserved: 0,
        bytes: into_buffer(std::mem::take(&mut *bytes)),
    }
}

fn save_authorization(owner: &ViewingOwner, ticket: u64) -> Option<(u32, u32, Zeroizing<Vec<u8>>)> {
    let flow = owner.setup.flow.as_ref()?;
    if flow.ticket != ticket {
        return None;
    }
    let save = flow.save.as_ref()?;
    Some((
        flow.revision,
        save.step,
        Zeroizing::new(save.authorization.to_vec()),
    ))
}

fn settlement_byte(bytes: &[u8]) -> Option<u8> {
    bytes.first().copied()
}

/// Reports the result of the current worker step for the exact action
/// revision. A stale revision or wrong work kind changes nothing.
/// # Safety
/// `bytes` must be null or readable for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_setup_work_done(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || {
        setup_work_done_inner(ticket, work, status, revision, bytes, len, now_ms)
    })
}

fn setup_work_done_inner(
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
    let bytes = match copy_bounded(bytes, len, MAX_WORK_BYTES) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let mut late_completed = false;
    {
        let Some(flow) = owner
            .setup
            .flow
            .as_mut()
            .filter(|flow| flow.ticket == ticket)
        else {
            return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let late = flow.late_save == Some((work, revision));
            if late && settlement_byte(bytes.as_slice()) == Some(1) {
                flow.late_save = None;
                flow.late_stage_revision = None;
                flow.terminal_plan.clear();
                flow.terminal_grant = None;
                flow.terminal_staged = None;
                flow.saved_committed = true;
                flow.phase = Phase::Completed;
                flow.outcome = VAULT_SETUP_OUTCOME_COMPLETED;
                flow.refusal = VAULT_SETUP_REFUSAL_NONE;
                flow.cleanup = flow.cleanup.max(1);
                flow.action = 0;
                flow.pending_work = VAULT_SETUP_WORK_NONE;
                flow.terminal_plan.push_back(TerminalStep::Retire);
                flow.issue_next_terminal();
                late_completed = true;
            } else if work == VAULT_SETUP_WORK_SAVE_STAGE
                && flow.late_stage_revision == Some(revision)
                && status == VAULT_SETUP_WORK_RESULT_OK
                && bytes.len() >= 32
                && bytes[..32].iter().any(|byte| *byte != 0)
            {
                flow.late_stage_revision = None;
                flow.terminal_staged = Some(Zeroizing::new(bytes[..32].to_vec()));
                flow.terminal_plan.push_front(TerminalStep::ReleaseStaged);
                if flow.action != VAULT_SETUP_ACTION_WORK {
                    flow.issue_next_terminal();
                }
                let reply = flow.outcome;
                return result_for(flow, reply, now_ms);
            } else if flow.pending_work == work && flow.revision == revision {
                flow.work_issued = None;
                return terminal_work_done(
                    &mut owner,
                    ticket,
                    work,
                    status,
                    revision,
                    bytes.as_slice(),
                    now_ms,
                );
            } else {
                let reply = flow.outcome;
                return result_for(flow, reply, now_ms);
            }
        }
    }
    if late_completed {
        crate::vault_api::setup_draft_reset();
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_COMPLETED, now_ms);
    }
    let (stale, is_word_work) = {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        // An acknowledgement may clear the action before the worker result
        // arrives; the pending work kind and exact revision still identify it.
        let stale = flow.revision != revision || flow.pending_work != work;
        // Never clear a newer claim for a delayed duplicate reply.
        if stale && flow.pending_work == work && flow.work_issued == Some(revision) {
            flow.work_issued = None;
        }
        let word_work = matches!(
            work,
            VAULT_SETUP_WORK_DRAFT_WORDS | VAULT_SETUP_WORK_QUIZ_CHOICES
        );
        (stale, word_work)
    };
    if stale {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        return with_reply(
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms),
            VAULT_SETUP_OUTCOME_STALE,
        );
    }
    owner.setup.flow.as_mut().expect("flow exists").work_issued = None;
    if is_word_work {
        if status != VAULT_SETUP_WORK_RESULT_OK {
            let cause = if status == VAULT_SETUP_WORK_RESULT_UNCERTAIN {
                SETUP_CAUSE_UNAVAILABLE
            } else {
                SETUP_CAUSE_INTERRUPTED
            };
            let ticket_for_erase = {
                let flow = owner.setup.flow.as_mut().expect("flow exists");
                flow.now_ms = now_ms;
                flow.quiz_end = stronger_cause(flow.quiz_end, cause);
                if flow.quiz_protected {
                    flow.quiz_cleanup_clean = false;
                }
                flow.quiz_packet = None;
                flow.settle(
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                    VAULT_SETUP_ACTION_SECRET_ERASE,
                );
                flow.awaiting_erase = true;
                flow.after_erase = AfterErase::Terminal {
                    phase: Phase::Failed,
                    outcome: VAULT_SETUP_OUTCOME_STORAGE,
                    refusal: VAULT_SETUP_REFUSAL_STORAGE,
                };
                flow.ticket
            };
            let _ = owner.words.begin_erase(ticket_for_erase, cause);
            let flow = owner.setup.flow.as_ref().expect("flow exists");
            return result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms);
        }
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        flow.action = 0;
        flow.unacked = false;
        flow.pending_work = VAULT_SETUP_WORK_NONE;
        if work == VAULT_SETUP_WORK_DRAFT_WORDS {
            flow.delivered_words_revision = Some(revision);
            flow.delivered_quiz_revision = None;
            flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
        } else {
            flow.delivered_quiz_revision = Some(revision);
            flow.delivered_words_revision = None;
        }
        return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
    }
    save_work_done(&mut owner, ticket, work, status, revision, &bytes, now_ms)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum SaveDecision {
    Next(u32),
    Pending,
    Complete,
    Fail { outcome: u32, refusal: u32 },
}

fn terminal_work_done(
    owner: &mut ViewingOwner,
    _ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    let _ = revision;
    {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        flow.now_ms = now_ms;
        flow.work_issued = None;
        if status == VAULT_SETUP_WORK_RESULT_PENDING {
            flow.action = 0;
            flow.unacked = false;
            let delay = flow
                .terminal_retry_delay_ms
                .clamp(RETRY_FIRST_MS, RETRY_MAX_MS);
            flow.terminal_retry_delay_ms = delay.saturating_mul(2).min(RETRY_MAX_MS);
            flow.terminal_retry_at_ms = now_ms.saturating_add(delay);
            if flow.terminal_deadline.is_none() {
                flow.terminal_deadline = Some(CleanupDeadline::new(
                    now_ms,
                    now_ms.saturating_add(CLEANUP_TIMEOUT_MS),
                ));
            }
            let ended = flow
                .terminal_deadline
                .as_mut()
                .is_some_and(|deadline| deadline.pending(now_ms));
            if !ended {
                return result_for(flow, flow.outcome, now_ms);
            }
        } else {
            flow.action = 0;
            flow.unacked = false;
            flow.pending_work = VAULT_SETUP_WORK_NONE;
            flow.terminal_retry_at_ms = 0;
            flow.terminal_retry_delay_ms = RETRY_FIRST_MS;
            flow.terminal_late_announced = false;
        }
    }
    let mut uncertain = false;
    let mut saved_now = false;
    let mut unchanged_proof = false;
    {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        if status != VAULT_SETUP_WORK_RESULT_PENDING {
            match work {
                VAULT_SETUP_WORK_RELEASE_GRANT => {
                    let clean = status == VAULT_SETUP_WORK_RESULT_OK
                        && matches!(settlement_byte(bytes), Some(0 | 1 | 3));
                    if !clean {
                        uncertain = true;
                    }
                }
                VAULT_SETUP_WORK_SAVE_RELEASE => match settlement_byte(bytes) {
                    Some(1) => saved_now = true,
                    Some(0) if status == VAULT_SETUP_WORK_RESULT_OK => {
                        unchanged_proof = true;
                    }
                    Some(3) if status == VAULT_SETUP_WORK_RESULT_OK && !flow.commit_taken => {
                        // Unknown handle is clean only before COMMIT was taken.
                    }
                    _ => uncertain = true,
                },
                VAULT_SETUP_WORK_BIOMETRIC_RETIRE => {
                    if status != VAULT_SETUP_WORK_RESULT_OK {
                        uncertain = true;
                    }
                }
                _ => return result_for(flow, flow.outcome, now_ms),
            }
            if saved_now {
                flow.terminal_grant = None;
                flow.terminal_staged = None;
                if let Some(mut identity) = flow.terminal_identity.take() {
                    identity.zeroize();
                }
                flow.saved_committed = true;
                flow.phase = Phase::Completed;
                flow.outcome = VAULT_SETUP_OUTCOME_COMPLETED;
                flow.refusal = VAULT_SETUP_REFUSAL_NONE;
                flow.cleanup = 0;
                flow.terminal_plan.clear();
                flow.terminal_plan.push_back(TerminalStep::Retire);
                flow.terminal_deadline = None;
                crate::vault_api::setup_draft_reset();
                flow.issue_next_terminal();
                let reply = flow.outcome;
                return result_for(flow, reply, now_ms);
            }
            if !uncertain && !matches!(work, VAULT_SETUP_WORK_SAVE_RELEASE if !unchanged_proof) {
                match work {
                    VAULT_SETUP_WORK_RELEASE_GRANT => flow.terminal_grant = None,
                    VAULT_SETUP_WORK_SAVE_RELEASE => flow.terminal_staged = None,
                    VAULT_SETUP_WORK_BIOMETRIC_RETIRE => flow.terminal_identity = None,
                    _ => {}
                }
            }
        }
    }
    if uncertain || status == VAULT_SETUP_WORK_RESULT_PENDING {
        mark_terminal_uncertain(owner, now_ms);
    } else {
        let flow = owner.setup.flow.as_mut().expect("flow exists");
        if work == VAULT_SETUP_WORK_SAVE_RELEASE
            && unchanged_proof
            && flow.outcome == VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN
        {
            if let Some((phase, outcome, refusal)) = flow.terminal_fallback.take() {
                flow.phase = phase;
                flow.outcome = outcome;
                flow.refusal = refusal;
                flow.cleanup = 0;
            }
            if flow.terminal_identity.is_some()
                && !flow.terminal_plan.contains(&TerminalStep::RetireBiometric)
            {
                flow.terminal_plan.push_front(TerminalStep::RetireBiometric);
            }
        }
        flow.terminal_deadline = None;
        flow.issue_next_terminal();
    }
    let flow = owner.setup.flow.as_ref().expect("flow exists");
    let reply = flow.outcome;
    result_for(flow, reply, now_ms)
}

fn terminal_uncertain_flow(flow: &mut SetupFlow, now_ms: u64) {
    if let Some((attempt, _, lock_reason)) = flow.addition_pending.take() {
        flow.addition_pending = Some((attempt, false, lock_reason));
    }
    flow.now_ms = now_ms;
    flow.action = 0;
    flow.unacked = false;
    flow.pending_work = VAULT_SETUP_WORK_NONE;
    flow.terminal_retry_at_ms = 0;
    flow.terminal_deadline = None;
    flow.cleanup = 2;
    flow.quiz_cleanup_clean = false;
    if !matches!(
        flow.outcome,
        VAULT_SETUP_OUTCOME_COMPLETED
            | VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN
            | VAULT_SETUP_OUTCOME_SCREEN_CAPTURE
            | VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE
    ) {
        flow.phase = Phase::Failed;
        flow.outcome = VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN;
        flow.refusal = VAULT_SETUP_REFUSAL_STORAGE;
    }
    flow.terminal_plan
        .retain(|step| *step != TerminalStep::RetireBiometric);
    if let Some(mut identity) = flow.terminal_identity.take() {
        identity.zeroize();
    }
    if let Some(mut grant) = flow.terminal_grant.take() {
        grant.zeroize();
    }
    if let Some(mut staged) = flow.terminal_staged.take() {
        staged.zeroize();
    }
    flow.issue_next_terminal();
}

fn mark_terminal_uncertain(owner: &mut ViewingOwner, now_ms: u64) {
    let flow = owner.setup.flow.as_mut().expect("flow exists");
    terminal_uncertain_flow(flow, now_ms);
    owner
        .session_control
        .report_work_fault(1 << VAULT_WORK_SETUP);
}

fn save_work_done(
    owner: &mut ViewingOwner,
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    let outcome_now = {
        let flow = owner.setup.flow.as_ref().expect("flow exists");
        if flow.ticket != ticket {
            return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
        }
        {
            let Some(save) = flow.save.as_ref() else {
                return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
            };
            let deadline_passed = now_ms >= save.deadline_ms;
            let failed = || SaveDecision::Fail {
                outcome: VAULT_SETUP_OUTCOME_STORAGE,
                refusal: VAULT_SETUP_REFUSAL_STORAGE,
            };
            let stopped = || {
                if let Some(reason) = save.cancel_reason {
                    SaveDecision::Fail {
                        outcome: reason.outcome(),
                        refusal: reason.refusal(),
                    }
                } else if deadline_passed {
                    SaveDecision::Fail {
                        outcome: VAULT_SETUP_OUTCOME_EXPIRED,
                        refusal: VAULT_SETUP_REFUSAL_EXPIRED,
                    }
                } else {
                    failed()
                }
            };
            match work {
                VAULT_SETUP_WORK_SAVE_PREPARE => {
                    if status == VAULT_SETUP_WORK_RESULT_PENDING {
                        SaveDecision::Pending
                    } else if status != VAULT_SETUP_WORK_RESULT_OK {
                        if save.cancel_reason.is_some() || deadline_passed {
                            stopped()
                        } else {
                            failed()
                        }
                    } else if save.cancel_reason.is_some() || deadline_passed {
                        stopped()
                    } else {
                        SaveDecision::Next(VAULT_SETUP_WORK_SAVE_STAGE)
                    }
                }
                VAULT_SETUP_WORK_SAVE_STAGE => {
                    if status == VAULT_SETUP_WORK_RESULT_PENDING {
                        SaveDecision::Pending
                    } else if status != VAULT_SETUP_WORK_RESULT_OK
                        || bytes.len() < 32
                        || bytes[..32].iter().all(|byte| *byte == 0)
                    {
                        failed()
                    } else if save.cancel_reason.is_some() || deadline_passed {
                        stopped()
                    } else if flow.use_biometrics {
                        if bytes.len() == 49 && bytes[32..].iter().any(|byte| *byte != 0) {
                            SaveDecision::Next(VAULT_SETUP_WORK_BIOMETRIC_BIND)
                        } else {
                            // Biometrics were chosen but the stage returned no
                            // identity: fail closed and never save without it.
                            failed()
                        }
                    } else {
                        SaveDecision::Next(VAULT_SETUP_WORK_SAVE_COMMIT)
                    }
                }
                VAULT_SETUP_WORK_BIOMETRIC_BIND => {
                    if status == VAULT_SETUP_WORK_RESULT_PENDING {
                        SaveDecision::Pending
                    } else if matches!(
                        status,
                        VAULT_SETUP_WORK_RESULT_OK | VAULT_SETUP_WORK_RESULT_SKIPPED
                    ) {
                        if save.cancel_reason.is_some() || deadline_passed {
                            stopped()
                        } else {
                            SaveDecision::Next(VAULT_SETUP_WORK_SAVE_COMMIT)
                        }
                    } else {
                        // A failed bind or mismatch fails closed; only a user
                        // skipped prompt may continue without biometrics.
                        failed()
                    }
                }
                VAULT_SETUP_WORK_SAVE_COMMIT => {
                    // The commit settlement byte is the only durable proof. It
                    // wins over PENDING, cancellation, deadline and any failure code.
                    if settlement_byte(bytes) == Some(1) {
                        SaveDecision::Next(VAULT_SETUP_WORK_SAVE_ACK)
                    } else if status == VAULT_SETUP_WORK_RESULT_PENDING && !deadline_passed {
                        if save.cancel_reason.is_some() {
                            stopped()
                        } else {
                            SaveDecision::Pending
                        }
                    } else if matches!(
                        status,
                        VAULT_SETUP_WORK_RESULT_UNCERTAIN | VAULT_SETUP_WORK_RESULT_LOST
                    ) || matches!(settlement_byte(bytes), Some(2 | 3))
                        || (deadline_passed && status != VAULT_SETUP_WORK_RESULT_OK)
                        || settlement_byte(bytes).is_none()
                    {
                        SaveDecision::Fail {
                            outcome: VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                            refusal: VAULT_SETUP_REFUSAL_STORAGE,
                        }
                    } else {
                        stopped()
                    }
                }
                VAULT_SETUP_WORK_SAVE_ACK => {
                    if save.committed {
                        if deadline_passed {
                            SaveDecision::Complete
                        } else if status == VAULT_SETUP_WORK_RESULT_PENDING {
                            SaveDecision::Pending
                        } else {
                            // Once COMMIT proves durable storage, only completion
                            // is possible; an ACK error, Lock or cancel cannot undo it.
                            SaveDecision::Complete
                        }
                    } else if status == VAULT_SETUP_WORK_RESULT_PENDING && !deadline_passed {
                        SaveDecision::Pending
                    } else if matches!(
                        status,
                        VAULT_SETUP_WORK_RESULT_UNCERTAIN | VAULT_SETUP_WORK_RESULT_LOST
                    ) || matches!(settlement_byte(bytes), Some(2 | 3))
                        || deadline_passed
                    {
                        SaveDecision::Fail {
                            outcome: VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                            refusal: VAULT_SETUP_REFUSAL_STORAGE,
                        }
                    } else {
                        stopped()
                    }
                }
                _ => SaveDecision::Fail {
                    outcome: VAULT_SETUP_OUTCOME_INVALID_REQUEST,
                    refusal: VAULT_SETUP_REFUSAL_STORAGE,
                },
            }
        }
    };
    match outcome_now {
        SaveDecision::Pending => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            flow.work_issued = None;
            if flow
                .save
                .as_ref()
                .is_some_and(|save| save.step == VAULT_SETUP_WORK_SAVE_COMMIT)
            {
                // PENDING means the commit could not claim the entry and
                // nothing was written; a later cancel or Lock ends it.
                flow.commit_taken = false;
            }
            let (step, delay) = {
                let save = flow.save.as_mut().expect("save exists");
                if save.step == VAULT_SETUP_WORK_SAVE_COMMIT {
                    save.commit_started = false;
                }
                let delay = save.retry_delay_ms.clamp(RETRY_FIRST_MS, RETRY_MAX_MS);
                save.retry_delay_ms = (delay.saturating_mul(2)).min(RETRY_MAX_MS);
                save.retry_at_ms = now_ms.saturating_add(delay);
                (save.step, delay)
            };
            let _ = delay;
            flow.pending_work = step;
            flow.action = 0;
            flow.unacked = false;
            flow.revision = flow.revision.saturating_add(1).max(1);
            flow.generation = flow.generation.wrapping_add(1);
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        SaveDecision::Next(next) => {
            {
                let flow = owner.setup.flow.as_mut().expect("flow exists");
                flow.work_issued = None;
                if work == VAULT_SETUP_WORK_SAVE_COMMIT {
                    // Once commit proves durable storage, only completion is
                    // possible; acknowledgement may fail, be cancelled or time out.
                    flow.saved_committed = true;
                }
                let save = flow.save.as_mut().expect("save exists");
                if work == VAULT_SETUP_WORK_SAVE_COMMIT {
                    save.committed = true;
                    save.authorization.zeroize();
                    save.identity.zeroize();
                }
                if work == VAULT_SETUP_WORK_SAVE_STAGE {
                    save.staged_handle = Zeroizing::new(bytes[..32].to_vec());
                    // The setup authorization is spent by the stage call;
                    // later steps use only the staged wallet handle.
                    save.authorization.zeroize();
                    if next == VAULT_SETUP_WORK_BIOMETRIC_BIND {
                        save.identity = Zeroizing::new(bytes[32..].to_vec());
                        save.bound_identity = save.identity.clone();
                        save.bind_attempted = true;
                    }
                }
                if work == VAULT_SETUP_WORK_BIOMETRIC_BIND {
                    if status == VAULT_SETUP_WORK_RESULT_OK {
                        save.bound = true;
                    } else {
                        save.bound = false;
                        save.bind_attempted = false;
                        save.bound_identity.zeroize();
                        flow.use_biometrics = false;
                        flow.feedback = VAULT_SETUP_FEEDBACK_BIOMETRIC_SKIPPED;
                    }
                    save.identity.zeroize();
                }
                if work == VAULT_SETUP_WORK_SAVE_STAGE && next == VAULT_SETUP_WORK_SAVE_COMMIT {
                    flow.use_biometrics = false;
                }
                save.step = next;
                save.retry_at_ms = 0;
                save.retry_delay_ms = RETRY_FIRST_MS;
                flow.pending_work = next;
                flow.action = VAULT_SETUP_ACTION_WORK;
                flow.revision = flow.revision.saturating_add(1).max(1);
                flow.unacked = true;
                flow.generation = flow.generation.wrapping_add(1);
            }
            let flow = owner.setup.flow.as_ref().expect("flow exists");
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        SaveDecision::Complete => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            flow.complete_saved();
            result_for(flow, VAULT_SETUP_OUTCOME_COMPLETED, now_ms)
        }
        SaveDecision::Fail { outcome, refusal } => {
            let flow = owner.setup.flow.as_mut().expect("flow exists");
            flow.work_issued = None;
            if work == VAULT_SETUP_WORK_SAVE_COMMIT
                && status == VAULT_SETUP_WORK_RESULT_OK
                && settlement_byte(bytes) == Some(0)
            {
                flow.commit_taken = false;
            }
            let cleanup_uncertain = outcome == VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN;
            if work == VAULT_SETUP_WORK_SAVE_STAGE
                && status == VAULT_SETUP_WORK_RESULT_OK
                && bytes.len() >= 32
                && bytes[..32].iter().any(|byte| *byte != 0)
                && let Some(save) = flow.save.as_mut()
            {
                save.staged_handle = Zeroizing::new(bytes[..32].to_vec());
                save.authorization.zeroize();
            }
            let phase = if outcome == VAULT_SETUP_OUTCOME_CANCELLED {
                Phase::Cancelled
            } else {
                Phase::Failed
            };
            flow.settle(phase, outcome, refusal, VAULT_SETUP_ACTION_RETIRE);
            flow.cleanup = if cleanup_uncertain { 2 } else { 0 };
            // An in-flight commit or acknowledgment may still be proved
            // durable by its late result, including a lost reply. A PENDING
            // answer never wrote anything.
            if status != VAULT_SETUP_WORK_RESULT_PENDING
                && matches!(
                    work,
                    VAULT_SETUP_WORK_SAVE_COMMIT | VAULT_SETUP_WORK_SAVE_ACK
                )
            {
                flow.late_save = Some((work, revision));
            }
            result_for(flow, outcome, now_ms)
        }
    }
}

#[cfg(test)]
/// Read-only lengths of the secret holders for lifetime tests.
pub(crate) fn retained_secret_lengths_for_test(
    ticket: u64,
) -> Option<(usize, usize, usize, usize, bool, usize, usize)> {
    let owner = healthy_lock().ok()?;
    let flow = owner
        .setup
        .flow
        .as_ref()
        .filter(|flow| flow.ticket == ticket)?;
    Some((
        flow.quiz_packet.as_ref().map_or(0, |value| value.len()),
        flow.authorization.len(),
        flow.save
            .as_ref()
            .map_or(0, |save| save.authorization.len()),
        flow.save
            .as_ref()
            .map_or(0, |save| save.staged_handle.len()),
        flow.input.active(),
        flow.terminal_grant.as_ref().map_or(0, |value| value.len()),
        flow.terminal_staged.as_ref().map_or(0, |value| value.len()),
    ))
}

#[cfg(test)]
pub(crate) fn child_finished_for_test(
    parent: u64,
    child: u64,
    outcome: u32,
    authorization: Option<[u8; 32]>,
    now_ms: u64,
) -> Option<VaultLifecycleResult> {
    let mut owner = healthy_lock().ok()?;
    let auth = authorization.map(|value| Zeroizing::new(value.to_vec()));
    seam::finished(&mut owner, parent, child, outcome, auth, now_ms)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snapshot_geometry_has_no_secret_fields() {
        let snapshot = VaultSetupSnapshot {
            ticket: 9,
            phase: VAULT_SETUP_PHASE_QUIZ_READY,
            action: VAULT_SETUP_ACTION_WORK,
            revision: 4,
            outcome: VAULT_SETUP_OUTCOME_NONE,
            mode: VAULT_SETUP_MODE_CREATE,
            method: VAULT_SETUP_METHOD_PIN,
            feedback: 0,
            round: 1,
            tries_left: 3,
            quiz_end: 0,
            cleanup: 0,
            refusal: 0,
            flags: 0,
            saving_revision: 0,
            reserved: 0,
            retry_delay_ms: 0,
        };
        let debug = format!("{snapshot:?}");
        assert!(!debug.contains("012345"));
        assert!(!debug.contains("password"));
        assert_eq!(std::mem::size_of::<VaultSetupSnapshot>(), 80);
        assert_eq!(std::mem::offset_of!(VaultSetupSnapshot, retry_delay_ms), 72);
    }

    #[test]
    fn setup_constants_have_distinct_owner_and_action_bits() {
        assert_eq!(VAULT_DIRTY_SETUP, 1 << 6);
        for bit in [
            VAULT_SETUP_ACTION_PROMPT,
            VAULT_SETUP_ACTION_WORK,
            VAULT_SETUP_ACTION_SECRET_ERASE,
            VAULT_SETUP_ACTION_RETIRE,
        ] {
            assert_eq!(bit.count_ones(), 1);
        }
        assert_ne!(VAULT_DIRTY_SETUP, VAULT_DIRTY_CREDENTIAL);
    }
}

#[cfg(test)]
mod exhaustive_tests;
