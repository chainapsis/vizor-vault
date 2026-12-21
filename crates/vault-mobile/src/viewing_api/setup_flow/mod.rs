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
const CLEANUP_TIMEOUT_MS: u64 = crate::CLEANUP_TIMEOUT_MS;
const SLEEP_GRACE_MS: u64 = 10_000;
const WAKE_GAP_MS: u64 = 1_000;
const RETRY_FIRST_MS: u64 = 10;
const RETRY_MAX_MS: u64 = 1_000;
const MAX_WORK_BYTES: usize = 128;

/// CHOOSE_METHOD packs method/biometrics in facts bits 17..19; they must not
/// overlap any known lifecycle/admission fact bit.
const _: () = assert!(((0x7 << 17) & KNOWN_FACTS) == 0);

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
        let matches = owner.flows.setup.flow.as_ref().is_some_and(|flow| {
            flow.ticket == parent
                && flow.phase == Phase::Credential
                && flow.child_ticket == Some(child)
        });
        if !matches {
            return None;
        }
        let create = owner
            .flows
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
        let flow = owner.flows.setup.flow.as_mut()?;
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

#[cfg(test)]
/// Read-only lengths of the secret holders for lifetime tests.
pub(crate) fn retained_secret_lengths_for_test(
    ticket: u64,
) -> Option<(usize, usize, usize, usize, bool, usize, usize)> {
    let owner = healthy_lock().ok()?;
    let flow = owner
        .flows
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
    fn save_claim_is_erased_at_every_terminal_boundary() {
        for path in 0..4 {
            let mut flow =
                SetupFlow::new(9, VAULT_SETUP_MODE_CREATE, 100, 1, EntryKind::EmptyStore);
            flow.save_claim = Some((VAULT_SETUP_WORK_SAVE_STAGE, Zeroizing::new(vec![7; 64])));
            match path {
                0 => flow.settle(
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                    VAULT_SETUP_ACTION_RETIRE,
                ),
                1 => flow.capture_terminal_secrets(VAULT_SETUP_OUTCOME_CANCELLED, 0),
                2 => flow.complete_saved(),
                _ => {
                    drop(transitions::take_abandoned_tokens(&mut flow));
                }
            }
            assert!(flow.save_claim.is_none());
        }
    }

    #[test]
    fn continuation_mask_tracks_release_suspend_and_retirement() {
        let mut flow = SetupFlow::new(9, VAULT_SETUP_MODE_CREATE, 100, 1, EntryKind::EmptyStore);
        let initial = flow.snapshot(false);
        assert_eq!(
            initial.permitted_actions,
            1 << VAULT_SETUP_COMMAND_CHOOSE_METHOD
        );
        flow.advance(Phase::WordsReady, 0);
        let words = flow.snapshot(true);
        assert_eq!(words.public_phase, VAULT_SETUP_PHASE_WORDS_READY);
        assert!(words.public_revision > initial.public_revision);
        assert_eq!(words.permitted_actions, 0);
        flow.released_words_revision = Some(words.revision);
        assert_eq!(
            flow.snapshot(false).permitted_actions,
            1 << VAULT_SETUP_COMMAND_BEGIN_QUIZ
        );
        flow.suspended_revision = Some(words.revision);
        assert_eq!(
            flow.snapshot(false).permitted_actions,
            1 << VAULT_SETUP_COMMAND_RESUME_DISPLAY
        );
        flow.retired = true;
        assert_eq!(flow.snapshot(false).permitted_actions, 0);
    }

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
            public_phase: 0,
            public_revision: 0,
            permitted_actions: 0,
        };
        let debug = format!("{snapshot:?}");
        assert!(!debug.contains("012345"));
        assert!(!debug.contains("password"));
        assert_eq!(std::mem::size_of::<VaultSetupSnapshot>(), 96);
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

mod model;
pub use model::*;

mod abi;
pub use abi::*;

mod transitions;
pub(super) use transitions::*;

mod quiz;
use quiz::*;

mod save;
pub(crate) use save::execute_save;

/// Install before reading any JNI input. Dropping after execute_save is a
/// no-op once Rust has consumed the exact revision and kind.
#[cfg(any(test, target_os = "android"))]
pub(crate) struct AndroidSaveClaim(pub u64, pub u32, pub u32);

#[cfg(any(test, target_os = "android"))]
impl Drop for AndroidSaveClaim {
    fn drop(&mut self) {
        discard_save_claim(self.0, self.1, self.2);
    }
}

#[cfg(target_os = "android")]
pub(crate) fn android_panic_lock() {
    panic_lock();
}
use save::*;

pub(super) use transitions::{event_locked, follow_locked};
